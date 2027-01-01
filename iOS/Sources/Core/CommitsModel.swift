import Foundation
import Observation

// The commits of a branch, or of one file on it.
@MainActor @Observable
final class CommitsModel {
    struct Place: Codable, Hashable, Sendable {
        let project: Project
        // The main one has no name here, as it can be called anything.
        var branch: String?
        var path: String?

        fileprivate var key: String { "commits/\(project.id)/\(branch ?? "")/\(path ?? "")" }
        fileprivate var isMain: Bool { branch == nil && path == nil }
    }

    let place: Place
    private var pages = Pages<Commit>()
    private(set) var main: String?
    private(set) var hasAnswered = false
    var commits: [Commit] { pages.items }
    var canLoadMore: Bool { pages.next != nil }
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader

    init(_ place: Place, in pocket: Pocket) { (self.place, self.pocket, loader) = (place, pocket, Loader(pocket)) }

    // Gets ready what is saved, while a finger still rests on what leads here.
    func warm() {
        guard commits.isEmpty, !isLoading else { return }
        loader.begin(hasContent: true) { [self] turn in try await recall(turn) }
    }

    func start() { begin() }

    func stop() { loader.stop() }

    func refresh() async {
        begin()
        await loader.finish()
    }

    private func recall(_ turn: Loader.Turn) async throws {
        let reader = turn.reader
        guard commits.isEmpty, let saved = await reader.disk.load(Log.self, key: place.key, scope: reader.scope)
        else { return }
        try loader.check(turn)
        pocket.meet(saved.commits)
        pages.begin(with: saved.commits)
        main = saved.branch
    }

    func loadMore() {
        guard let next = pages.next, !isLoading else { return }
        begin(after: next)
    }

    private func begin(after cursor: String? = nil) {
        loader.begin(hasContent: !self.commits.isEmpty) { [self, place] turn in
            let reader = turn.reader
            async let request = reader.service.history(
                place.project, of: place.branch, path: place.path, after: cursor)
            if cursor == nil { try await recall(turn) }
            let log = try await request
            try loader.check(turn)
            pocket.answered()
            pocket.meet(log.commits)
            pages.take(Page(items: log.commits, next: log.next), isFirst: cursor == nil)
            (main, hasAnswered) = (log.branch ?? main, true)
            try await reader.disk.save(
                Log(commits: Array(commits.prefix(100)), branch: main), key: place.key, scope: reader.scope)
        }
    }

    // MARK: News

    // The list is in front, so what is on it counts as seen the next time.
    func see() {
        guard place.isMain, hasAnswered, let head = commits.first?.sha else { return }
        pocket.ledger.see(place.project, head: head)
    }

    // What was the newest one at the last visit, until what came since then was looked at.
    var before: Ledger.Visit? {
        place.isMain ? pocket.ledger[place.project]?.before(commits.first?.sha ?? "") : nil
    }

    // How many came since then. All of them when that one is not on the list any more.
    var newCount: Int {
        guard let before else { return 0 }
        return commits.firstIndex { $0.sha == before.head } ?? commits.count
    }

    func catchUp() { pocket.ledger.catchUp(place.project) }
}

// The commits of a pull request, the oldest first, to read them one after the other.
@MainActor @Observable
final class SeriesModel {
    private(set) var commits: [Commit]?
    private(set) var warnings: [String] = []
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }

    @ObservationIgnored private let id: PullID
    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader
    // The newest commit the list was asked for with. It stays the same until something is pushed.
    @ObservationIgnored private var head: String?

    init(_ id: PullID, in pocket: Pocket) { (self.id, self.pocket, loader) = (id, pocket, Loader(pocket)) }

    func start(head: String) {
        guard head != self.head || commits == nil, !(isLoading && head == self.head) else { return }
        self.head = head
        loader.begin(hasContent: self.commits != nil) { [self, id] turn in
            let (reader, key) = (turn.reader, "series/\(id.id)/\(head)")
            if let saved = await reader.disk.load(Batch<Commit>.self, key: key, scope: reader.scope) {
                try loader.check(turn)
                pocket.meet(saved.items)
                (commits, warnings) = (saved.items, saved.warnings)
                return
            }
            let found = try await reader.service.commits(id)
            try loader.check(turn)
            pocket.answered()
            pocket.meet(found.items)
            (commits, warnings) = (found.items, found.warnings)
            try await reader.disk.save(found, key: key, scope: reader.scope)
        }
    }

    func stop() { loader.stop() }
}

// The names of the branches, which are only asked for when another one is wanted.
@MainActor @Observable
final class BranchesModel {
    private(set) var names: [String]?
    var error: String? { loader.error }

    @ObservationIgnored private let project: Project
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private let pocket: Pocket

    init(_ project: Project, in pocket: Pocket) {
        (self.project, self.pocket, loader) = (project, pocket, Loader(pocket))
    }

    func start() {
        loader.begin(hasContent: self.names != nil) { [self, project] turn in
            let (reader, key) = (turn.reader, "branches/\(project.id)")
            async let request = reader.service.branches(project)
            if names == nil {
                let saved = await reader.disk.load([String].self, key: key, scope: reader.scope)
                try loader.check(turn)
                names = saved
            }
            let found = try await request
            try loader.check(turn)
            pocket.answered()
            names = found
            try await reader.disk.save(found, key: key, scope: reader.scope)
        }
    }

    func stop() { loader.stop() }
}

// What is checked for a commit. It changes all the time, so it is never kept.
@MainActor @Observable
final class ChecksModel {
    private(set) var checks: [Check]?
    // What there is to say about checks that are missing from it.
    private(set) var note: String?
    // This sign-in may not read any. That is no failure, and trying again would not help.
    private(set) var isDenied = false
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }

    @ObservationIgnored private let project: Project
    @ObservationIgnored private let sha: String
    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader

    init(_ project: Project, _ sha: String, in pocket: Pocket) {
        (self.project, self.sha, self.pocket, loader) = (project, sha, pocket, Loader(pocket))
    }

    func start() {
        loader.begin(hasContent: self.checks != nil) { [self, project, sha] turn in
            let batch: Batch<Check>
            do { batch = try await turn.reader.service.checks(project, sha) } catch ReaderError.denied {
                try loader.check(turn)
                pocket.answered()
                (checks, note, isDenied) = (nil, nil, true)
                return
            }
            try loader.check(turn)
            pocket.answered()
            (note, isDenied) = (batch.warnings.first, false)
            let found = batch.items
            // What went wrong comes first, and what nobody has to look at last.
            let order: [Check.Result] = [.failed, .running, .passed, .skipped]
            checks = order.flatMap { result in
                found.filter { $0.result == result }.sorted {
                    ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id)
                }
            }
        }
    }

    func refresh() async {
        start()
        await loader.finish()
    }

    func stop() { loader.stop() }
}
