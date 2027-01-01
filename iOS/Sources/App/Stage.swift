import Observation
import SwiftUI

enum Pane: String, Codable, Hashable { case inbox, projects, search }

enum Route: Codable, Hashable {
    case project(Project)
    case pull(PullID)
    case repositories
}

// Where the app is: the tab in front, what is open in each of them, and what stands above them all.
@MainActor @Observable
final class Stage {
    enum Sheet: Identifiable {
        case settings, signIn, picker
        var id: Self { self }
    }

    var pane = Pane.inbox
    var sheet: Sheet?
    var trouble: String?
    // Counts what is felt: a project that is pinned, a pull request that is done.
    private(set) var ticks = 0
    private var paths: [Pane: [Route]] = [:]
    // The account the paths belong to. The next one must not ask for what only this one may see.
    private var session: UUID

    // A page of GitHub that is open stays when the row that led to it goes.
    @ObservationIgnored let web = WebPage()
    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private var isRestored = false
    @ObservationIgnored private var waiting: ReviewLink?

    init(_ pocket: Pocket) { (self.pocket, session) = (pocket, pocket.session) }

    func path(_ pane: Pane) -> [Route] { session == pocket.session ? paths[pane] ?? [] : [] }

    func setPath(_ path: [Route], of pane: Pane) {
        if session != pocket.session { (session, paths) = (pocket.session, [:]) }
        paths[pane] = path
    }

    // Whether the tabs are there on the page below this one. The path can still hold the one that leaves.
    func hasTabs(below route: Route) -> Bool {
        var path = path(pane)
        if path.last == route { path.removeLast() }
        if case .pull = path.last { return false }
        return true
    }

    func tick() { ticks += 1 }

    func open(_ route: Route) {
        let path = path(pane)
        if path.last != route { setPath(path + [route], of: pane) }
    }

    func open(_ link: ReviewLink) {
        // One that starts the app goes on top of what was open the last time.
        guard isRestored else {
            waiting = link
            return
        }
        sheet = nil
        open(link.pull.map(Route.pull) ?? .project(link.project))
    }

    func open(_ url: URL) {
        do { open(try ReviewLink(url.absoluteString)) } catch { trouble = error.localizedDescription }
    }

    // Another project takes the place of the one in front, so the way back stays the same.
    func turn(to project: Project) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { setPath(path(pane).dropLast() + [.project(project)], of: pane) }
    }

    // MARK: Coming back

    private struct Record: Codable {
        let pane: Pane
        let paths: [Pane: [Route]]
    }

    var record: Data? {
        let paths = session == pocket.session ? paths : [:]
        return try? JSONEncoder().encode(Record(pane: pane, paths: paths))
    }

    func restore(_ data: Data?) {
        if let record = data.flatMap({ try? JSONDecoder().decode(Record.self, from: $0) }) {
            (pane, paths, session) = (record.pane, record.paths, pocket.session)
        }
        isRestored = true
        if let waiting { open(waiting) }
        waiting = nil
    }
}
