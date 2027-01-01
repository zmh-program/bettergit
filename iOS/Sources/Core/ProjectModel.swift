import Foundation
import Observation

// The pull requests of one project.
@MainActor @Observable
final class ProjectModel {
    let project: Project
    // As they were listed.
    private var rows: [Pull] = []
    private(set) var filter: PullFilter
    private(set) var canLoadMore = false
    var isLoading: Bool { loader.isLoading }
    var error: String? { loader.error }

    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private var next: String?

    init(_ project: Project, in pocket: Pocket) {
        (self.project, self.pocket, loader) = (project, pocket, Loader(pocket))
        filter = pocket.filter(of: project)
        rows = pocket.list(Reading.listKey(project, filter)) ?? []
    }

    var pulls: [Pull] { rows.map(pocket.current).filter { filter.includes($0.state) } }

    func start() { begin() }

    func stop() { loader.stop() }

    func refresh() async {
        begin()
        await loader.finish()
    }

    func loadMore() {
        guard canLoadMore && !isLoading else { return }
        begin(after: next)
    }

    func show(_ filter: PullFilter) {
        guard filter != self.filter, !loader.hasEnded else { return }
        self.filter = filter
        (canLoadMore, next) = (false, nil)
        pocket.setFilter(filter, of: project)
        // Until the answer is there, what fits of the last list stays.
        rows = pocket.list(Reading.listKey(project, filter)) ?? rows
        begin()
    }

    private func begin(after cursor: String? = nil) {
        loader.begin(hasContent: !self.pulls.isEmpty) { [self, filter] turn in
            pocket.visit(project)
            let reader = turn.reader
            let key = Reading.listKey(project, filter)
            do {
                async let request = reader.service.pulls(project, filter, after: cursor)
                if cursor == nil, pulls.isEmpty {
                    let saved = await reader.disk.load([Pull].self, key: key, scope: reader.scope)
                    try loader.check(turn)
                    if let saved {
                        rows = saved
                        pocket.keep(saved, as: key, areSaved: true)
                    }
                }
                let page = try await request
                try loader.check(turn)
                pocket.answered()
                take(page, isFirst: cursor == nil)
                pocket.keep(rows, as: key)
                try await reader.disk.save(rows, key: key, scope: reader.scope)
            } catch ReaderError.offline {
                let readable = await reader.disk.recentReviews(project, scope: reader.scope)
                try loader.check(turn)
                pocket.meet(readable, areSaved: true)
                var seen = Set<PullID>()
                rows = (readable + rows).filter { seen.insert($0.id).inserted }
                canLoadMore = false
                throw ReaderError.offline
            }
        }
    }

    private func take(_ page: Page<Pull>, isFirst: Bool) {
        var seen = Set<PullID>()
        if isFirst, next != nil, let last = page.items.last, rows.contains(where: { $0.id == last.id }) {
            // A list that was read further keeps its length. What changed has moved to the top.
            let new = Set(page.items.map(\.id))
            rows = page.items + rows.filter { !new.contains($0.id) && $0.updated <= last.updated }
            canLoadMore = true
            return
        }
        rows = ((isFirst ? [] : rows) + page.items).filter { seen.insert($0.id).inserted }
        next = page.next
        canLoadMore = next != nil
    }
}
