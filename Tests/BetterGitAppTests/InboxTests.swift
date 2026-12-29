import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private actor InboxSource: Backend {
    private(set) var received = Set<String>()
    static let projects = (1...12).map { Repository(path: "/fixture/\($0)", slug: "test/project-\($0)") }
    func discover(in folder: URL) async -> [Repository] { Self.projects }
    func pulls(_ repo: Repository, page: Int, openOnly: Bool) async throws -> [PullRequest] {
        try await Task.sleep(for: .milliseconds(55))
        received.insert(repo.path)
        return []
    }
    func cachedPulls(_ repo: Repository) async -> [PullRequest] { [] }
    func cachedDiscussion(_ pr: PullRequest) async -> Discussion? { nil }
    func reviewedSHA(_ pr: PullRequest) async -> String? { nil }
    func markReviewed(_ pr: PullRequest) async {}
    func add(_ url: URL) async throws -> Repository { throw CancellationError() }
    func branches(_ repo: Repository) async throws -> [Branch] { [] }
    func worktrees(_ repo: Repository) async throws -> [Worktree] { [] }
    func commits(_ repo: Repository, ref: String, skip: Int, limit: Int, search: String) async throws -> [Commit] { [] }
    func paths(_ repo: Repository, ref: String) async throws -> [String] { ["example.swift"] }
    func file(_ repo: Repository, ref: String, path: String) async throws -> Document {
        Document(text: ref, binary: false, truncated: false)
    }
    func file(_ set: ChangeSet, _ change: Change, side: Side) async throws -> Document { throw CancellationError() }
    func preview(_ repo: Repository, ref: String, path: String) async throws -> PreviewFile {
        throw CancellationError()
    }
    func preview(_ set: ChangeSet, _ change: Change, side: Side) async throws -> PreviewFile {
        throw CancellationError()
    }
    func pull(_ repo: Repository, number: Int) async throws -> PullRequest { throw CancellationError() }
    func discussion(_ pr: PullRequest) async throws -> Discussion { throw CancellationError() }
    func changes(_ repo: Repository, _ comparison: Comparison) async throws -> ChangeSet { throw CancellationError() }
    func diff(_ set: ChangeSet, _ change: Change, context: Int) async throws -> Document { throw CancellationError() }
    func semantics(_ set: ChangeSet, _ change: Change) async throws -> SemanticReport? { nil }
    func avatar(for login: String, url: String?) async -> Data? { nil }
    func cachedInsight(_ request: InsightRequest) async -> Insight? { nil }
    func insight(_ request: InsightRequest, refresh: Bool) async throws -> Insight { throw Fixture.Failure() }
    func logo(in repo: Repository) async -> ProjectLogo? { nil }
    func image(at url: URL) async throws -> Data { throw CancellationError() }
    func usage(of tree: Worktree) async throws -> StorageUsage { throw CancellationError() }
    func snapshot(_ repo: Repository, sha: String) async throws -> Int64 { throw CancellationError() }
}

@Test @MainActor func visibleFileFollowsBranchSelection() async throws {
    let suite = UUID().uuidString
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    let library = Library(backend: InboxSource(), store: store)
    let browser = Browser(library: library, preferences: Preferences(store: store))
    let repo = Repository(path: "/fixture/1", slug: nil)
    browser.jump(to: Subject(repo: repo, kind: .file("example.swift", ref: "HEAD")))
    try await waitForText("HEAD", in: browser)
    browser.setRef("topic", for: repo)
    #expect(browser.ref(for: repo) == "topic")
    try await waitForText("topic", in: browser)
}

@MainActor private func waitForText(_ expected: String, in browser: Browser) async throws {
    let end = ContinuousClock.now + .seconds(5)
    while browser.page?.blocks.first?.diff?.lines.first?.text != expected && ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(browser.page?.blocks.first?.diff?.lines.first?.text == expected)
}

@Test @MainActor func inboxWaitsForEveryRepository() async throws {
    let suite = UUID().uuidString
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    let source = InboxSource()
    let library = Library(backend: source, store: store)
    library.choose(InboxSource.projects)
    await library.start()
    let deadline = ContinuousClock.now + .seconds(3)
    while library.isRefreshing && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(!library.isRefreshing)
    #expect(await source.received.count == 12)
    try await Task.sleep(for: .milliseconds(150))
}
