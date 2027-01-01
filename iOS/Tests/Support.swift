import Foundation
import Testing

@testable import PocketCore

let repo = Project("sample/project")!
let secondRepo = Project("sample/other")!

func example(
    _ number: Int, in project: Project = repo, rev: String = "a", state: PullState = .open, author: String = "dev",
    updated: TimeInterval = 1_000_000, comments: Int? = nil, avatar: URL? = nil
) -> Pull {
    Pull(
        id: PullID(project: project, number: number), title: "Change \(number)", body: "", author: author,
        avatar: avatar, state: state, updated: Date(timeIntervalSince1970: updated), base: "base", head: rev,
        baseBranch: "main", headBranch: "change", additions: 1, deletions: 0, fileCount: 1, commentCount: comments)
}

func note(_ id: String, _ body: String = "Line one", date: Date = .distantPast, author: String = "dev")
    -> ReviewComment
{
    ReviewComment(
        id: id, author: author, avatar: nil, date: date, body: body, path: "App.swift", line: 1, startLine: nil,
        isLeft: false, replyTo: nil, outdated: false, url: nil)
}

actor LocalService: Service {
    var revision = "a"
    var updated: TimeInterval = 1_000_000
    var requests = 0
    var commentRequests = 0
    var fileRequests = 0
    var blobRequests = 0
    // For the pull request, its files and its comments.
    var asked: [Int] { [requests, fileRequests, commentRequests] }
    var listRequests: [String] = []
    var inboxRequests: [[Project]] = []
    var fail = false
    var rejects = false
    var drift = false
    var fileDelay = Duration.zero
    var commentDelay = Duration.zero
    var headway: Headway? = Headway()
    var notes = [note("c")]
    var feed = Feed(requested: [], authored: [], projects: [], closedAuthored: [], closedProjects: [])
    var searches: [String] = []
    var name = "reader"
    var avatar: URL?

    // What is held arrives when it is let go. A time would be too short or too long on a busy Mac.
    enum Part { case pull, comments }
    private var held: Set<Part> = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func hold(_ part: Part) { held.insert(part) }
    func letGo() {
        held = []
        for answer in waiting { answer.resume() }
        waiting = []
    }
    private func pass(_ part: Part) async {
        if held.contains(part) { await withCheckedContinuation { waiting.append($0) } }
    }

    func configure(_ rev: String = "a", fail: Bool = false, drift: Bool = false) {
        revision = rev
        self.fail = fail
        self.drift = drift
    }
    func delay(files: Duration, comments: Duration) { (fileDelay, commentDelay) = (files, comments) }
    func answer(_ headway: Headway?) { self.headway = headway }
    func write(_ notes: [ReviewComment], updated: TimeInterval) { (self.notes, self.updated) = (notes, updated) }
    func answer(_ feed: Feed) { self.feed = feed }
    func reject(_ rejects: Bool = true) { self.rejects = rejects }
    func rename(_ name: String) { self.name = name }
    func picture(_ avatar: URL?) { self.avatar = avatar }

    private func check() throws {
        if fail { throw ReaderError.offline }
        if rejects { throw ReaderError.rejected }
    }

    func viewer() async throws -> String {
        try check()
        return name
    }
    func profile() async throws -> Profile { Profile(login: try await viewer(), avatar: avatar) }
    func pulls(matching text: String, only project: Project) async throws -> [Pull] {
        searches.append("\(project.slug): \(text)")
        try check()
        return [example(150, in: project)]
    }
    func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed {
        inboxRequests.append(projects)
        try check()
        var feed = feed
        feed.fetched = Date()
        return feed
    }
    func repositories(matching text: String) async throws -> [Repository] {
        searches.append(text)
        try check()
        return [Repository(project: Project("found/\(text.replacing("/", with: "-"))")!)]
    }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] {
        listRequests.append(project.id)
        try check()
        return [
            example(1, in: project, rev: revision), example(2, in: project, rev: revision, state: .merged),
        ]
    }
    func pull(_ id: PullID) async throws -> Pull {
        requests += 1
        try check()
        let old = example(id.number, in: id.project, rev: revision, updated: updated)
        if id.number == 1, held.contains(.pull) {
            // Nobody may be waiting for it any more.
            await pass(.pull)
        } else {
            try await Task.sleep(for: .milliseconds(10))
        }
        return old
    }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> {
        fileRequests += 1
        try check()
        try await Task.sleep(for: fileDelay)
        if drift { revision += "x" }
        let sha = revision
        return Batch(
            items: [
                ChangedFile(
                    path: "App.swift", previousPath: nil, sha: sha, status: .modified, additions: 1,
                    deletions: 0, patch: "@@ -0,0 +1 @@\n+let id = \(id.number)")
            ], warnings: [], head: sha)
    }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> {
        commentRequests += 1
        try await Task.sleep(for: commentDelay)
        let head = revision
        await pass(.comments)
        return Batch(items: notes, warnings: [], head: head)
    }
    func headway(_ id: PullID) async throws -> Headway {
        guard let headway else { throw ReaderError.message("Later") }
        return headway
    }
    func blob(_ project: Project, sha: String) async throws -> Data {
        blobRequests += 1
        try check()
        return Data("alpha\r\nbeta\r\n".utf8)
    }
}

