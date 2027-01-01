import Foundation

struct Edition: Codable, Sendable {
    let pull: Pull
    let changes: Batch<ChangedFile>
    let comments: Batch<ReviewComment>
    // The files that were marked as viewed on GitHub.
    var viewed: [String]?

    var fetchedAt = Date()

    // What the lists show of it. How much was said is known once all of it is there.
    var listed: Pull {
        var pull = pull
        pull.commentCount = comments.warnings.isEmpty ? comments.items.total : nil
        return pull
    }

    var hasAllFiles: Bool { changes.warnings.isEmpty && changes.items.count == pull.fileCount }

    func isFresh(_ now: Date = .now) -> Bool { (0..<60).contains(now.timeIntervalSince(fetchedAt)) }

    func matches(_ metadata: Pull, now: Date = .now) -> Bool {
        isFresh(now) && metadata == pull && comments.warnings.isEmpty && hasAllFiles
    }

    func render() throws -> Review {
        var notices = changes.warnings + comments.warnings
        if let count = pull.fileCount, changes.items.count != count {
            notices.append("Showing \(changes.items.count) of \(count) files.")
        }
        var review = try Annotation.review(pull, files: changes.items, comments: comments.items, warnings: notices)
        review.viewed = Set(viewed ?? [])
        return review
    }
}

struct Reading: Sendable {
    let service: any Service
    let disk: DiskStore
    let scope: String

    static func listKey(_ project: Project, _ filter: PullFilter = .open) -> String {
        "\(oldListKey(project))/\(filter.rawValue)"
    }
    // An earlier version kept all pull requests of a project in one list.
    static func oldListKey(_ project: Project) -> String { "pulls/\(project.id)" }
    static let openedKey = "opened"
    static let inboxKey = "inbox"
    static let repositoriesKey = "repositories"
    static func reviewKey(_ id: PullID) -> String { "review/\(id.id)" }
    static func changeKey(_ source: String) -> String { "change/\(source)" }
    private static func filesKey(_ id: PullID, _ head: String) -> String { "files/\(id.id)/\(head)" }
    static func blobKey(_ project: Project, _ sha: String) -> String { "blob/\(project.id)/\(sha)" }

    func cached(_ id: PullID) async -> Edition? {
        let result = await disk.load(Edition.self, key: Self.reviewKey(id), scope: scope)
        return result?.pull.id == id ? result : nil
    }

    func render(_ item: Edition) async throws -> Review {
        try Task.checkCancellation()
        return try item.render()
    }

    // What can be shown before all of it is there.
    enum News: Sendable {
        case pull(Pull)
        case review(Review)
    }

    // Files and review endpoints are mutable PR resources. Never attach one revision's line comments to a different diff
    // when a push races the download. All of them are asked at once, as each answer names the commit it was read at, and
    // what names none or another one is asked for again. Nothing comes back when there is nothing new.
    func fetch(
        _ id: PullID, previous: Edition? = nil, listed: Pull? = nil, isForced: Bool = false,
        patience: Duration = .milliseconds(250), onNews: (@Sendable (News) async -> Void)? = nil
    ) async throws -> Edition? {
        try Task.checkCancellation()
        if (previous?.pull ?? listed)?.issue != nil { return try await issue(id, previous, isForced: isForced) }
        // A list may have told already that there is something new.
        let isBehind = previous.map { old in listed.map { $0.updated > old.pull.updated } ?? false } ?? true
        let needsCode =
            previous.map { old in
                let isPushed = listed.map { !$0.head.isEmpty && $0.head != old.pull.head } ?? false
                return !old.hasAllFiles || (isBehind && isPushed)
            } ?? true
        let needsTalk = isForced || isBehind || previous?.isFresh() != true
        async let first = service.pull(id)
        async let code = needsCode ? service.files(id) : nil
        async let talk = needsTalk ? loadComments(id, previous: previous?.comments) : nil
        async let headway = needsTalk ? try? service.headway(id) : nil

        let latest: Pull
        do {
            latest = try await first
        } catch ReaderError.missing {
            // A number alone does not tell what it belongs to.
            return try await issue(id, previous, isForced: isForced)
        }
        try Task.checkCancellation()
        if !isForced, previous?.matches(latest) == true { return nil }
        await onNews?(.pull(latest))

        let pull: Pull
        let changes: Batch<ChangedFile>
        if let previous, previous.hasAllFiles, previous.pull.revision == latest.revision {
            (pull, changes) = (latest, previous.changes)
        } else {
            (pull, changes) = try await settle(latest, with: try await code)
        }
        let isSame = previous?.pull.revision == pull.revision
        // The discussion is mostly right behind the code, which is only shown without it when it takes longer.
        async let _: Void = isSame ? () : announce(pull, changes, after: patience, onNews)

        var notes = await talk
        if let early = notes, !early.belongs(to: pull) || !(isSame || early.warnings.isEmpty) { notes = nil }
        if notes == nil {
            let late = await loadComments(id, previous: isSame ? previous?.comments : nil)
            try Task.checkCancellation()
            if !late.belongs(to: pull) { try await confirm(pull) }
            notes = late
        }
        let known = await headway
        try Task.checkCancellation()
        return Edition(
            pull: pull, changes: changes,
            comments: (notes ?? Batch(items: [], warnings: [])).settled(known?.threads, previous?.comments.items ?? []),
            viewed: known?.viewed ?? previous?.viewed)
    }

