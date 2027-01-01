import Foundation
import Observation

// What asks for attention across every project.
@MainActor @Observable
final class InboxModel {
    private(set) var feed: Feed?
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }
    var showsDone = false { didSet { lingering = [] } }
    var showsUnreadOnly = false { didSet { lingering = [] } }
    // Read while only unread ones are shown. They stay until the next refresh, so no row leaves under a finger.
    private var lingering: Set<PullID> = []

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader

    init(_ pocket: Pocket) { (self.pocket, loader) = (pocket, Loader(pocket)) }

    // Every section with all it holds, also what is done. What was learned since the feed came changes no places.
    private var everything: [InboxSection] {
        (feed?.sections(pinned: pocket.pinned) ?? []).map { section in
            var section = section
            section.pulls = section.pulls.map(pocket.current)
            return section
        }
    }

    var sections: [InboxSection] {
        let ledger = pocket.ledger
        return everything.compactMap { section in
            var section = section
            section.pulls.removeAll { pull in
                if !showsDone, ledger.isDone(pull) { return true }
                return showsUnreadOnly && !pocket.isUnread(pull) && !lingering.contains(pull.id)
            }
            return section.pulls.isEmpty ? nil : section
        }
    }

    var unread: [Pull] {
        let ledger = pocket.ledger
        return everything.flatMap(\.pulls).filter { pocket.isUnread($0) && !ledger.isDone($0) }
    }

    var hasDone: Bool {
        let ledger = pocket.ledger
        return everything.contains { $0.pulls.contains(where: ledger.isDone) }
    }

    func holds(_ id: PullID) -> Bool { everything.contains { $0.pulls.contains { $0.id == id } } }

    // What is left to read once this one is done.
    func next(after id: PullID) -> Pull? { unread.first { $0.id != id } }

    func opened(_ id: PullID) {
        if showsUnreadOnly { lingering.insert(id) }
    }

    func markAllRead() { pocket.ledger.markRead(unread) }

    func start() {
        guard feed == nil else { return refreshIfStale() }
        begin()
    }

    func refresh() async {
        begin()
        await loader.finish()
    }

    func refreshIfStale(now: Date = .now) {
        guard !isLoading, now.timeIntervalSince(feed?.fetched ?? .distantPast) > 60 else { return }
        begin()
    }

    func reload() { begin() }

    private func begin() {
        loader.begin(hasContent: self.feed != nil) { [self] turn in
            let reader = turn.reader
            async let request = Self.load(reader, pocket.pinned, isGuest: pocket.account == nil)
            if feed == nil {
                let saved = await reader.disk.load(Feed.self, key: Reading.inboxKey, scope: reader.scope)
                try loader.check(turn)
                if let saved {
                    feed = saved
                    pocket.meet(saved, isSaved: true)
                }
            }
            let next = try await request
            try loader.check(turn)
            pocket.answered()
            let whole = next.recovering(feed)
            feed = whole
            lingering = []
            pocket.meet(whole)
            if pocket.downloadsInbox, pocket.account != nil, !pocket.isConstrained {
                pocket.downloads.run(unread, with: reader)
            }
            try await reader.disk.save(whole, key: Reading.inboxKey, scope: reader.scope)
        }
    }

    private nonisolated static func load(_ reader: Reading, _ projects: [Project], isGuest: Bool) async throws -> Feed {
        // Without an account and a project there is nothing to look for.
        if isGuest, projects.isEmpty {
            return Feed(requested: [], authored: [], projects: [], closedAuthored: [], closedProjects: [])
        }
        return try await reader.service.inbox(projects, closedSince: Date(timeIntervalSinceNow: -7 * 86_400))
    }
}
