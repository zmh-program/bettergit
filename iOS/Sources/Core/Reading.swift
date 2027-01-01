import Foundation

struct Edition: Codable, Sendable {
    let pull: Pull
    let changes: Batch<ChangedFile>
    let comments: Batch<ReviewComment>

    var fetchedAt = Date()

    // What the lists show of it. How much was said is known once all of it is there.
    var listed: Pull {
        var pull = pull
        pull.commentCount = comments.warnings.isEmpty ? comments.items.total : nil
        return pull
    }

    func matches(_ metadata: Pull, now: Date = .now) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return (0..<60).contains(age) && metadata == pull && comments.warnings.isEmpty
            && changes.warnings.isEmpty && changes.items.count == pull.fileCount
    }

    func render() throws -> Review {
        var notices = changes.warnings + comments.warnings
        if let count = pull.fileCount, changes.items.count != count {
            notices.append("Showing \(changes.items.count) of \(count) files.")
        }
        return try Annotation.review(pull, files: changes.items, comments: comments.items, warnings: notices)
    }
}

struct Reading: Sendable {
    let service: any Service
    let disk: DiskStore
    let scope: String

    static func listKey(_ project: Project, _ filter: PullFilter = .all) -> String {
        filter == .all ? "pulls/\(project.id)" : "pulls/\(project.id)/\(filter.rawValue)"
    }
    static let openedKey = "opened"
    static let inboxKey = "inbox"
    static let repositoriesKey = "repositories"
    static func reviewKey(_ id: PullID) -> String { "review/\(id.id)" }
    static func blobKey(_ project: Project, _ sha: String) -> String { "blob/\(project.id)/\(sha)" }

    func cached(_ id: PullID) async -> Edition? {
        let result = await disk.load(Edition.self, key: Self.reviewKey(id), scope: scope)
        return result?.pull.id == id ? result : nil
    }

    func render(_ item: Edition) async throws -> Review {
        try Task.checkCancellation()
        return try item.render()
    }

    // File and review endpoints are mutable PR resources. Never attach one revision's
    // line comments to a different diff when a push races the download.
    private enum Progress: Sendable {
        case files(Batch<ChangedFile>)
        case comments(Batch<ReviewComment>)
    }

    func fetch(
        _ id: PullID, previous: Edition?, metadata: Pull,
        onFiles: (@Sendable (Review) async -> Void)? = nil
    ) async throws -> Edition {
        try Task.checkCancellation()
        let matches = previous?.pull.revision == metadata.revision
        let reusable =
            matches && previous?.changes.warnings.isEmpty == true
            && previous?.changes.items.count == metadata.fileCount
        let stable = reusable ? previous?.changes : nil
        return try await withThrowingTaskGroup(of: Progress.self) { group in
            group.addTask {
                let changes = try await loadChanges(id, stable)
                if stable == nil { try await confirm(metadata) }
                return .files(changes)
            }
            group.addTask {
                .comments(try await loadComments(id, previous: matches ? previous?.comments : nil))
            }
            var files: Batch<ChangedFile>?
            var comments: Batch<ReviewComment>?
            var confirmDiscussion = stable != nil
            for try await part in group {
                try Task.checkCancellation()
                switch part {
                case .comments(let notes):
                    comments = notes
                case .files(let changes):
                    files = changes
                    if comments == nil {
                        confirmDiscussion = true
                        if !matches, let onFiles {
                            let preview = Edition(
                                pull: metadata, changes: changes, comments: Batch(items: [], warnings: []))
                            // The user may leave as soon as the first lines appear. A verified
                            // diff remains readable offline; missing comments must still refresh.
                            let pending = Batch<ReviewComment>(items: [], warnings: ["Discussion not downloaded yet."])
                            let snapshot = Edition(pull: metadata, changes: changes, comments: pending)
                            try? await disk.saveReview(snapshot, scope: scope)
                            try Task.checkCancellation()
                            try await onFiles(preview.render())
                        }
                    }
                }
            }
            guard let files, let comments else { throw CancellationError() }
            if confirmDiscussion { try await confirm(metadata) }
            return Edition(pull: metadata, changes: files, comments: comments)
        }
    }

    private func confirm(_ metadata: Pull) async throws {
        try Task.checkCancellation()
        let latest = try await service.pull(metadata.id)
        guard latest.revision == metadata.revision else { throw ReaderError.changed }
    }

    private func loadChanges(_ id: PullID, _ cached: Batch<ChangedFile>?) async throws -> Batch<ChangedFile> {
        if let cached { return cached }
        return try await service.files(id)
    }

    private func loadComments(_ id: PullID, previous: Batch<ReviewComment>?) async throws -> Batch<ReviewComment> {
        do {
            return try await service.comments(id, recovering: previous?.items ?? [])
        } catch {
            try Task.checkCancellation()
            return Batch(
                items: previous?.items ?? [],
                warnings: ["Comments unavailable. \(error.localizedDescription)"])
        }
    }

    func source(_ project: Project, file: ChangedFile) async throws -> SourceFile {
        guard !file.sha.isEmpty else { throw ReaderError.message("This file has no Git object.") }
        let key = Self.blobKey(project, file.sha)
        let bytes: Data
        if let saved = await disk.load(Data.self, key: key, scope: scope) {
            bytes = saved
        } else {
            bytes = try await service.blob(project, sha: file.sha)
            try Task.checkCancellation()
            try? await disk.save(bytes, key: key, scope: scope)
        }
        try Task.checkCancellation()
        guard !bytes.contains(0), let source = String(data: bytes, encoding: .utf8) else {
            throw ReaderError.message("This Git object is not UTF-8 text.")
        }
        let parts = source.split(maxSplits: 200_000, omittingEmptySubsequences: false) {
            $0 == "\n" || $0 == "\r\n" || $0 == "\r"
        }
        guard parts.count <= 200_000 else {
            throw ReaderError.message("This file is too long to display. Open a smaller file.")
        }
        try Task.checkCancellation()
        let visible = parts.last?.isEmpty == true && parts.count > 1 ? parts.dropLast() : parts[...]
        return SourceFile(path: file.path, lines: visible.map(String.init))
    }
}

extension DiskStore {
    private func recentKey(_ project: Project) -> String { "recent/\(project.id)" }

    // A deep link can point far outside the current page. Keep it reachable after
    // relaunch even if a subsequent list refresh has replaced every cached row.
    func saveReview(_ edition: Edition, scope: String) throws {
        let id = edition.pull.id
        try save(edition, key: Reading.reviewKey(id), scope: scope)
        let key = recentKey(id.project)
        let entries = load([Pull].self, key: key, scope: scope) ?? []
        let others = entries.lazy.filter { $0.id != id }.prefix(99)
        try save([edition.listed] + others, key: key, scope: scope)
    }

    func recentReviews(_ project: Project, scope: String) -> [Pull] {
        let entries = load([Pull].self, key: recentKey(project), scope: scope) ?? []
        return entries.filter { $0.id.project == project && contains(key: Reading.reviewKey($0.id), scope: scope) }
    }
}