// Tells about a pull request what each part of GitHub does. The lists of an account count everything that was said. A
// plain list leaves out the numbers, a single request only what was said, and the search of a guest the branches as well.
// None of its answers names the commit it was read at.
actor Forge: Service {
    private let isGuest: Bool
    private var pulls: [Pull] = []
    private var notes: [PullID: [ReviewComment]] = [:]
    private var requested: Set<PullID> = []
    private var isOffline = false
    // The lists of an account answer like those for anybody, as they do when GitHub is slow.
    private var isPlain = false

    init(isGuest: Bool = false) { self.isGuest = isGuest }

    func put(_ pull: Pull, _ notes: [ReviewComment] = [], isRequested: Bool = false) {
        var pull = pull
        pull.commentCount = notes.total
        pulls.removeAll { $0.id == pull.id }
        pulls.insert(pull, at: 0)
        self.notes[pull.id] = notes
        if isRequested { requested.insert(pull.id) }
    }
    func disconnect(_ isOffline: Bool = true) { self.isOffline = isOffline }
    func simplify() { isPlain = true }

    private func check() throws { if isOffline { throw ReaderError.offline } }

    private func found(_ pull: Pull) -> Pull {
        guard isGuest else { return pull }
        return Pull(
            id: pull.id, title: pull.title, body: pull.body, author: pull.author, avatar: nil, state: pull.state,
            updated: pull.updated, base: "", head: "", baseBranch: "", headBranch: "", additions: nil,
            deletions: nil, fileCount: nil, commentCount: nil)
    }

    private func listed(_ pull: Pull) -> Pull {
        guard isGuest || isPlain else { return pull }
        var pull = pull
        (pull.additions, pull.deletions, pull.fileCount, pull.commentCount) = (nil, nil, nil, nil)
        return pull
    }

    func viewer() async throws -> String {
        try check()
        return "reader"
    }
    func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed {
        try check()
        let open = pulls.filter { PullFilter.open.includes($0.state) }
        let closed = pulls.filter { !PullFilter.open.includes($0.state) }
        func own(_ pulls: [Pull]) -> [Pull] { isGuest ? [] : pulls.filter { $0.author == "reader" } }
        func followed(_ pulls: [Pull]) -> [Pull] { pulls.filter { projects.contains($0.id.project) }.map(found) }
        return Feed(
            requested: isGuest ? [] : open.filter { requested.contains($0.id) }, authored: own(open),
            projects: followed(open), closedAuthored: own(closed), closedProjects: followed(closed))
    }
    func pulls(matching text: String, in projects: [Project]) async throws -> [Pull] {
        try check()
        return pulls.filter { $0.matches(text) }.map(found)
    }
    func pulls(matching text: String, only project: Project) async throws -> [Pull] {
        try check()
        return pulls.filter { $0.matches(text) && $0.id.project == project }.map(found)
    }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] {
        try check()
        return pulls.filter { $0.id.project == project }.map(listed)
    }
    func pull(_ id: PullID) async throws -> Pull {
        try check()
        guard var pull = pulls.first(where: { $0.id == id }) else { throw ReaderError.message("Not found") }
        pull.commentCount = nil
        return pull
    }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> {
        try check()
        let file = ChangedFile(
            path: "App.swift", previousPath: nil, sha: "a", status: .modified, additions: 1, deletions: 0,
            patch: "@@ -0,0 +1 @@\n+let id = \(id.number)")
        return Batch(items: [file], warnings: [])
    }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> {
        try check()
        return Batch(items: notes[id] ?? [], warnings: [])
    }
    func blob(_ project: Project, sha: String) async throws -> Data { Data() }
}

