import AppKit
import BetterGitCore
import Combine
import Observation
import SwiftUI

// How a click or key adds to what is already chosen.
enum Pick { case one, toggle, extend }

@MainActor @Observable
final class Browser {
    enum Place: Hashable {
        case inbox
        case project(Repository)
    }

    enum Section: String, CaseIterable {
        case pulls = "Pulls"
        case commits = "Commits"
        case branches = "Branches"
        case worktrees = "Worktrees"
        case files = "Files"
    }

    enum PullState: String, CaseIterable {
        case open = "Open"
        case merged = "Merged"
        case closed = "Closed"
        case all = "All"
        func contains(_ pr: PullRequest) -> Bool { self == .all || pr.state == rawValue.uppercased() }
    }

    enum Mode: String {
        case changes = "Changes"
        case conversation = "Conversation"
    }

    enum Tab: String, CaseIterable {
        case files = "Files"
        case commits = "Commits"
    }

    struct Room: Equatable {
        static let code = 520.0
        var sidebar = true, files = true
    }

    // What the window has to give, and what each pane takes of it.
    struct Space: Equatable {
        var width = 0.0, sidebar = 200.0, list = 316.0, files = 264.0

        // The lists give way to the code before anything else does.
        var lists: Double { min(list, max(304, width - Room.code)) }

        // What is left beside the code and the lists.
        func spare(for panes: Panes) -> Double { width - (panes.list ? lists : 0) - Room.code }

        func room(for panes: Panes) -> Room {
            let spare = spare(for: panes)
            return Room(sidebar: spare >= sidebar + (panes.files ? files : 0), files: spare >= files)
        }
    }

    enum Drawer { case sidebar, files }

    struct PullKey: Hashable {
        let repo: Repository
        let openOnly: Bool
    }
    struct CommitKey: Hashable {
        let repo: Repository
        let ref, search: String
    }
    struct TreeKey: Hashable {
        let repo: Repository
        let ref: String
    }
    struct Trail: Hashable {
        let repo: Repository
        let base, head: String
    }

    private struct Memory {
        let picks: [Subject]
        let selection: Subject?
        let lens: Lens
    }

    let library: Library
    let preferences: Preferences

    private(set) var place = Place.inbox
    private(set) var section = Section.pulls
    private(set) var picks: [Subject] = []
    private(set) var selection: Subject?
    private(set) var lens = Lens.all
    // A drawer of files has nothing to show once what is read is a lone file.
    private(set) var reading: Reading? { didSet { if drawer == .files, !hasFiles { drawer = nil } } }
    // The code hears of it at once, before the view around it is brought up to date.
    var mode = Mode.changes { didSet { if mode != oldValue { canvas?.isReading = readsCode } } }
    var tab = Tab.files
    var filter = "" { didSet { if section == .commits, filter != oldValue { searchCommits() } } }
    var pullState = PullState.open { didSet { if pullState != oldValue { load() } } }
    var panes: Panes { didSet { preferences.panes = panes } }
    // A drawer stands in for a pane that has no room. When the room is there again, the pane takes its place.
    var room = Room() {
        didSet {
            guard room != oldValue, let drawer, drawer == .sidebar ? room.sidebar : room.files else { return }
            self.drawer = nil
            if drawer == .sidebar { panes.sidebar = true } else { panes.files = true }
        }
    }
    // What the room is worked out from. It tells how much of it is left once the panes change.
    @ObservationIgnored var space: Space?
    var drawer: Drawer?
    var showsPalette = false { didSet { if oldValue, !showsPalette { focusCode() } } }
    var showsHelp = false
    var showsProjects = false
    var settings: Repository?
    var isFullScreen = false
    var isSearching = false
    private(set) var searches = 0
    var search = Search()
    var isPastTitle = false

    let pulls: Query<PullKey, [PullRequest]>
    let commits: Query<CommitKey, [Commit]>
    let branches: Query<Repository, [Branch]>
    let worktrees: Query<Repository, [Worktree]>
    let trees: Query<TreeKey, Tree>
    let trail: Query<Trail, [Commit]>
    let reader: Query<Reading, Book>
    private(set) var worktreeStats: [String: Stats] = [:]
    var expanded: [Repository: Set<String>] = [:]

    @ObservationIgnored weak var canvas: Canvas?
    private var refs: [Repository: String] = [:]
    private var bases: [Repository: String] = [:]
    @ObservationIgnored private var remembered: [String: Memory] = [:]
    @ObservationIgnored private var anchor: Subject?
    @ObservationIgnored private var mark: Commit?
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var hasMore: Set<String> = []
    @ObservationIgnored private var counted: Set<Repository> = []
    @ObservationIgnored private var reviewObserver: AnyCancellable?

