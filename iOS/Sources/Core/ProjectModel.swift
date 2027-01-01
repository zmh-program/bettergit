import Foundation
import Observation

// A list that comes in pages.
struct Pages<Item: Identifiable & Sendable> {
    private(set) var items: [Item] = []
    private(set) var next: String?

    init(_ items: [Item] = []) { self.items = items }

    mutating func begin(with items: [Item]) { (self.items, next) = (items, nil) }

    mutating func take(_ page: Page<Item>, isFirst: Bool) {
        if isFirst, next != nil, let last = page.items.last,
            let place = items.firstIndex(where: { $0.id == last.id })
        {
            // A list that was read further keeps its length. What changed has moved to the top.
            let new = Set(page.items.map(\.id))
            items = page.items + items[(place + 1)...].filter { !new.contains($0.id) }
            return
        }
        var seen = Set<Item.ID>()
        items = ((isFirst ? [] : items) + page.items).filter { seen.insert($0.id).inserted }
        next = page.next
    }

    mutating func end() { next = nil }
}

// The pull requests of one project, the open ones apart from those that are done.
@MainActor @Observable
final class ProjectModel {
    let project: Project

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let open: PullList
    @ObservationIgnored private let past: PullList

    init(_ project: Project, in pocket: Pocket) {
        (self.project, self.pocket) = (project, pocket)
        (open, past) = (PullList(project, .open, in: pocket), PullList(project, .past, in: pocket))
    }

    private func list(_ filter: PullFilter) -> PullList { filter == .open ? open : past }

    // No row moves for what was learned since its list came. One that was merged goes to the others.
    func pulls(_ filter: PullFilter) -> [Pull] {
        let own = list(filter).pages.items
        let other = list(filter == .open ? .past : .open).pages.items
        let known = Set(own.map(\.id))
        return (other.filter { !known.contains($0.id) } + own).map(pocket.current).filter { filter.includes($0.state) }
    }

    var pulls: [Pull] { pulls(.open) + pulls(.past) }
    var isLoading: Bool { open.isLoading || past.isLoading }
    var error: String? { open.error ?? past.error }

    func isLoading(_ filter: PullFilter) -> Bool { list(filter).isLoading }
    func error(_ filter: PullFilter) -> String? { list(filter).error }
    func hasAnswered(_ filter: PullFilter) -> Bool { list(filter).hasAnswered }
    func canLoadMore(_ filter: PullFilter) -> Bool { list(filter).pages.next != nil }

    // Gets ready what is saved, while a finger still rests on what leads here.
    func warm() {
        open.warm()
        past.warm()
    }

    // Those that are done are only asked for once they come into sight.
    func start(_ filter: PullFilter = .open) { list(filter).begin() }

    func stop() {
        open.stop()
        past.stop()
    }

    func refresh() async {
        open.begin()
        if past.isStarted { past.begin() }
        await open.finish()
        await past.finish()
    }

    func loadMore(_ filter: PullFilter) { list(filter).loadMore() }
}

@MainActor @Observable
private final class PullList {
    let project: Project
    let filter: PullFilter
    private(set) var pages: Pages<Pull>
    // GitHub said what there is, so an empty list is known to be empty.
    private(set) var hasAnswered = false
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }

    @ObservationIgnored private(set) var isStarted = false
    // Only what other lists told of this project is there so far.
    @ObservationIgnored private var isGlimpse: Bool
    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader

    init(_ project: Project, _ filter: PullFilter, in pocket: Pocket) {
        (self.project, self.filter, self.pocket, loader) = (project, filter, pocket, Loader(pocket))
        let all = pocket.list(Reading.oldListKey(project))?.filter { filter.includes($0.state) }
        let list = pocket.list(Reading.listKey(project, filter)) ?? all
        isGlimpse = list == nil
        pages = Pages(
            list
                ?? pocket.knownPulls.filter { $0.id.project == project && filter.includes($0.state) }
                .sorted { $0.updated > $1.updated })
    }

    func warm() {
        guard isGlimpse, !isLoading else { return }
        loader.begin(hasContent: true) { [self] turn in try await recall(turn) }
    }

    private func recall(_ turn: Loader.Turn) async throws {
        guard isGlimpse else { return }
        let key = Reading.listKey(project, filter)
        let saved = await saved(turn.reader, key)
        try loader.check(turn)
        guard let saved else { return }
        isGlimpse = false
        // Another list can have been newer.
        var seen = Set<PullID>()
        let all = (pages.items + saved).filter { seen.insert($0.id).inserted }
        pages.begin(with: all.sorted { $0.updated > $1.updated })
        pocket.keep(saved, as: key, areSaved: true)
    }

    func stop() { loader.stop() }

    func finish() async { await loader.finish() }

    func loadMore() {
        guard let next = pages.next, !isLoading else { return }
        begin(after: next)
    }

    func begin(after cursor: String? = nil) {
        isStarted = true
        loader.begin(hasContent: !self.pages.items.isEmpty) { [self] turn in
            pocket.visit(project)
            let reader = turn.reader
            let key = Reading.listKey(project, filter)
            do {
                async let request = reader.service.pulls(project, filter, after: cursor)
                if cursor == nil { try await recall(turn) }
                let page = try await request
                try loader.check(turn)
                pocket.answered()
                pages.take(page, isFirst: cursor == nil)
                (hasAnswered, isGlimpse) = (true, false)
                pocket.keep(pages.items, as: key)
                try await reader.disk.save(pages.items, key: key, scope: reader.scope)
            } catch ReaderError.offline {
                let readable = await reader.disk.recentReviews(project, scope: reader.scope)
                try loader.check(turn)
                pocket.meet(readable, areSaved: true)
                var seen = Set<PullID>()
                pages.begin(
                    with: (readable.filter { filter.includes($0.state) } + pages.items)
                        .filter { seen.insert($0.id).inserted })
                throw ReaderError.offline
            }
        }
    }

    private func saved(_ reader: Reading, _ key: String) async -> [Pull]? {
        if let saved = await reader.disk.load([Pull].self, key: key, scope: reader.scope) { return saved }
        let all = await reader.disk.load([Pull].self, key: Reading.oldListKey(project), scope: reader.scope)
        return all?.filter { filter.includes($0.state) }
    }
}
