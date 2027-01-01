import BetterGitCore
import Foundation
import Observation

@MainActor @Observable
final class Library {
    struct Candidate: Identifiable, Hashable, Sendable {
        let repo: Repository
        let folder: String
        let active: Date?
        var id: String { repo.path }
    }

    enum Addition: Equatable {
        case project(Repository)
        case folder(String)
        case nothing
    }

    // How a project is shown. Nothing set means its folder name and the logo found in the repository.
    struct Look: Codable, Equatable {
        enum Mark: String, Codable { case found, image, letters }
        var name: String?
        var mark = Mark.found
        var image: Data?
    }

    struct Logo: Codable, Equatable {
        let data: Data
        let path: String
    }

    let backend: any Backend
    let footprint: Footprint
    let viewed: Viewed
    let remarks: Remarks
    let faces: Faces
    let insights: Insights
    let reach: Reach
    private let warmSource: AutoWarm.Source?
    private let warmFile: URL?
    private var warmConfig = WarmConfiguration()
    private var warmError: String?
    private var pausedUntilSaved = Set<String>()
    @ObservationIgnored private var warmWatcher: Watcher?
    private var warming = [String: AutoWarm]()
    @ObservationIgnored private var warmLanguage: InsightLanguage
    private(set) var repositories: [Repository]
    private(set) var visitors: [Repository] = []
    private(set) var folders: [String]
    private(set) var candidates: [Candidate] = []
    private(set) var isSetUp: Bool
    private(set) var inbox: [Subject] = []
    private(set) var reviewHeads: [String: String] = [:]
    @ObservationIgnored private var missingReviewHeads: Set<String> = []
    private(set) var isDiscovering = false
    private(set) var isRefreshing = false
    private(set) var failure: String?
    private(set) var muted: Set<String> { didSet { store.set(Array(muted), forKey: "muted") } }
    private(set) var looks: [String: Look] { didSet { store.set(try? JSONEncoder().encode(looks), forKey: "looks") } }
    // Kept between launches, so the sidebar opens with its logos.
    private(set) var logos: [String: Logo] { didSet { store.set(try? JSONEncoder().encode(logos), forKey: "logos") } }

    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private var pulls: [String: [PullRequest]] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var refreshed = Date.distantPast
    @ObservationIgnored private var problem: String?
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var scans = 0

    init(
        backend: any Backend, store: UserDefaults = .standard, folders: [String]? = nil,
        autoWarm: AutoWarm.Source? = nil, warmFile: URL? = nil
    ) {
        let reach = Reach()
        self.reach = reach
        self.backend = Tracked(base: backend, reach: reach)
        self.store = store
        footprint = Footprint(backend: backend, store: store)
        viewed = Viewed(store: store)
        remarks = Remarks(store: store)
        faces = Faces(backend: backend)
        let insights = Insights(backend: backend)
        insights.configure(.saved(in: store))
        self.insights = insights
        warmSource = autoWarm
        self.warmFile = warmFile
        warmLanguage = store.string(forKey: "language").flatMap(InsightLanguage.init) ?? .simplifiedChinese
        muted = Set(store.stringArray(forKey: "muted") ?? [])
        looks = store.data(forKey: "looks").flatMap { try? JSONDecoder().decode([String: Look].self, from: $0) } ?? [:]
        logos = store.data(forKey: "logos").flatMap { try? JSONDecoder().decode([String: Logo].self, from: $0) } ?? [:]
        let chosen = store.data(forKey: "projects").flatMap { try? JSONDecoder().decode([Repository].self, from: $0) }
        repositories = chosen ?? []
        isSetUp = chosen != nil
        self.folders = store.stringArray(forKey: "folders") ?? folders ?? Self.usualFolders
        reloadWarmConfiguration()
    }

    var projects: [Repository] { repositories + visitors }
    var isEmpty: Bool { repositories.isEmpty && visitors.isEmpty }

    func start() async {
        guard !isStarted else { return }
        isStarted = true
        if let warmFile {
            warmWatcher = Watcher(warmFile.deletingLastPathComponent().path) { [weak self] in
                self?.reloadWarmConfiguration()
            }
            reloadWarmConfiguration()
        }
        syncAutoWarm()
        await loadSavedPulls()
        refresh()
        await discover()
    }

    func refresh() {
        ask()
        faces.retry()
        search?.cancel()
        search = Task { await findLogos() }
    }

    // Asks GitHub once more for the pull requests alone, unless it is being asked already.
    func retry() {
        faces.retry()
        if isStarted, !isRefreshing { ask() }
    }

    private func ask() {
        task?.cancel()
        isRefreshing = true
        refreshed = .now
        problem = nil
        task = Task {
            await hosts.forEach(atOnce: 3) { await self.update($0) }
            guard !Task.isCancelled else { return }
            if failure != problem { failure = problem }
            isRefreshing = false
        }
    }