    init(library: Library, preferences: Preferences) {
        self.library = library
        self.preferences = preferences
        panes = preferences.panes
        let backend = library.backend
        let shelf = Shelf()
        pulls = Query(
            isSame: ==,
            seed: { key in
                let saved = await backend.cachedPulls(key.repo)
                // Nothing saved is an answer once GitHub was asked. Before that it only means that nothing is known.
                return saved.isEmpty && !library.knowsPulls(of: key.repo) ? nil : saved
            },
            fetch: { key in
                let fresh = try await backend.pulls(key.repo, page: 1, openOnly: key.openOnly)
                library.offerForWarming(fresh, for: key.repo)
                let merged = await backend.cachedPulls(key.repo)
                if key.openOnly { await library.receive(merged.isEmpty ? fresh : merged, for: key.repo) }
                return merged.isEmpty ? fresh : merged
            })
        commits = Query(
            isSame: ==,
            fetch: { try await backend.commits($0.repo, ref: $0.ref, skip: 0, limit: 100, search: $0.search) })
        branches = Query(isSame: ==, fetch: { try await backend.branches($0) })
        worktrees = Query(isSame: ==, fetch: { try await backend.worktrees($0) })
        trees = Query(
            isSame: { $0.paths == $1.paths }, fetch: { await Tree.read(try await backend.paths($0.repo, ref: $0.ref)) })
        trail = Query(
            isFinal: { _ in true },
            fetch: {
                try await backend.commits($0.repo, ref: "\($0.base)..\($0.head)", skip: 0, limit: 250, search: "")
            }
        )
        reader = Query(
            isFinal: { _ in true }, isRevision: { $0.item == $1.item },
            fetch: { try await Book.open($0, backend: backend, shelf: shelf) })
        library.reach.whenWorthAsking { [weak self] in self?.recover() }
        reviewObserver = DistributedNotificationCenter.default().publisher(for: InsightRequest.published)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notice in
                guard let self, let token = notice.object as? String else { return }
                library.insights.invalidateExternal(token)
                guard let book else { return }
                for chapter in book.chapters {
                    guard let question = chapter.guide(in: preferences.language),
                        question.request.notificationID == token
                    else { continue }
                    Task { await library.insights.readWarmSnapshot(question) }
                }
            }
    }

    var listKey: String { memoryKey + (section == .commits && repo != nil ? repo.map(ref) ?? "" : "") }

    var repo: Repository? { if case .project(let repo) = place { repo } else { nil } }
    var book: Book? { reader.value }
    var page: Page? { book?.page }
    // Whether the code is what the reader shows, and not the conversation or what stands in for a book.
    var readsCode: Bool { book != nil && (mode == .changes || book?.speaker == nil) }

    var entries: [Subject] {
        guard case .project(let repo) = place else { return library.inbox.filter { matches($0) } }
        switch section {
        case .pulls:
            guard pulls.result?.key.repo == repo else { return [] }
            return (pulls.value ?? []).filter(pullState.contains).map { Subject(repo: repo, kind: .pull($0, .all)) }
                .filter { matches($0) }
        case .commits:
            guard commits.result?.key.repo == repo else { return [] }
            return (commits.value ?? []).map { Subject(repo: repo, kind: .commit($0)) }
        case .branches:
            guard branches.result?.key == repo, let base = base(for: repo), let all = branches.value else { return [] }
            let local = Dictionary(
                all.filter { !$0.remote }.map { ($0.name, $0.sha) }, uniquingKeysWith: { first, _ in first })
            let listed = all.filter { branch in
                let name = branch.name.drop { $0 != "/" }.dropFirst()
                return branch.name != base && !(branch.remote && local[String(name)] == branch.sha)
            }
            // The branches of this Mac come first, each group in the order of its latest commits.
            return (listed.filter { !$0.remote } + listed.filter(\.remote))
                .map { Subject(repo: repo, kind: .branch($0.name, base: base)) }.filter { matches($0) }
        case .worktrees:
            guard worktrees.result?.key == repo else { return [] }
            return (worktrees.value ?? []).map { Subject(repo: repo, kind: .worktree($0, base: nil)) }.filter {
                matches($0)
            }
        case .files: return []
        }
    }

    enum Status: Equatable {
        case waiting, loading, ready
        case failed(String)
        case stale(String)
    }

    var status: Status {
        guard let repo else {
            if !library.inbox.isEmpty { return library.failure.map(Status.stale) ?? .ready }
            if library.isRefreshing { return .loading }
            return library.failure.map(Status.failed) ?? .ready
        }
        return switch section {
        case .pulls: status(of: pulls) { $0.repo == repo }
        case .commits: status(of: commits) { $0.repo == repo }
        case .branches: status(of: branches) { $0 == repo }
        case .worktrees: status(of: worktrees) { $0 == repo }
        case .files: status(of: trees) { $0.repo == repo }
        }
    }

    // What keeps the list from being up to date.
    var trouble: Trouble? {
        switch status {
        case .failed(let failure), .stale(let failure): Trouble(failure)
        default: nil
        }
    }

    // Being offline is said once, in the first pane from the left that is in view.
    enum Seat { case sidebar, list, reader }

    var seat: Seat? {
        guard library.reach.isOffline else { return nil }
        if isShowing(.sidebar) { return .sidebar }
        return panes.list ? .list : .reader
    }

    // What is said under the list: why its rows are not up to date. That there is no connection is left to the one
    // place that says so.
    var footnote: Trouble? {
        guard case .stale(let failure) = status, !Trouble(failure).isOffline else { return nil }
        return Trouble(failure)
    }

    // What is left to say about comments that could not be brought up to date. Being offline only needs a word when
    // there are no comments to show at all, and a failure the list has met as well is said under the list.
    func remark(on page: Page) -> String? {
        guard let failure = page.discussionFailure else { return nil }
        if Trouble(failure).isOffline {
            return page.discussion == nil ? "Comments show once there is a connection." : nil
        }
        return panes.list && footnote?.failure == failure ? nil : failure
    }

    var isListing: Bool {
        switch section {
        case .pulls: pulls.isLoading
        case .commits: commits.isLoading
        case .branches: branches.isLoading
        case .worktrees: worktrees.isLoading
        case .files: trees.isLoading
        }
    }

    private func status<Key, Value>(of query: Query<Key, Value>, belongs: (Key) -> Bool) -> Status {
        guard let result = query.result, belongs(result.key) else { return .waiting }
        if let failure = result.failure { return result.value == nil ? .failed(failure) : .stale(failure) }
        return result.value == nil ? .loading : .ready
    }

    private func matches(_ subject: Subject) -> Bool {
        guard !filter.isEmpty else { return true }
        let text =
            switch subject.kind {
            case .pull(let pr, _):
                "\(pr.title) #\(pr.number) \(pr.author) \(pr.headBranch) \(subject.repo.name) "
                    + library.title(of: subject.repo)
            case .worktree(let tree, _): "\(tree.path) \(tree.branch)"
            default: subject.title
            }
        return filter.split(separator: " ").allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }

    func branch(named name: String) -> Branch? { branches.value?.first { $0.name == name } }

    func refTitle(for repo: Repository) -> String {
        let ref = ref(for: repo)
        if let name = branchName(of: ref, in: repo) { return name }
        if ref == "HEAD" { return "Current checkout" }
        return ref.count >= 40 && ref.allSatisfy(\.isHexDigit) ? String(ref.prefix(7)) : ref
    }

    // The row of the branch picker that stands for the revision in view.
    func refChoice(for repo: Repository) -> String {
        let ref = ref(for: repo)
        return ref == "HEAD" ? ref : branchName(of: ref, in: repo) ?? ref
    }

    // A revision goes by the name of a branch: its own, or the branch that ends at that commit.
    private func branchName(of ref: String, in repo: Repository) -> String? {
        let all = branches.cached(repo) ?? []
        if ref == "HEAD" { return all.first(where: \.current)?.name }
        if all.contains(where: { $0.name == ref }) { return ref }
        let tips = all.filter { $0.sha == ref }
        return (tips.first(where: \.current) ?? tips.first { !$0.remote } ?? tips.first)?.name
    }

    var hasFiles: Bool {
        guard let reading else { return false }
        return reading.single?.file == nil
    }

    func ref(for repo: Repository) -> String { refs[repo] ?? "HEAD" }

    func setRef(_ ref: String, for repo: Repository) {
        refs[repo] = ref
        load()
        if let shown = reading?.single, shown.repo == repo, case .file(let path, _) = shown.kind {
            open(Subject(repo: repo, kind: .file(path, ref: ref)))
        }
    }

    // The remote default comes first because a local copy may lag behind.
    func base(for repo: Repository) -> String? {
        if let chosen = bases[repo] { return chosen }
        let names = Set((branches.cached(repo) ?? []).map(\.name))
        let common = ["origin/main", "origin/master", "origin/develop", "main", "master", "develop", "trunk"]
        return common.first(where: names.contains) ?? branches.cached(repo)?.first(where: \.current)?.name
            ?? names.first
    }

    func setBase(_ base: String, for repo: Repository) {
        bases[repo] = base
        load()
    }

    func go(_ place: Place) {
        closeDrawer()
        guard place != self.place else { return }
        self.place = place
        filter = ""
        load()
        restore()
    }

    func show(_ section: Section) {
        guard section != self.section else { return }
        self.section = section
        filter = ""
        load()
        restore()
    }

    func open(_ subject: Subject) {
        let row = subject.whole
        (selection, anchor) = (row, row)
        choose([row], lens: Lens(subject.scope))
    }

    func pick(_ subject: Subject, _ pick: Pick) {
        switch pick {
        case .one: open(subject)
        case .toggle: toggle(subject)
        case .extend: extend(to: subject)
        }
    }

    func toggle(_ subject: Subject) {
        var chosen = picks
        if let index = chosen.firstIndex(where: { $0.item == subject.item }) {
            guard chosen.count > 1 else { return }
            chosen.remove(at: index)
            if selection?.item == subject.item { selection = chosen.last }
        } else {
            chosen.append(subject.whole)
            selection = subject.whole
        }
        anchor = selection
        choose(ordered(chosen))
    }

    func extend(to subject: Subject) {
        let entries = entries
        guard let from = entries.firstIndex(where: { $0.item == (anchor ?? selection)?.item }),
            let to = entries.firstIndex(where: { $0.item == subject.item })
        else { return open(subject) }
        selection = entries[to]
        choose(ordered(Array(entries[min(from, to)...max(from, to)])))
    }

    func jump(to subject: Subject) { jump(to: [subject]) }

    // Goes to the list that shows the subjects, at the revision that holds them when one is given.
    func jump(to subjects: [Subject], at ref: String? = nil) {
        guard let first = subjects.first else { return }
        place = .project(first.repo)
        filter = ""
        if let ref { refs[first.repo] = ref }
        switch first.kind {
        case .pull:
            section = .pulls
            if !subjects.compactMap(\.pull).allSatisfy(pullState.contains) { pullState = .all }
        case .commit, .span: section = .commits
        case .branch: section = .branches
        case .worktree, .saved: section = .worktrees
        case .file(let path, let ref):
            section = .files
            // The tree and the branch picker follow the revision the file is read at, and the tree opens down to it.
            refs[first.repo] = ref
            expanded[first.repo, default: []].formUnion(Tree.folders(above: path))
        }
        // Reading ahead waits for the choice, so that it leaves out the row this list would open with otherwise.
        list()
        defer { warm() }
        guard subjects.count > 1 else { return open(first) }
        selection = subjects.last
        anchor = selection
        choose(subjects)
    }

    func move(_ direction: Int, extending: Bool = false) {
        let entries = entries
        guard !entries.isEmpty else { return }
        let index = entries.firstIndex { $0.item == selection?.item }
        guard let target = entries[safe: index.map { $0 + direction } ?? 0] else { return }
        if extending { extend(to: target) } else { open(target) }
    }

    func setLens(_ lens: Lens) {
        guard picks.count == 1, picks[0].pull != nil, lens != self.lens else { return }
        self.lens = lens
        mode = .changes
        read()
    }

    // Commits of the pull request being read, chosen like rows of a list.
    func pick(_ commit: Commit, _ pick: Pick) {
        guard picks.count == 1, let subject = picks.first, subject.pull != nil else { return }
        let history = history(of: subject) ?? []
        var chosen: [Commit] = if case .commits(let commits) = lens { commits } else { [] }
        switch pick {
        case .one: chosen = [commit]
        case .toggle:
            if let index = chosen.firstIndex(of: commit) { chosen.remove(at: index) } else { chosen.append(commit) }
        case .extend:
            guard let from = history.firstIndex(of: mark ?? chosen.last ?? commit),
                let to = history.firstIndex(of: commit)
            else { return }
            chosen = Array(history[min(from, to)...max(from, to)])
        }
        if pick != .extend { mark = commit }
        let ordered = history.filter(Set(chosen).contains)
        setLens(chosen.isEmpty ? .all : .commits(ordered.count == chosen.count ? ordered : chosen))
    }

    // Walks a pull request commit by commit. The pull request as a whole comes before its first commit.
    func stepCommit(_ direction: Int) {
        guard picks.count == 1, let subject = picks.first, let history = history(of: subject), !history.isEmpty
        else { return }
        guard case .commits(let chosen) = lens else {
            if direction > 0 { pick(history[0], .one) }
            return
        }
        guard let edge = direction > 0 ? chosen.last : chosen.first, let index = history.firstIndex(of: edge)
        else { return }
        if let target = history[safe: index + direction] {
            pick(target, .one)
        } else if direction < 0 {
            setLens(.all)
        }
    }

    // Every commit of the pull request, one after another.
    func walk() {
        guard picks.count == 1, let subject = picks.first, let history = history(of: subject), history.count > 1
        else { return }
        preferences.combines = false
        lens = .commits(history)
        mode = .changes
        read()
    }

    // Oldest first, the order a pull request is read in.
    func history(of subject: Subject) -> [Commit]? {
        guard let pr = subject.pull, trail.result?.key == Trail(repo: subject.repo, base: pr.base, head: pr.head)
        else { return nil }
        return trail.value.map { $0.reversed() }
    }

    var canArrange: Bool { bundle != nil }
    var canCombine: Bool { bundle.map { Self.run($0.commits, in: $0.history) != nil } ?? false }
    // Whether the chosen commits are read as one change right now, wherever the list has moved on to since.
    var isCombined: Bool { bundle != nil && reading?.isStack == false }

    func setCombined(_ isCombined: Bool) {
        guard isCombined != self.isCombined, !isCombined || canCombine else { return }
        preferences.combines = isCombined
        read()
    }

    // Neighbours in the history, oldest first. Only those can be read as one combined change.
    static func run(_ commits: [Commit], in history: [Commit]?) -> [Commit]? {
        let chosen = Set(commits.map(\.sha))
        guard let history, let start = history.firstIndex(where: { chosen.contains($0.sha) }) else { return nil }
        let span = history[start...].prefix(chosen.count)
        return span.count == chosen.count && span.allSatisfy { chosen.contains($0.sha) } ? Array(span) : nil
    }

    // Several commits chosen together, with the history that tells whether they are neighbours.
    private var bundle: (commits: [Commit], history: [Commit]?)? {
        guard let first = picks.first else { return nil }
        if picks.count == 1 {
            guard first.pull != nil, case .commits(let chosen) = lens, chosen.count > 1 else { return nil }
            return (chosen, history(of: first))
        }
        let chosen = picks.compactMap { pick in if case .commit(let commit) = pick.kind { commit } else { nil } }
        guard chosen.count == picks.count, picks.allSatisfy({ $0.repo == first.repo }) else { return nil }
        let key = commits.result?.key
        let isHistory = key?.repo == first.repo && key?.search.isEmpty == true
        return (chosen, isHistory ? commits.value.map { $0.reversed() } : nil)
    }

    private func compose() -> Reading? {
        guard let first = picks.first else { return nil }
        let pull = picks.count == 1 ? first.pull : nil
        if let bundle {
            if preferences.combines, let run = Self.run(bundle.commits, in: bundle.history) {
                return Reading([Subject(repo: first.repo, kind: pull.map { .pull($0, .span(run)) } ?? .span(run))])
            }
            return Reading(
                bundle.commits.map { commit in
                    Subject(repo: first.repo, kind: pull.map { .pull($0, .commit(commit)) } ?? .commit(commit))
                })
        }
        guard let pull else { return Reading(picks) }
        let scope: Subject.Scope =
            switch lens {
            case .all: .all
            case .since(let sha): .since(sha)
            case .commits(let chosen): chosen.first.map(Subject.Scope.commit) ?? .all
            }
        return Reading([Subject(repo: first.repo, kind: .pull(pull, scope))])
    }

    // The order of the list, except that commits are read oldest first.
    private func ordered(_ chosen: [Subject]) -> [Subject] {
        let places = Dictionary(entries.enumerated().map { ($1.item, $0) }, uniquingKeysWith: { first, _ in first })
        let listed = chosen.filter { places[$0.item] != nil }.sorted { places[$0.item] ?? 0 < places[$1.item] ?? 0 }
        let isHistory = chosen.allSatisfy { if case .commit = $0.kind { true } else { false } }
        return (isHistory ? listed.reversed() : listed) + chosen.filter { places[$0.item] == nil }
    }

    private func choose(_ chosen: [Subject], lens: Lens = .all) {
        if Reading(chosen).item != Reading(picks).item {
            mode = .changes
            endSearch()
        }
        picks = chosen
        self.lens = lens
        mark = nil
        read()
    }

    private func read() {
        if picks.count == 1, let subject = picks.first, let pr = subject.pull {
            trail.open(Trail(repo: subject.repo, base: pr.base, head: pr.head))
        }
        guard let reading = compose() else {
            reading = nil
            return reader.close()
        }
        remembered[memoryKey] = Memory(picks: picks, selection: selection, lens: lens)
        if reading != self.reading { self.reading = reading }
        reader.open(reading)
        if let pr = reading.pull { Task { await library.recall(pr) } }
        readAhead()
        awaitHistory()
    }

    // Commits chosen before their history arrived are read again once it tells whether they are neighbours.
    private func awaitHistory() {
        tasks["history"]?.cancel()
        guard preferences.combines, let bundle, bundle.history == nil else { return }
        tasks["history"] = Task {
            if picks.count == 1 { await trail.settle() } else { await commits.settle() }
            guard !Task.isCancelled, let fresh = compose(), fresh != reading else { return }
            read()
        }
    }

    // Pull requests may need the network, so they wait for a choice instead of opening the first row.
    func adoptFirst(_ entries: [Subject]) {
        guard picks.isEmpty, let first = entries.first, place != .inbox, section == .commits || section == .worktrees
        else { return }
        open(first)
    }

    func reconcile(_ entries: [Subject]) {
        // The inbox only restores open pulls. Also recover marks in cached and paged project lists.
        let pulls = entries.compactMap(\.pull)
        if !pulls.isEmpty {
            Task { [library] in
                for pr in pulls { await library.recall(pr) }
            }
        }
        let fresh = Dictionary(entries.map { ($0.item, $0) }, uniquingKeysWith: { first, _ in first })
        let current = picks.map { pick -> Subject in
            guard let new = fresh[pick.item] else { return pick }
            switch (pick.kind, new.kind) {
            case (.pull(let old, _), .pull(let pr, _)) where old.head != pr.head || old.base != pr.base: return new
            case (.worktree(let old, let base), .worktree(let tree, _)) where old != tree:
                return Subject(repo: pick.repo, kind: .worktree(tree, base: base))
            case (.branch, .branch): return new
            default: return pick
            }
        }
        guard current != picks else { return }
        picks = current
        selection = selection.flatMap { cursor in current.first { $0.item == cursor.item } } ?? selection
        if case .commits = lens { lens = .all }
        if case .since(let previous) = lens, let pr = current.first?.pull {
            let base = library.reviewHeads[pr.id] ?? previous
            lens = base == pr.head ? .all : .since(base)
        }
        read()
    }

    func toggleSidebar() {
        withAnimation(Motion.glide) {
            if !panes.list {
                // The lists come back with the sidebar and take room of their own. Where none is left beside them,
                // the sidebar comes as a drawer at once instead of waiting to be asked for again.
                let restored = Panes(sidebar: true, list: true, files: panes.files)
                let hasRoom = space?.room(for: restored).sidebar ?? room.sidebar
                panes = restored
                if !hasRoom { drawer = .sidebar }
            } else if room.sidebar {
                panes.sidebar.toggle()
            } else {
                drawer = drawer == .sidebar ? nil : .sidebar
            }
        }
    }

    // A lone file has no outline, so there is nothing to show or to hide.
    func toggleFiles() {
        guard hasFiles else { return }
        withAnimation(Motion.glide) {
            if room.files { panes.files.toggle() } else { drawer = drawer == .files ? nil : .files }
        }
    }

    func toggleFocus() {
        withAnimation(Motion.glide) { panes.list.toggle() }
        if !panes.list { focusCode() }
    }

    func closeDrawer() { if drawer != nil { withAnimation(Motion.glide) { drawer = nil } } }

    func isShowing(_ drawer: Drawer) -> Bool {
        if drawer == .files, !hasFiles { return false }
        if self.drawer == drawer { return true }
        return drawer == .sidebar ? panes.sidebar && panes.list && room.sidebar : panes.files && room.files
    }

    func show(block: String) {
        mode = .changes
        closeDrawer()
        canvas?.open(block: block)
    }

    func load() {
        list()
        warm()
    }

    private func list() {
        guard let repo else { return library.refreshIfNeeded() }
        switch section {
        case .pulls: pulls.open(PullKey(repo: repo, openOnly: pullState == .open))
        case .commits:
            commits.open(CommitKey(repo: repo, ref: ref(for: repo), search: filter))
            branches.open(repo)
        case .branches: branches.open(repo)
        case .worktrees:
            worktrees.open(repo)
            branches.open(repo)
        case .files:
            trees.open(TreeKey(repo: repo, ref: ref(for: repo)))
            branches.open(repo)
        }
    }

    // What a project shows first is read ahead, so a first visit is complete in its first frame: saved pull requests
    // for every project in the sidebar, and from local Git the other tabs of this project and the tab in view of the
    // other projects.
    func warm() {
        pulls.prime(near.map { PullKey(repo: $0, openOnly: pullState == .open) })
        let arrived: (Any) -> Void = { [weak self] _ in self?.foresee() }
        commits.prefetch(projects(.commits).map(log), atOnce: 3, then: arrived)
        branches.prefetch(projects(.commits, .branches, .worktrees, .files), atOnce: 3, then: arrived)
        worktrees.prefetch(projects(.worktrees), atOnce: 3, then: arrived)
        trees.prefetch((section == .files ? others : []).map { TreeKey(repo: $0, ref: ref(for: $0)) }, atOnce: 2)
        foresee()
    }

    private var near: [Repository] { Array(library.projects.prefix(24)) }
    private var others: [Repository] { near.filter { $0 != repo } }

    // The projects a tab is read ahead for: the one in view always, the others while that tab is in view.
    private func projects(_ sections: Section...) -> [Repository] {
        (repo.map { [$0] } ?? []) + (sections.contains(section) ? others : [])
    }

    private func log(of repo: Repository) -> CommitKey { CommitKey(repo: repo, ref: ref(for: repo), search: "") }

    // Once a list is known, what its first rows show is read ahead as well: the row it opens with, the changes in
    // its worktrees and the sizes of its branches.
    private func foresee() {
        for repo in projects(.worktrees) {
            if let trees = worktrees.cached(repo) { count(Array(trees.prefix(24)), in: repo, ahead: true) }
        }
        for repo in projects(.branches) {
            guard let local = branches.cached(repo)?.filter({ !$0.remote }) else { continue }
            library.footprint.weigh(Array(local.prefix(32)), in: repo)
        }
        readAhead()
    }

    // Read before they are asked for: the rows beside the one being read, then the rows that lists open with.
    private func readAhead() {
        let here = repo.map { [opening(of: $0, in: .commits), opening(of: $0, in: .worktrees)] } ?? []
        let openings = here + others.prefix(12).map { opening(of: $0, in: section) }
        reader.prefetch(beside + openings.compactMap { $0 }, atOnce: 3)
    }

    // The row a tab opens with on a first visit. A tab that was visited opens with what was chosen there.
    private func opening(of repo: Repository, in section: Section) -> Reading? {
        guard remembered[memoryKey(of: repo, section)] == nil else { return nil }
        let first: Subject.Kind? =
            switch section {
            case .commits: commits.cached(log(of: repo))?.first.map { .commit($0) }
            case .worktrees: worktrees.cached(repo)?.first.map { .worktree($0, base: nil) }
            case .pulls, .branches, .files: nil
            }
        return first.map { Reading([Subject(repo: repo, kind: $0)]) }
    }

    func refresh() {
        if place == .inbox { library.refresh() } else { load() }
        // What the inbox could not load shows in the sidebar wherever the reader is, so it is asked for again too.
        if place != .inbox, library.failure != nil { library.retry() }
        survey(force: true)
        book?.refresh()
        if reader.result?.failure != nil { reader.refresh() }
    }

    // Asks again for what a missing connection held back, unless it is being asked for already. While offline the
    // inbox is asked as well, so that there is always a request to tell when GitHub answers again.
    func recover() {
        func isOffline(_ failure: String?) -> Bool { failure.map { Trouble($0).isOffline } ?? false }
        if library.reach.isOffline || isOffline(library.failure) { library.retry() }
        if repo != nil, trouble?.isOffline == true, !isListing { load() }
        if isOffline(reader.result?.failure), !reader.isLoading { reader.refresh() }
        book?.recover()
    }

    func refreshIfNeeded() {
        library.refreshIfNeeded()
        if repo != nil { load() }
        book?.invalidate()
        recover()
    }

    func load(tree key: TreeKey) async -> Tree? {
        guard let paths = try? await library.backend.paths(key.repo, ref: key.ref) else { return nil }
        let tree = await Tree.read(paths)
        trees.update(tree, for: key)
        return tree
    }

    func loadMore() {
        let key = "more"
        guard tasks[key] == nil, let repo else { return }
        let backend = library.backend
        tasks[key] = Task {
            defer { tasks[key] = nil }
            switch section {
            case .commits:
                guard let current = commits.key, let shown = commits.value, shown.count % 100 == 0, !shown.isEmpty
                else { return }
                guard
                    let next = try? await backend.commits(
                        repo, ref: current.ref, skip: shown.count, limit: 100, search: current.search),
                    !next.isEmpty, commits.key == current
                else { return }
                commits.update(shown + next, for: current)
            case .pulls:
                guard let current = pulls.key, let shown = pulls.value, !hasMore.contains("\(current)") else { return }
                let page = shown.filter { !current.openOnly || $0.state == "OPEN" }.count / 50 + 1
                guard page > 1, let next = try? await backend.pulls(repo, page: page, openOnly: current.openOnly),
                    pulls.key == current
                else { return }
                library.offerForWarming(next, for: repo)
                if next.count < 50 { hasMore.insert("\(current)") }
                let known = Set(next.map(\.id))
                let merged = (shown.filter { !known.contains($0.id) } + next).sorted { $0.updated > $1.updated }
                if merged != shown { pulls.update(merged, for: current) }
            default: return
            }
        }
    }

    // Brings what the rows of the list in view say up to date. Folders are measured for this list only: a scan walks
    // every one of them.
    func survey(force: Bool = false) {
        guard let repo else { return }
        switch section {
        case .worktrees:
            guard worktrees.result?.key == repo, let trees = worktrees.value else { return }
            loadStats(for: trees)
            library.footprint.measure(trees, in: repo, force: force)
        case .branches:
            guard branches.result?.key == repo, let all = branches.value else { return }
            library.footprint.weigh(all, in: repo)
        case .pulls, .commits, .files: break
        }
    }

    // A folder dropped on the window becomes a project, or a place to look for projects.
    func add(_ url: URL) {
        Task {
            switch await library.add(url) {
            case .project(let repo): go(.project(repo))
            case .folder: showsProjects = true
            case .nothing: break
            }
        }
    }

    func loadStats(for trees: [Worktree]) {
        if let repo { count(trees, in: repo) }
    }

    // A project is counted ahead once. After that its counts follow the list in view.
    private func count(_ trees: [Worktree], in repo: Repository, ahead: Bool = false) {
        guard counted.insert(repo).inserted || !ahead else { return }
        let name = "stats \(repo.path)"
        tasks[name]?.cancel()
        tasks[name] = Task(priority: ahead ? .utility : nil) {
            // The counts land together, so the rows change once instead of one after another.
            let found = Gathered<Stats>()
            await trees.forEach(atOnce: ahead ? 2 : 4) { tree in
                guard let set = try? await self.library.backend.changes(repo, .workingTree(tree.path)),
                    !Task.isCancelled
                else { return }
                found.values[tree.path] = Stats(set.changes)
            }
            let fresh = worktreeStats.merging(found.values) { $1 }
            if !Task.isCancelled, fresh != worktreeStats { worktreeStats = fresh }
        }
    }

    private func searchCommits() {
        tasks["search"]?.cancel()
        tasks["search"] = Task {
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled { load() }
        }
    }

    private var memoryKey: String { repo.map { memoryKey(of: $0, section) } ?? "inbox" }

    private func memoryKey(of repo: Repository, _ section: Section) -> String { "\(repo.path)/\(section.rawValue)" }

    private func restore() {
        let memory = remembered[memoryKey]
        selection = memory?.selection
        anchor = selection
        choose(memory?.picks ?? [], lens: memory?.lens ?? .all)
    }

    // The neighbours most likely to be read next: the commits beside this one, or the rows beside this item.
    private var beside: [Reading] {
        guard picks.count == 1, let subject = picks.first else { return [] }
        var ahead: [Subject] = []
        if case .commits(let chosen) = lens {
            guard chosen.count == 1, let pr = subject.pull, let history = history(of: subject),
                let index = history.firstIndex(of: chosen[0])
            else { return [] }
            ahead = [index + 1, index - 1].compactMap { history[safe: $0] }.map {
                Subject(repo: subject.repo, kind: .pull(pr, .commit($0)))
            }
        } else if lens == .all {
            let entries = entries
            guard let index = entries.firstIndex(where: { $0.item == subject.item }) else { return [] }
            ahead = [index + 1, index - 1].compactMap { entries[safe: $0] }.filter(\.isImmutable)
        }
        return ahead.map { Reading([$0]) }
    }

    // The commit a review last reached, when the pull request has moved on since.
    var reviewBase: String? {
        guard let pr = reading?.pull else { return nil }
        // Keep the comparison under the reader's eyes until they leave it or a new revision arrives.
        if case .since(let base) = lens { return base }
        let talk = book?.reading.pull?.id == pr.id ? book?.speaker?.discussion : nil
        guard let sha = library.reviewHeads[pr.id] ?? talk?.lastReviewSHA, sha != pr.head else { return nil }
        return sha
    }

    var canMarkReviewed: Bool {
        guard let pr = reading?.pull else { return false }
        guard let book else { return true }
        return book.reading.pull?.id == pr.id && book.reading.pull?.head == pr.head
    }

    func markReviewed() {
        if canMarkReviewed, let pr = reading?.pull { library.mark(pr, as: .reviewed) }
    }

    // The page on GitHub for what is on screen: the chapter being read, or the pull request around it.
    var webURL: URL? {
        guard let reading else { return nil }
        if let book, book.reading == reading, book.isStack { return book.chapters[safe: book.chapter]?.subject.webURL }
        return reading.single?.webURL ?? reading.pull?.url
    }

    // A link in a document leads to the place it names: a file of the change, a file of the project, or the web.
    func follow(_ address: String, from block: Block) {
        if let url = URL(string: address), let scheme = url.scheme?.lowercased() {
            if ["http", "https", "mailto"].contains(scheme) { NSWorkspace.shared.open(url) }
            return
        }
        if address.hasPrefix("#") {
            canvas?.show(heading: String(address.dropFirst()), in: block)
            return
        }
        guard let page = book?.page(owning: block), let path = Writing.resolve(address, from: block.path) else {
            return
        }
        if let target = page.blocks.first(where: { $0.path == path }), target !== block {
            canvas?.open(block: target.id)
            return
        }
        if let tree = page.subject.checkout {
            return jump(to: Subject(repo: page.subject.repo, kind: .saved(path, in: tree)))
        }
        guard let ref = page.subject.revision else { return }
        jump(to: Subject(repo: page.subject.repo, kind: .file(path, ref: ref)))
    }

    // Opens a place whose lines are not part of what is read, in the version it was found in. The comparison names
    // both of them, wherever its branches point to by now. What is saved in a worktree has no revision to be read at.
    func open(_ place: SemanticLocation, from block: Block) {
        guard let page = book?.page(owning: block), let set = page.set else { return }
        let ref = place.side == .left ? set.base : set.head
        let kind: Subject.Kind
        if !ref.isEmpty {
            kind = .file(place.path, ref: ref)
        } else if place.side == .right, let tree = page.subject.checkout {
            kind = .saved(place.path, in: tree)
        } else {
            return
        }
        let subject = Subject(repo: page.subject.repo, kind: kind)
        jump(to: subject)
        // The file may be open already. Otherwise the place is gone to once it is.
        canvas?.expect(place, in: Block.name(of: place.path, in: subject.id))
    }

    func reveal(_ thread: ReviewThread) {
        mode = .changes
        canvas?.show(thread: thread)
    }

    func beginSearch() {
        mode = .changes
        isSearching = true
        searches += 1
    }

    func endSearch() {
        guard isSearching else { return }
        isSearching = false
        search = Search()
        canvas?.find("")
        focusCode()
    }

    private func focusCode() {
        if let canvas, readsCode { canvas.window?.makeFirstResponder(canvas) }
    }
}

extension Lens {
    init(_ scope: Subject.Scope?) {
        self =
            switch scope {
            case .all, nil: .all
            case .since(let sha): .since(sha)
            case .commit(let commit): .commits([commit])
            case .span(let commits): .commits(commits)
            }
    }
}
