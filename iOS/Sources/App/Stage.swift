import Observation
import SwiftUI

enum Route: Codable, Hashable {
    case project(Project)
    case pull(PullID)
    case diff(DiffModel.Source)
    case file(FileModel.Place)
    case person(String)
    case history(CommitsModel.Place)
    case word(String, Project)
    case projects
}

// Where the app is: what is open, one page on top of the other, and what stands above them all.
@MainActor @Observable
final class Stage {
    enum Sheet: Hashable, Identifiable {
        case settings, signIn
        case picture(Media)
        var id: Self { self }
    }

    // A page that stands in a list with others.
    struct Neighbor {
        let route: Route
        let title: String

        init(_ commit: Commit) { (route, title) = (.diff(.commit(commit.project, commit.sha)), commit.title) }
    }

    var sheet: Sheet?
    var trouble: String?
    // Counts what is felt: a project that is pinned, a pull request that is done.
    private(set) var ticks = 0
    // The list that the page in front was opened from, to go on with the next one. It is not worth keeping.
    var neighbors: [Neighbor] = []
    // The next page of projects starts with an empty field.
    var wantsSearch = false
    private var pages: [Route] = []
    // The account the pages belong to. The next one must not ask for what only this one may see.
    private var session: UUID

    // What is seen of a page while the next one takes its place.
    @ObservationIgnored var departure: UIView?
    // A page of GitHub that is open stays when the row that led to it goes.
    @ObservationIgnored let web = WebPage()
    @ObservationIgnored private let pocket: Pocket
    @ObservationIgnored private var isRestored = false
    @ObservationIgnored private var waiting: Destination?

    init(_ pocket: Pocket) { (self.pocket, session) = (pocket, pocket.session) }

    var path: [Route] {
        get { session == pocket.session ? pages : [] }
        set { (session, pages) = (pocket.session, newValue) }
    }

    func tick() { ticks += 1 }

    func open(_ route: Route) { if path.last != route { path.append(route) } }

    // What comes after a page in the list it was opened from.
    func next(after route: Route) -> Neighbor? {
        neighbors.firstIndex { $0.route == route }.flatMap { neighbors[safe: $0 + 1] }
    }

    // The next one of a list takes the place of the one that was read.
    func replace(with route: Route, leaving page: UIView?) {
        departure = page
        path = path.dropLast() + [route]
    }

    func findProject() {
        wantsSearch = true
        open(.projects)
    }

    func open(_ link: ReviewLink) { go(to: link.pull.map { .pull($0, comment: nil) } ?? .project(link.project)) }

    func go(to destination: Destination) {
        // One that starts the app goes on top of what was open the last time.
        guard isRestored else {
            waiting = destination
            return
        }
        sheet = nil
        switch destination {
        case .project(let project): open(.project(project))
        case .pull(let id, let comment):
            if let comment { pocket.lectern(id).target = comment }
            open(.pull(id))
        case .diff(let source): open(.diff(source))
        case .file(let place): open(.file(place))
        case .person(let login): open(.person(login))
        }
    }

    // What another app or Safari sends here.
    func open(_ url: URL) {
        if let destination = Destination(url) {
            go(to: destination)
        } else {
            trouble = "This link doesn’t lead to anything that can be read here."
        }
    }

    // A link on a page. What this app can show stays in it, and the browser has the rest.
    func follow(_ url: URL) -> OpenURLAction.Result {
        guard let destination = Destination(url) else { return .systemAction }
        go(to: destination)
        return .handled
    }

    // Another project takes the place of the one in front, so the way back stays the same.
    func turn(to project: Project) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { path = path.dropLast() + [.project(project)] }
    }

    // MARK: Coming back

    private struct Record: Codable {
        let pages: [Route]
    }

    // What an earlier version kept, with a path for each of its tabs.
    private struct OldRecord: Decodable {
        enum Pane: String, Decodable { case inbox, projects, search }
        enum Page: Decodable {
            case project(Project)
            case pull(PullID)
            case repositories
        }

        let pane: Pane
        let paths: [Pane: [Page]]

        var pages: [Route] {
            (pane == .projects ? [.projects] : [])
                + (paths[pane] ?? []).compactMap { page in
                    switch page {
                    case .project(let project): .project(project)
                    case .pull(let id): .pull(id)
                    case .repositories: nil
                    }
                }
        }
    }

    var record: Data? { try? JSONEncoder().encode(Record(pages: path)) }

    func restore(_ data: Data?) {
        if let data {
            let decoder = JSONDecoder()
            path =
                (try? decoder.decode(Record.self, from: data).pages)
                ?? (try? decoder.decode(OldRecord.self, from: data).pages) ?? []
        }
        isRestored = true
        if let waiting { go(to: waiting) }
        waiting = nil
    }
}
