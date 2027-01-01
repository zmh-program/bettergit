import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

struct Fixture: Backend {
    struct Failure: LocalizedError { var errorDescription: String? { "Not available" } }

    var repositories: [Repository] = []
    var path = "example.swift"
    var saved: @Sendable (Repository) -> [PullRequest] = { _ in [] }
    var fetch: @Sendable (Repository) async throws -> [PullRequest] = { _ in [] }
    var compare: @Sendable (Comparison) async throws -> ChangeSet = { _ in .fixture([.fixture("example.swift")]) }
    var talk: Discussion?
    var reviewCheckpoint: String?
    var converse: @Sendable (PullRequest) async throws -> Discussion = { _ in throw Failure() }
    var log: @Sendable (String) async throws -> [Commit] = { _ in [] }
    var heads: [Branch] = []
    var trees: [Worktree] = []
    var logo: @Sendable (Repository) async -> ProjectLogo? = { _ in nil }
    var usage: @Sendable (Worktree) async throws -> StorageUsage = { _ in StorageUsage(bytes: [:]) }
    var snapshot: @Sendable (String) async throws -> Int64 = { _ in 0 }
    var patch: @Sendable (Change) async -> String = { "@@ -1,2 +1,2 @@\n same\n-old \($0.path)\n+new \($0.path)\n" }
    var portrait: @Sendable (String, String?) async -> Data? = { _, _ in nil }
    var look: @Sendable (Change, Side) async throws -> PreviewFile = { _, _ in throw Failure() }
    var glance: @Sendable (String, String) async throws -> PreviewFile = { _, _ in throw Failure() }
    var text: @Sendable (String, String) async throws -> Document = {
        Document(text: "\($0) at \($1)", binary: false, truncated: false)
    }
    var version: @Sendable (Change, Side) async throws -> Document = { _, _ in throw Failure() }
    var remembered: @Sendable (InsightRequest) -> Insight? = { _ in nil }
    var answer: @Sendable (InsightRequest, Bool) async throws -> Insight = { _, _ in throw Failure() }
    var meaning: @Sendable (Change) async throws -> SemanticReport? = { _ in nil }

    func discover(in folder: URL) async -> [Repository] { repositories.filter { $0.path.hasPrefix(folder.path + "/") } }
    func add(_ url: URL) async throws -> Repository {
        guard let repo = repositories.first(where: { $0.path == url.path }) else { throw Failure() }
        return repo
    }
    func branches(_ repo: Repository) async throws -> [Branch] { heads }
    func worktrees(_ repo: Repository) async throws -> [Worktree] { trees }
    func commits(_ repo: Repository, ref: String, skip: Int, limit: Int, search: String) async throws -> [Commit] {
        skip == 0 ? try await log(ref) : []
    }
    func paths(_ repo: Repository, ref: String) async throws -> [String] { [path] }
    func file(_ repo: Repository, ref: String, path: String) async throws -> Document {
        try await text(path, ref)
    }
    func file(_ set: ChangeSet, _ change: Change, side: Side) async throws -> Document {
        try await version(change, side)
    }
    func preview(_ repo: Repository, ref: String, path: String) async throws -> PreviewFile {
        try await glance(path, ref)
    }
    func preview(_ set: ChangeSet, _ change: Change, side: Side) async throws -> PreviewFile {
        try await look(change, side)
    }
    func cachedPulls(_ repo: Repository) async -> [PullRequest] { saved(repo) }
    func pulls(_ repo: Repository, page: Int, openOnly: Bool) async throws -> [PullRequest] { try await fetch(repo) }
    func pull(_ repo: Repository, number: Int) async throws -> PullRequest { throw Failure() }
    func cachedDiscussion(_ pr: PullRequest) async -> Discussion? { talk }
    func discussion(_ pr: PullRequest) async throws -> Discussion { try await converse(pr) }
    func reviewedSHA(_ pr: PullRequest) async -> String? { reviewCheckpoint }
    func markReviewed(_ pr: PullRequest) async {}
    func changes(_ repo: Repository, _ comparison: Comparison) async throws -> ChangeSet {
        try await compare(comparison)
    }
    func diff(_ set: ChangeSet, _ change: Change, context: Int) async throws -> Document {
        Document(text: await patch(change), binary: false, truncated: false)
    }
    func semantics(_ set: ChangeSet, _ change: Change) async throws -> SemanticReport? { try await meaning(change) }
    func avatar(for login: String, url: String?) async -> Data? { await portrait(login, url) }
    func cachedInsight(_ request: InsightRequest) async -> Insight? { remembered(request) }
    func insight(_ request: InsightRequest, refresh: Bool) async throws -> Insight {
        try await answer(request, refresh)
    }
    func logo(in repo: Repository) async -> ProjectLogo? { await logo(repo) }
    func image(at url: URL) async throws -> Data {
        guard url.pathExtension == "png" else { throw Failure() }
        return Data(url.lastPathComponent.utf8)
    }
    func usage(of tree: Worktree) async throws -> StorageUsage { try await usage(tree) }
    func snapshot(_ repo: Repository, sha: String) async throws -> Int64 { try await snapshot(sha) }
}

extension Repository {
    static func fixture(_ name: String) -> Repository { Repository(path: "/fixture/\(name)", slug: "test/\(name)") }
}

