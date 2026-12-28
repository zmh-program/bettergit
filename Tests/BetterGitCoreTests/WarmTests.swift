import Foundation
import Testing

@testable import BetterGitCore

@Test func warmCommandUsesTheSameProjectAsOpeningAPull() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    try fixture.put("src/main.swift", "let answer = 1")
    let args = ["-C", "src", "warm", "pr", "9", "2", "9", "--json", "--refresh", "--language", "zh-Hans"]
    let command = try #require(try WarmCommand(args, cwd: fixture.url))
    #expect(command.numbers == [9, 2])
    #expect(command.language == .simplifiedChinese && command.json && command.refresh)
    let repo = try await command.project()
    let app = Reader(root: fixture.root.appendingPathComponent("cache"))
    let project = try await app.resolve(ReaderCommand(["open"], cwd: fixture.url))
    #expect(repo == project.repo && repo.slug == "sample/Reader")
    #expect(try WarmCommand(["pr", "1"]) == nil)
    #expect(try WarmCommand(["-C", "warm", "pr", "1"]) == nil)
    #expect(try WarmCommand(["warm", "pr", "1", "--language", "original"])?.language == .original)
    for args in [
        ["warm"], ["warm", "pr"], ["warm", "commit", "1"], ["warm", "pr", "0"],
        ["warm", "pr", "-4"], ["warm", "pr", "4", "--commit", "abcd"],
        ["warm", "pr", "1", "--language"], ["warm", "pr", "2", "--language", "bad"],
        ["warm", "pr", "1", "--json", "--json"],
    ] {
        #expect(throws: ReaderError.self) { try WarmCommand(args) }
    }
}

private func warmFixture(_ fixture: Fixture) throws -> PullRequest {
    try fixture.put("reader.swift", "let delay = 10\n")
    try fixture.commit("Start")
    let base = try fixture.git("rev-parse", "HEAD")
    try fixture.put("reader.swift", "let delay = 20\n")
    try fixture.commit("End")
    return PullRequest(
        slug: "sample/Reader", number: 4, title: "Change delay", author: "author", state: "OPEN",
        body: "Review timing.",
        draft: false, updated: .now, base: base, head: try fixture.git("rev-parse", "HEAD"), baseBranch: "main",
        headBranch: "change", additions: 1, deletions: 1, changedFiles: 1, commentCount: 0)
}

private let result = #"""
    {"summary":"Timing changes.","translation":"Check timing.","notes":[
      {"path":"reader.swift","tier":2,"evidence":"delay = 20","comment":"Check the slower interval."}]}
    """#

@Test func warmPublishesTheAppSnapshotOnlyForTheVerifiedPull() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let pull = try warmFixture(f)
    let repo = try await Projects.project(f.url)
    let cache = f.root.appendingPathComponent("cache")
    let reader = Reader(root: cache)
    let app = Reader(root: cache)
    try f.put("reader.swift", "private unsaved content")
    let before = try f.git("status", "--porcelain")
    let plan = try await reader.prepareWarm(repo, number: 4) { slug, number in
        #expect(slug == pull.slug && number == pull.number)
        return pull
    }
    #expect(plan.cached == nil)
    let request = InsightRequest(
        .review, repository: repo.path, title: pull.title, pull: pull, changes: try await app.changes(repo, .pull(pull))
    )
    let snapshot = try await reader.warm(
        plan,
        ask: { prompt in
            #expect(prompt.contains("delay = 20") && !prompt.contains("private unsaved content"))
            return result
        }, fetch: { _, _ in pull })
    #expect(!snapshot.cached && snapshot.base == pull.base && snapshot.head == pull.head)
    #expect(snapshot.snapshot.translation == "Check timing.")
    #expect(try f.git("status", "--porcelain") == before)
    #expect(await app.cachedInsight(request) == snapshot.snapshot)
    let second = InsightRequest(
        .review, repository: "/another/clone", title: pull.title, pull: pull, changes: plan.request.changes)
    #expect(await reader.cachedInsight(second) == snapshot.snapshot)
    #expect(try second.key(account: "one") != second.key(account: "two"))
    let fork = PullRequest(
        slug: "fork/Reader", number: 4, title: pull.title, author: pull.author, state: pull.state, body: pull.body,
        draft: false, updated: pull.updated, base: pull.base, head: pull.head, baseBranch: "main", headBranch: "change",
        additions: 1, deletions: 1, changedFiles: 1, commentCount: 0)
    let other = InsightRequest(
        .review, repository: repo.path, title: pull.title, pull: fork, changes: plan.request.changes)
    #expect(await reader.cachedInsight(other) == nil)
    let object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
    #expect((object["snapshot"] as? [String: Any])?["summary"] as? String == "Timing changes.")
    let again = try await reader.warm(plan, ask: { _ in throw CancellationError() }, fetch: { _, _ in pull })
    #expect(again.cached)
    await #expect(throws: ReaderError.self) {
        try await reader.prepareWarm(repo, number: 4) { _, _ in throw ReaderError.network(.offline) }
    }
    await #expect(throws: ReaderError.self) {
        try await reader.warm(
            plan, refresh: true, ask: { _ in result }, fetch: { _, _ in throw ReaderError.network(.offline) })
    }
    #expect(await app.cachedInsight(request) == snapshot.snapshot)
}

@Test func warmRejectsRevertsAndEditedMetadataDuringGeneration() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let pull = try warmFixture(f)
    let repo = try await Projects.project(f.url)
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let plan = try await reader.prepareWarm(repo, number: 4) { _, _ in pull }
    try f.git("revert", "--no-edit", pull.head)
    let revert = try f.git("rev-parse", "HEAD")
    for (field, value) in [
        ("head", revert), ("base", pull.head), ("title", "Changed"), ("body", ""), ("state", "CLOSED"),
    ] {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(pull)) as? [String: Any])
        json[field] = value
        let updated = try JSONDecoder().decode(PullRequest.self, from: JSONSerialization.data(withJSONObject: json))
        await #expect(throws: ReaderError.self) {
            try await reader.warm(plan, ask: { _ in result }, fetch: { _, _ in updated })
        }
        #expect(await reader.cachedInsight(plan.request) == nil)
    }
}

@Test func warmReusesAPreviousPathScopedGuideWithoutCallingAgent() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let pull = try warmFixture(f)
    let repo = try await Projects.project(f.url)
    let root = f.root.appendingPathComponent("cache")
    let app = Reader(root: root)
    let plan = try await app.prepareWarm(repo, number: pull.number) { _, _ in pull }
    let original = Repository(path: "/original", slug: pull.slug.lowercased())
    let old = try plan.request.key(account: await app.scope, clone: original)
    let prior = Insight(summary: "Previously saved guide")
    #expect(Store(root: root).put(old, prior))
    let hit = try await app.autoWarm(
        repo, pull: pull, language: .simplifiedChinese, clones: [repo, original],
        ask: { _ in throw CancellationError() }, fetch: { _, _ in throw CancellationError() })
    #expect(hit.cached && hit.snapshot == prior)
    let clone = InsightRequest(
        .review, repository: "/second", title: pull.title, pull: pull, changes: plan.request.changes)
    #expect(await app.cachedInsight(clone) == prior)
}