    private func issue(_ id: PullID, _ previous: Edition?, isForced: Bool) async throws -> Edition? {
        if !isForced, previous?.isFresh() == true { return nil }
        let next = try await service.issue(id)
        // What was said before is better than nothing.
        guard !next.comments.warnings.isEmpty, next.comments.items.isEmpty, let previous else { return next }
        return Edition(
            pull: next.pull, changes: next.changes,
            comments: Batch(items: previous.comments.items, warnings: next.comments.warnings))
    }

    private func settle(
        _ pull: Pull, with early: Batch<ChangedFile>?
    ) async throws -> (Pull, Batch<ChangedFile>) {
        var pull = pull
        if let early, let head = early.head {
            if head == pull.head { return (pull, early) }
            // One of the two was read before the last push.
            pull = try await service.pull(pull.id)
            if head == pull.head { return (pull, early) }
        }
        let files = try await service.files(pull.id)
        try Task.checkCancellation()
        if files.head != pull.head { try await confirm(pull) }
        return (pull, files)
    }

    private func confirm(_ metadata: Pull) async throws {
        try Task.checkCancellation()
        let latest = try await service.pull(metadata.id)
        guard latest.revision == metadata.revision else { throw ReaderError.changed }
    }

    private func announce(
        _ pull: Pull, _ changes: Batch<ChangedFile>, after patience: Duration,
        _ onNews: (@Sendable (News) async -> Void)?
    ) async {
        guard let onNews, (try? await Task.sleep(for: patience)) != nil else { return }
        // The user may leave as soon as the first lines appear. A verified diff remains readable offline, and the
        // missing comments must still refresh.
        let pending = Batch<ReviewComment>(items: [], warnings: ["Discussion not downloaded yet."])
        let snapshot = Edition(pull: pull, changes: changes, comments: pending)
        try? await disk.saveReview(snapshot, scope: scope)
        let preview = Edition(pull: pull, changes: changes, comments: Batch(items: [], warnings: []))
        guard let review = try? preview.render(), !Task.isCancelled else { return }
        await onNews(.review(review))
    }

    // What was in each file when it was read, to tell later which ones a rewritten branch has changed.
    func keepFiles(of edition: Edition) async throws {
        guard !edition.pull.head.isEmpty else { return }
        let files = Dictionary(edition.changes.items.map { ($0.path, $0.sha) }) { first, _ in first }
        try await disk.save(files, key: Self.filesKey(edition.pull.id, edition.pull.head), scope: scope)
    }

    func files(of id: PullID, at head: String) async -> [String: String]? {
        await disk.load([String: String].self, key: Self.filesKey(id, head), scope: scope)
    }

    private func loadComments(_ id: PullID, previous: Batch<ReviewComment>?) async -> Batch<ReviewComment> {
        do {
            return try await service.comments(id, recovering: previous?.items ?? [])
        } catch {
            return Batch(
                items: previous?.items ?? [],
                warnings: ["Comments unavailable. \(error.localizedDescription)"])
        }
    }

    func saved(_ project: Project, sha: String) async -> Data? {
        await disk.load(Data.self, key: Self.blobKey(project, sha), scope: scope)
    }

    // What an address like this names never changes, so it is only loaded once.
    func data(_ project: Project, sha: String) async throws -> Data {
        guard !sha.isEmpty else { throw ReaderError.message("This file has no Git object.") }
        let key = Self.blobKey(project, sha)
        if let saved = await saved(project, sha: sha) { return saved }
        let bytes = try await service.blob(project, sha: sha)
        try Task.checkCancellation()
        try? await disk.save(bytes, key: key, scope: scope)
        return bytes
    }

    func source(_ project: Project, file: ChangedFile) async throws -> SourceFile {
        try await source(project, path: file.path, sha: file.sha)
    }

    func source(_ project: Project, path: String, sha: String) async throws -> SourceFile {
        let bytes = try await data(project, sha: sha)
        try Task.checkCancellation()
        return try SourceFile(path: path, bytes: bytes)
    }
}

extension SourceFile {
    init(path: String, bytes: Data) throws {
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
        self.init(path: path, lines: visible.map(String.init))
    }
}

extension Batch<ReviewComment> {
    // Only what stands on a line has a place that another commit could move.
    fileprivate func belongs(to pull: Pull) -> Bool { head == pull.head || items.allSatisfy { $0.line == nil } }

    // Whether a thread is settled stays as it was known before when nobody tells it this time.
    fileprivate func settled(_ threads: [String: Bool]?, _ previous: [ReviewComment]) -> Self {
        let known =
            threads
            ?? Dictionary(previous.map { ($0.id, $0.isResolved) }) { first, _ in first }
            .compactMapValues { $0 }
        guard !known.isEmpty else { return self }
        return Batch(
            items: items.map { note in
                var note = note
                note.isResolved = known[note.id]
                return note
            }, warnings: warnings, head: head)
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