// Holds every answer back until it is let go, so a test decides what happens in between.
actor HeldService: Service {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    var count: Int { waiting.count }
    private var failure: ReaderError?

    private func hold() async throws {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        if let failure { throw failure }
    }
    func release(_ failure: ReaderError? = nil) {
        self.failure = failure
        isOpen = true
        for item in waiting { item.resume() }
        waiting = []
    }

    func viewer() async throws -> String { "reader" }
    func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed {
        try await hold()
        return Feed(requested: [example(21)], authored: [])
    }
    func repositories(page: Int) async throws -> Page<Repository> {
        try await hold()
        return Page(items: [Repository(project: repo, isPrivate: true)])
    }
    func repositories(matching text: String) async throws -> [Repository] {
        try await hold()
        return [Repository(project: repo, isPrivate: true)]
    }
    func pulls(matching text: String, in projects: [Project]) async throws -> [Pull] {
        try await hold()
        return [example(22)]
    }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] {
        try await hold()
        return [example(23, in: project)]
    }
    func pull(_ id: PullID) async throws -> Pull {
        try await hold()
        return example(id.number, in: id.project)
    }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> {
        try await hold()
        return Batch(items: [], warnings: [])
    }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> {
        try await hold()
        return Batch(items: [], warnings: [])
    }
    func blob(_ project: Project, sha: String) async throws -> Data {
        try await hold()
        return Data("private".utf8)
    }
}

// A project of three pull requests to a page, the last one that changed first.
actor PagedService: Service {
    private var updates = Dictionary(uniqueKeysWithValues: (1...9).map { ($0, TimeInterval($0)) })

    func update(_ number: Int) { updates[number] = (updates.values.max() ?? 0) + 1 }

    func viewer() async throws -> String { "reader" }
    func pulls(_ project: Project, _ filter: PullFilter, after cursor: String?) async throws -> Page<Pull> {
        let limit = cursor.flatMap(Double.init) ?? .infinity
        let rest = updates.filter { $0.value < limit }.sorted { $0.value > $1.value }
        let page = rest.prefix(3)
        return Page(
            items: page.map { example($0.key, in: project, updated: $0.value) },
            next: rest.count > 3 ? page.last.map { String($0.value) } : nil)
    }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] { [] }
    func pull(_ id: PullID) async throws -> Pull { throw ReaderError.offline }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> { throw ReaderError.offline }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> { throw ReaderError.offline }
    func blob(_ project: Project, sha: String) async throws -> Data { throw ReaderError.offline }
}

final class MemoryKeyring: Keyring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    private var isLocked = false

    init(_ value: String? = nil) { self.value = value }

    func read() throws -> String? {
        try lock.withLock {
            if isLocked { throw ReaderError.message("Locked") }
            return value
        }
    }
    func write(_ value: String?) throws {
        try lock.withLock {
            if isLocked { throw ReaderError.message("Locked") }
            self.value = value
        }
    }
    func setLocked(_ isLocked: Bool) { lock.withLock { self.isLocked = isLocked } }
}

// It goes on as soon as it can, so only what never happens takes all of the time.
let patience = Duration.seconds(30)

@MainActor func until(_ predicate: () -> Bool) async throws {
    let limit = ContinuousClock.now + patience
    while !predicate() && .now < limit { try await Task.sleep(for: .milliseconds(5)) }
    try #require(predicate())
}

// A phone with its disk and settings. A store made again on it is the app launched again.
@MainActor final class Phone {
    let api = LocalService()
    let keyring: MemoryKeyring
    let defaults: UserDefaults
    let root: URL
    private let id = UUID().uuidString

    init(_ login: String? = nil) {
        keyring = MemoryKeyring(login)
        defaults = UserDefaults(suiteName: id)!
        root = FileManager.default.temporaryDirectory.appending(path: id)
    }

    func launch(_ service: (any Service)? = nil) -> Pocket {
        launch { [api] _ in service ?? api }
    }

    func launch(_ connect: @escaping @Sendable (Login?) -> any Service) -> Pocket {
        launch(app: nil) { login, _ in connect(login) }
    }

    // Built with an app, which GitHub can't be reached for unless there is something to answer for it.
    func launch(
        app: Registration?,
        flow: @escaping @Sendable (Registration) -> DeviceFlow = { app in
            DeviceFlow(client: app.client) { _, _ in throw ReaderError.offline }
        },
        _ connect: @escaping @Sendable (Login?, GitHub.Renewal?) -> any Service
    ) -> Pocket {
        let pocket = Pocket(
            keyring: keyring, disk: DiskStore(root: root), defaults: defaults, watchesNetwork: false, app: app,
            flow: flow, connect: connect)
        pocket.start()
        return pocket
    }

    func settings(of scope: String) -> [String] {
        defaults.dictionaryRepresentation().keys.filter { $0.hasSuffix(".\(scope)") }.sorted()
    }

    func erase() {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: id)
    }
}

@MainActor func exercise(_ login: String? = nil, _ run: (Phone) async throws -> Void) async throws {
    let phone = Phone(login)
    defer { phone.erase() }
    try await run(phone)
}

extension ReviewModel {
    func settle() async throws {
        start()
        try await until { !isLoading }
    }
}

extension ProjectModel {
    // As when both parts of it are in sight.
    func refreshAll() async {
        start(.past)
        await refresh()
    }
}
