import Foundation
import Observation

// What one commit changed, or several of them together.
@MainActor @Observable
final class DiffModel: Readable {
    enum Source: Codable, Hashable, Sendable {
        case commit(Project, String)
        case range(Project, from: String, to: String)
        // What came to a pull request since it was read.
        case news(PullID, from: String, to: String)

        var project: Project {
            switch self {
            case .commit(let project, _), .range(let project, _, _): project
            case .news(let id, _, _): id.project
            }
        }

        var key: String {
            switch self {
            case .commit(let project, let sha): "\(project.id)@\(sha)"
            case .range(let project, let from, let to): "\(project.id)@\(from)...\(to)"
            case .news(let id, let from, let to): "\(id.id)@\(from)...\(to)"
            }
        }

        // Commits never change. The name of a branch leads somewhere else every day.
        fileprivate var isFixed: Bool {
            func isCommit(_ name: String) -> Bool { name.count >= 40 && name.allSatisfy(\.isHexDigit) }
            switch self {
            case .commit: return true
            case .range(_, let from, let to), .news(_, let from, let to): return isCommit(from) && isCommit(to)
            }
        }
    }

    let source: Source
    private(set) var change: Change?
    private(set) var content: Manuscript?
    // The commits it is about, the newest first. Lists mostly told already who wrote them, and why.
    var commits: [Commit]? {
        guard let change else { return known }
        guard case .commit(let project, let sha) = source else { return change.commits }
        return change.commits.map { $0.completed(by: pocket.commit(project, sha)) }
    }
    // The one commit it is about.
    var commit: Commit? { if case .commit = source { commits?.first } else { nil } }

    private var known: [Commit]? {
        let (first, last): (String?, String)
        switch source {
        case .commit(let project, let sha): return pocket.commit(project, sha).map { [$0] }
        case .range(_, let from, let to), .news(_, let from, let to): (first, last) = (from, to)
        }
        // One after the other, for as long as nothing was merged between them.
        var commits: [Commit] = []
        var next = last
        while next != first {
            guard commits.count < 250, let commit = pocket.commit(project, next), commit.parents.count == 1 else {
                return nil
            }
            commits.append(commit)
            next = commit.parents[0]
        }
        return commits.isEmpty ? nil : commits
    }

    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }
    var project: Project { source.project }

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader

    init(_ source: Source, in pocket: Pocket) {
        (self.source, self.pocket, loader) = (source, pocket, Loader(pocket, goesFirst: true))
    }

    // What came since the last visit would count as read by this, so that has to wait.
    func warm() {
        guard content == nil, !isLoading, case .commit = source else { return }
        loader.begin(hasContent: true) { [self, source] turn in
            let (disk, scope) = (turn.reader.disk, turn.reader.scope)
            let saved = await disk.load(Change.self, key: Reading.changeKey(source.key), scope: scope)
            if let saved { try await present(saved, turn) }
        }
    }

    func start() { begin() }

    func stop() { loader.stop() }

    func reopen() { stop() }

    func resume(now: Date) { if !isLoading, error != nil { begin() } }

    func refresh() async {
        begin()
        await loader.finish()
    }

    private func begin() {
        loader.begin(hasContent: self.content != nil) { [self, source] turn in
            let reader = turn.reader
            let key = Reading.changeKey(source.key)
            if content == nil {
                if let saved = await reader.disk.load(Change.self, key: key, scope: reader.scope) {
                    try await present(saved, turn)
                }
            }
            if source.isFixed, change?.files.warnings.isEmpty == true { return }
            let next = try await reader.load(source)
            try loader.check(turn)
            pocket.answered()
            try await present(next, turn)
            try await reader.disk.save(next, key: key, scope: reader.scope)
        }
    }

    private func present(_ next: Change, _ turn: Loader.Turn) async throws {
        let result = try await turn.reader.render(next, as: source.key)
        try loader.check(turn)
        pocket.meet(next.commits)
        (change, content) = (next, result)
        // What is new is on the page now.
        switch source {
        case .news(let id, _, let to): if pocket.ledger[id]?.head == to { pocket.ledger.catchUp(id) }
        case .range(let project, let from, _):
            if pocket.ledger[project]?.before?.head == from { pocket.ledger.catchUp(project) }
        case .commit: break
        }
    }

    func source(_ file: ChangedFile) async throws -> SourceFile {
        guard !loader.hasEnded else { throw CancellationError() }
        pocket.downloads.hold()
        defer { pocket.downloads.release() }
        let result = try await pocket.reading.source(project, file: file)
        guard !loader.hasEnded else { throw CancellationError() }
        return result
    }

    // There is no place in what is not there yet.
    private var left: Pocket.Position? { content == nil ? nil : pocket.position(in: source.key) }

    var focusPath: String? { left?.file }
    var focusLine: Int? { left?.line }
    var focusStep: Int? { left?.step }
    var focusTalk: String? { left?.talk }
    var focusPart: Double? { left?.part }

    func remember(file: String, line: Int?, step: Int?, talk: String?, part: Double?) {
        guard !loader.hasEnded else { return }
        pocket.remember(source.key, revision: source.key, file: file, line: line, step: step, talk: talk, part: part)
    }

    func isNew(_ comment: ReviewComment) -> Bool { false }

    // A file that is put away here is put away in its pull request as well.
    private var shelf: String { if case .news(let id, _, _) = source { id.id } else { source.key } }

    func isViewed(_ file: ChangedFile) -> Bool { pocket.viewed[file, in: shelf] ?? false }

    func setViewed(_ file: ChangedFile, _ isViewed: Bool) {
        guard !loader.hasEnded else { return }
        pocket.viewed.set(file, in: shelf, isViewed)
    }
}

extension Reading {
    fileprivate func render(_ change: Change, as revision: String) async throws -> Manuscript {
        try Task.checkCancellation()
        return try Annotation.content(revision, files: change.files.items, warnings: change.files.warnings)
    }

    fileprivate func load(_ source: DiffModel.Source) async throws -> Change {
        switch source {
        case .commit(let project, let sha): return try await service.commit(project, sha)
        case .range(let project, let from, let to): return try await service.compare(project, from, to)
        case .news(let id, let from, let to): return try await news(id, from, to)
        }
    }

    // GitHub compares with where two commits parted. Right after new commits that is the version that was read. After a
    // branch was rewritten it is not, and then the files tell by themselves which of them changed.
    private func news(_ id: PullID, _ from: String, _ to: String) async throws -> Change {
        async let request = service.compare(id.project, from, to)
        let saved = await cached(id)
        let files: Batch<ChangedFile>
        if let saved, saved.pull.head == to, saved.hasAllFiles {
            files = saved.changes
        } else {
            files = try await service.files(id)
        }
        let result: Result<Change, any Error>
        do { result = .success(try await request) } catch { result = .failure(error) }
        try Task.checkCancellation()
        if case .success(let change) = result, change.standing == .ahead {
            // What came in from the branch below is no part of the pull request.
            let own = Set(files.items.map(\.path))
            let changes = change.files.items.filter { own.contains($0.path) }
            return Change(
                commits: change.commits, count: change.count,
                files: Batch(items: changes, warnings: change.files.warnings), standing: .ahead)
        }
        if case .failure(let error) = result, error as? ReaderError == .offline { throw error }
        let old = await self.files(of: id, at: from)
        let changes = files.items.filter { old?[$0.path] != $0.sha }
        var warnings = files.warnings
        if old == nil { warnings.append("The branch was rewritten. All of its changes are shown.") }
        return Change(
            commits: [], count: 0, files: Batch(items: changes, warnings: warnings), standing: .diverged)
    }
}