    private func update(_ repo: Repository) async {
        do {
            let items = try await backend.pulls(repo, page: 1, openOnly: true)
            guard !Task.isCancelled else { return }
            offerForWarming(items, for: repo)
            await receive(items, for: repo)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), problem == nil else { return }
            problem = error.localizedDescription
        }
    }

    var warmLookbackDays: Int { warmConfig.lookbackDays }

    func canAutoWarm(_ repo: Repository) -> Bool {
        repo.slug != nil && repositories.contains(repo)
    }

    func isAutoWarming(_ repo: Repository) -> Bool {
        guard let slug = repo.slug, canAutoWarm(repo) else { return false }
        return warmConfig.projects.contains(slug.lowercased())
    }

    func reloadWarmConfiguration() {
        guard let warmFile else { return }
        do {
            var latest = try WarmConfiguration.read(warmFile)
            // A failed opt-out must not silently resume billing on the next foreground refresh.
            if !pausedUntilSaved.isEmpty {
                latest.projects.removeAll { pausedUntilSaved.contains($0) }
            }
            warmError = nil
            guard latest != warmConfig else { return }
            warmConfig = latest
        } catch {
            warmConfig = WarmConfiguration()
            warmError = "Automatic guides paused. Check \(warmFile.lastPathComponent)."
        }
        syncAutoWarm()
    }

    func setAutoWarm(_ enabled: Bool, for repo: Repository) {
        guard let slug = repo.slug?.lowercased(), canAutoWarm(repo) else { return }
        reloadWarmConfiguration()
        if warmError != nil {
            if !enabled { pausedUntilSaved.insert(slug) }
            return
        }
        guard enabled != isAutoWarming(repo) else { return }
        var next = warmConfig
        if enabled {
            next.projects.append(slug)
            next.projects.sort()
        } else {
            next.projects.removeAll { $0 == slug }
        }
        if let warmFile {
            do {
                try next.save(to: warmFile)
                pausedUntilSaved.removeAll()
            } catch {
                if enabled {
                    warmError = "Could not save \(warmFile.lastPathComponent)."
                    return
                }
                pausedUntilSaved.insert(slug)
            }
        }
        warmConfig = next
        syncAutoWarm()
    }

    func autoWarmStatus(_ repo: Repository) -> String {
        if let warmError { return warmError }
        guard let slug = repo.slug?.lowercased() else { return "Off" }
        if pausedUntilSaved.contains(slug) { return "Off for this session. Could not save the change." }
        guard isAutoWarming(repo) else { return "Off" }
        return warming[slug]?.status ?? "Waiting for updates"
    }

    func warmLanguageChanged(_ language: InsightLanguage) {
        guard warmLanguage != language else { return }
        insights.stopOtherLanguages(keeping: language)
        warmLanguage = language
        syncAutoWarm()
    }

    func stopAutoWarm() {
        warmWatcher = nil
        for worker in warming.values { worker.stop() }
        warming.removeAll()
    }

    private func syncAutoWarm() {
        guard isStarted, let warmSource else { return }
        var active = Set<String>()
        for candidate in repositories {
            guard let slug = candidate.slug?.lowercased(), warmConfig.projects.contains(slug),
                active.insert(slug).inserted
            else { continue }
            let worker: AutoWarm
            if let current = warming[slug] {
                worker = current
            } else {
                worker = AutoWarm(source: warmSource, backend: backend, insights: insights) { [weak self] in
                    guard let self else { return [] }
                    self.reloadWarmConfiguration()
                    return self.repositories.filter { $0.slug?.lowercased() == slug }
                }
                warming[slug] = worker
            }
            // Reordering two clones must not cancel the active request or replay the whole queue.
            let project = worker.project.flatMap { repositories.contains($0) ? $0 : nil } ?? candidate
            worker.update(project, language: warmLanguage, config: warmConfig) { [weak self] in
                guard let self, !self.isRefreshing, self.isAutoWarming(project) else { return }
                await self.update(project)
            }
        }
        for slug in warming.keys where !active.contains(slug) {
            warming.removeValue(forKey: slug)?.stop()
        }
    }

    func offerForWarming(_ items: [PullRequest], for repo: Repository) {
        guard let slug = repo.slug else { return }
        warming[slug.lowercased()]?.offer(items, for: repo)
    }

    func refreshIfNeeded() {
        guard isStarted else { return }
        reloadWarmConfiguration()
        if Date.now.timeIntervalSince(refreshed) > 120, !isRefreshing { refresh() }
    }

    func receive(_ items: [PullRequest], for repo: Repository) async {
        guard let slug = repo.slug else { return }
        for pr in items { await recall(pr) }
        pulls[slug] = items.filter { $0.state == "OPEN" }
        arrange()
    }

    // Finds what could be read. Nothing is shown until it is chosen.
    func discover() async {
        scans += 1
        let scan = scans
        isDiscovering = true
        defer { if scan == scans { isDiscovering = false } }
        var found: [(repo: Repository, folder: String)] = []
        var seen: Set<String> = []
        for folder in folders {
            for repo in await backend.discover(in: URL(fileURLWithPath: folder, isDirectory: true))
            where seen.insert(repo.path).inserted {
                found.append((repo, folder))
            }
        }
        for repo in repositories where seen.insert(repo.path).inserted { found.append((repo, "")) }
        let dates = await Self.activity(found.map(\.repo.path))
        guard scan == scans else { return }
        candidates = found.map { Candidate(repo: $0.repo, folder: $0.folder, active: dates[$0.repo.path]) }
        let fresh = Dictionary(found.map { ($0.repo.path, $0.repo) }, uniquingKeysWith: { first, _ in first })
        let current = repositories.map { fresh[$0.path] ?? $0 }
        if current != repositories {
            save(current)
            arrange()
        }
    }

    // Projects already listed stay where the reader put them. New ones follow by name.
    func choose(_ chosen: [Repository]) {
        let wanted = Dictionary(chosen.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = repositories.compactMap { wanted[$0.path] }
        let listed = Set(kept.map(\.path))
        let added = wanted.values.filter { !listed.contains($0.path) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        settle(kept + added)
    }

    func keep(_ repo: Repository) {
        let isListed = repositories.contains { $0.path == repo.path }
        settle(isListed ? repositories.map { $0.path == repo.path ? repo : $0 } : repositories + [repo])
    }

    func remove(_ repo: Repository) {
        visitors.removeAll { $0.path == repo.path }
        if repositories.contains(where: { $0.path == repo.path }) {
            settle(repositories.filter { $0.path != repo.path })
        }
    }

    // Puts a project in front of another one, or at the end.
    func move(_ repo: Repository, before other: Repository?) {
        guard repo.path != other?.path, let moved = repositories.first(where: { $0.path == repo.path }) else { return }
        var order = repositories.filter { $0.path != repo.path }
        order.insert(moved, at: other.flatMap { target in order.firstIndex { $0.path == target.path } } ?? order.count)
        guard order != repositories else { return }
        save(order)
        arrange()
    }

    // Opened for now. The chosen projects stay as they are.
    func visit(_ repo: Repository) {
        guard !projects.contains(where: { $0.path == repo.path }) else { return }
        visitors.append(repo)
        guard isStarted else { return }
        search?.cancel()
        search = Task { await findLogos() }
    }

    func isVisiting(_ repo: Repository) -> Bool { visitors.contains { $0.path == repo.path } }

    func look(of repo: Repository) -> Look { looks[repo.path] ?? Look() }
    func title(of repo: Repository) -> String { looks[repo.path]?.name ?? repo.name }
    // Where the logo was found, from the root of the project when it lies inside.
    func logoPath(of repo: Repository) -> String? {
        guard let path = logos[repo.path]?.path else { return nil }
        return path.hasPrefix(repo.path + "/")
            ? String(path.dropFirst(repo.path.count + 1)) : (path as NSString).abbreviatingWithTildeInPath
    }

    // The picture that stands for a project. Without one, its letters do.
    func logo(of repo: Repository) -> Data? {
        let look = look(of: repo)
        switch look.mark {
        case .found: return logos[repo.path]?.data
        case .image: return look.image
        case .letters: return nil
        }
    }

    func rename(_ repo: Repository, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        change(repo) { $0.name = name.isEmpty || name == repo.name ? nil : name }
    }

    func setImage(_ url: URL, for repo: Repository) async throws {
        let data = try await backend.image(at: url)
        change(repo) { look in (look.image, look.mark) = (data, .image) }
    }

    func setMark(_ mark: Look.Mark, for repo: Repository) {
        change(repo) { look in
            guard mark != .image || look.image != nil else { return }
            look.mark = mark
            if mark != .image { look.image = nil }
        }
    }

    private func change(_ repo: Repository, _ edit: (inout Look) -> Void) {
        var look = look(of: repo)
        edit(&look)
        let fresh = look == Look() ? nil : look
        if fresh != looks[repo.path] { looks[repo.path] = fresh }
    }

    // The logos land together, so the sidebar changes once.
    func findLogos() async {
        let found = Gathered<Logo>()
        await projects.forEach(atOnce: 3) { repo in
            guard let logo = await self.backend.logo(in: repo) else { return }
            found.values[repo.path] = Logo(data: logo.data, path: logo.path)
        }
        if !Task.isCancelled, found.values != logos { logos = found.values }
    }

    static func letters(of name: String) -> String {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        return String(words.count > 1 ? words.prefix(2).compactMap(\.first) : Array(name.prefix(1))).uppercased()
    }

    func add(_ url: URL) async -> Addition {
        do {
            let repo = try await backend.add(url)
            keep(repo)
            failure = nil
            await discover()
            return .project(repo)
        } catch {
            let folder = url.resolvingSymlinksInPath().path
            guard !(await backend.discover(in: url)).isEmpty else {
                failure = error.localizedDescription
                return .nothing
            }
            await addFolder(folder)
            return .folder(folder)
        }
    }

    func addFolder(_ path: String) async {
        if !folders.contains(path) {
            folders.append(path)
            store.set(folders, forKey: "folders")
        }
        await discover()
    }

    func removeFolder(_ path: String) async {
        folders.removeAll { $0 == path }
        store.set(folders, forKey: "folders")
        await discover()
    }

    func isMuted(_ repo: Repository) -> Bool { muted.contains(repo.slug ?? repo.path) }

    func toggleMuted(_ repo: Repository) {
        muted.formSymmetricDifference([repo.slug ?? repo.path])
        arrange()
    }

    var sources: [Repository] { hosts.filter { openCount($0) > 0 } }

    func openCount(_ repo: Repository) -> Int { repo.slug.flatMap { pulls[$0]?.count } ?? 0 }

    // Whether it is settled which pull requests a project has: none without GitHub, otherwise once GitHub answered
    // or saved ones were found.
    func knowsPulls(of repo: Repository) -> Bool { repo.slug.map { pulls[$0] != nil } ?? true }

    func isReviewed(_ pr: PullRequest) -> Bool { remarks[pr] == .reviewed }

    func mark(_ pr: PullRequest, as remark: Remark) {
        remarks.set(remark, on: pr)
        guard remark == .reviewed, reviewHeads[pr.id] != pr.head else { return }
        reviewHeads[pr.id] = pr.head
        Task { await backend.markReviewed(pr) }
    }

    func recall(_ pr: PullRequest) async {
        guard reviewHeads[pr.id] == nil, !missingReviewHeads.contains(pr.id) else { return }
        guard let sha = await backend.reviewedSHA(pr) else {
            if !Task.isCancelled { missingReviewHeads.insert(pr.id) }
            return
        }
        guard reviewHeads[pr.id] == nil else { return }
        reviewHeads[pr.id] = sha
        if sha == pr.head { remarks.restoreReview(on: pr) }
    }

    // Clones of the same GitHub project share one set of pull requests.
    private var hosts: [Repository] {
        var seen: Set<String> = []
        return repositories.filter { repo in repo.slug.map { seen.insert($0).inserted } ?? false }
    }

    private func settle(_ chosen: [Repository]) {
        save(chosen)
        visitors.removeAll { repo in repositories.contains { $0.path == repo.path } }
        arrange()
        guard isStarted else { return }
        Task {
            await loadSavedPulls()
            refresh()
        }
    }

    private func save(_ chosen: [Repository]) {
        if chosen != repositories {
            repositories = chosen
            syncAutoWarm()
        }
        isSetUp = true
        store.set(try? JSONEncoder().encode(chosen), forKey: "projects")
    }

    private func loadSavedPulls() async {
        for repo in hosts {
            guard let slug = repo.slug, pulls[slug] == nil else { continue }
            let saved = await backend.cachedPulls(repo).filter { $0.state == "OPEN" }
            guard !saved.isEmpty else { continue }
            for pr in saved { await recall(pr) }
            pulls[slug] = saved
        }
        arrange()
    }

    private func arrange() {
        let fresh = hosts.filter { !isMuted($0) }.flatMap { repo in
            (repo.slug.flatMap { pulls[$0] } ?? []).map { (repo, $0) }
        }
        .sorted { $0.1.updated > $1.1.updated }
        .map { Subject(repo: $0, kind: .pull($1, .all)) }
        if fresh != inbox { inbox = fresh }
    }

    private static var usualFolders: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["projects", "Projects", "Developer", "code", "Code", "src", "work", "repos", "dev", "git", "GitHub"]
            .map { home.appendingPathComponent($0).path }
            .filter { path in
                var isFolder: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
            }
            .reduce(into: [String]()) { result, path in
                let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                if !result.contains(where: { $0.caseInsensitiveCompare(real) == .orderedSame }) { result.append(real) }
            }
    }

    // The reference log moves with every commit, checkout and pull.
    @concurrent private static func activity(_ paths: [String]) async -> [String: Date] {
        var result: [String: Date] = [:]
        for path in paths {
            let git = URL(fileURLWithPath: path).appendingPathComponent(".git")
            for name in ["logs/HEAD", "HEAD"] {
                let file = git.appendingPathComponent(name)
                if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    result[path] = date
                    break
                }
            }
        }
        return result
    }
}