extension PullRequest {
    static func fixture(
        _ number: Int, head: String? = nil, in slug: String = "test/one", updated: Date? = nil
    ) -> PullRequest {
        PullRequest(
            slug: slug, number: number, title: "Pull \(number)", author: "reader", state: "OPEN", body: "",
            draft: false,
            updated: updated ?? Date(timeIntervalSince1970: Double(1_000_000 - number)), base: "base",
            head: head ?? "head-\(number)", baseBranch: "main",
            headBranch: "topic-\(number)", additions: 1, deletions: 1, changedFiles: 1, commentCount: 0)
    }
}

extension Commit {
    static func fixture(_ number: Int) -> Commit {
        Commit(
            sha: "c\(number)", subject: "Commit \(number)", author: "reader", body: "",
            date: Date(timeIntervalSince1970: Double(number)))
    }
}

extension Change {
    static func fixture(_ path: String, _ additions: Int = 1, _ deletions: Int = 1) -> Change {
        Change(path: path, oldPath: nil, kind: .modified, additions: additions, deletions: deletions, binary: false)
    }
}

extension ChangeSet {
    static func fixture(_ changes: [Change], head: String = "head") -> ChangeSet {
        ChangeSet(base: "base", head: head, changes: changes, warning: nil, directory: "/fixture", working: false)
    }

    static func working(_ changes: [Change], in directory: String = "/fixture") -> ChangeSet {
        ChangeSet(base: "base", head: "", changes: changes, warning: nil, directory: directory, working: true)
    }
}

extension ReviewThread {
    static func fixture(
        _ id: String, _ path: String, _ side: Side = .right, line: Int? = nil, originalLine: Int? = nil,
        outdated: Bool = false
    ) -> ReviewThread {
        ReviewThread(
            id: id, path: path, side: side, line: line, startLine: nil, originalLine: originalLine, outdated: outdated,
            resolved: false, hunk: "", comments: [])
    }
}

extension Subject {
    static func pull(_ number: Int, _ scope: Scope = .all, in repo: Repository = .fixture("one")) -> Subject {
        Subject(repo: repo, kind: .pull(.fixture(number, in: repo.slug ?? ""), scope))
    }

    static func commit(_ number: Int, in repo: Repository = .fixture("one")) -> Subject {
        Subject(repo: repo, kind: .commit(.fixture(number)))
    }
}

@MainActor func browser(_ backend: Fixture, _ store: UserDefaults) -> Browser {
    Browser(library: Library(backend: backend, store: store, folders: []), preferences: Preferences(store: store))
}

func answering(after delay: @escaping @Sendable (Int) -> Duration) -> Fixture {
    Fixture(compare: { comparison in
        if case .pull(let pr, _) = comparison { try await Task.sleep(for: delay(pr.number)) }
        return .fixture([.fixture("example.swift")])
    })
}

@MainActor func book(_ subjects: [Subject], _ backend: any Backend = Fixture()) async throws -> Book {
    try await Book.open(Reading(subjects), backend: backend, shelf: Shelf())
}

@MainActor func withStore(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
    let name = UUID().uuidString
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    try await body(store)
}

@MainActor func reach(within limit: Duration = .seconds(3), _ isReached: () -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
    while !isReached(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
    try #require(isReached())
}

// Where the reader is, with midnights and a language of its own.
struct Place {
    var calendar = Calendar(identifier: .gregorian)
    let locale: Locale

    init(_ zone: String = "Europe/Zurich", locale: String = "en_US") throws {
        self.locale = Locale(identifier: locale)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
    }

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) throws -> Date {
        try #require(
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    func moment(_ date: Date, at now: Date) -> Moment { Moment(date, now: now, calendar: calendar, locale: locale) }

    @MainActor func timekeeper(_ watch: Watch, _ center: NotificationCenter = NotificationCenter()) -> Timekeeper {
        Timekeeper(center, calendar: calendar, locale: locale) { watch.look() }
    }
}

// Stands still until it is set, and knows how often it was looked at.
@MainActor final class Watch {
    var time: Date
    private(set) var looks = 0

    init(_ time: Date) { self.time = time }

    func look() -> Date {
        looks += 1
        return time
    }
}

// The colors of a view as it is drawn, each by its place in it.
@MainActor func colors(of view: NSView) throws -> (_ x: CGFloat, _ y: CGFloat) -> NSColor? {
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
    return { bitmap.colorAt(x: Int($0 * scale), y: Int($1 * scale))?.usingColorSpace(.sRGB) }
}

extension NSColor {
    // The color an appearance draws, in the space of the pictures taken above.
    func drawn(isDark: Bool = false) -> NSColor {
        var drawn = self
        NSAppearance(named: isDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            drawn = usingColorSpace(.sRGB) ?? self
        }
        return drawn
    }

    func isLike(_ other: NSColor?) -> Bool {
        guard let other else { return false }
        return abs(redComponent - other.redComponent) < 0.01 && abs(greenComponent - other.greenComponent) < 0.01
            && abs(blueComponent - other.blueComponent) < 0.01
    }

    // How well one of them is told from the other, from 1 to 21.
    func contrast(to other: NSColor) -> CGFloat {
        func light(_ color: NSColor) -> CGFloat {
            let parts = [color.redComponent, color.greenComponent, color.blueComponent]
                .map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
        }
        let (mine, theirs) = (light(self), light(other))
        return (max(mine, theirs) + 0.05) / (min(mine, theirs) + 0.05)
    }
}
