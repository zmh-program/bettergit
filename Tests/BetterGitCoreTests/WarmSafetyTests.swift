import Foundation
import Synchronization
import Testing

@testable import BetterGitCore

private func warmPair(_ f: Fixture) async throws -> (Repository, PullRequest) {
    try f.put("state.swift", "let saved = false\n")
    try f.commit("Before")
    let base = try f.git("rev-parse", "HEAD")
    try f.put("state.swift", "let saved = true\n")
    try f.commit("After")
    let repo = try await Projects.project(f.url)
    let pull = PullRequest(
        slug: try #require(repo.slug), number: 9, title: "Save", author: "author", state: "OPEN", body: "Save state.",
        draft: false, updated: .now, base: base, head: try f.git("rev-parse", "HEAD"), baseBranch: "main",
        headBranch: "save", additions: 1, deletions: 1, changedFiles: 1, commentCount: 0)
    return (repo, pull)
}

private let savedReview = #"""
    {"summary":"Keep the state.","translation":"Save state.","notes":[
        {"path":"state.swift","tier":2,"evidence":"saved = true","comment":"Check persistence."}]}
    """#

@Test func warmSafetySerializesGenerationThroughPublicationAcrossReaders() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (repo, pull) = try await warmPair(f)
    let root = f.root.appendingPathComponent("cache")
    let cli = Reader(root: root)
    let other = Reader(root: root)
    let plan = try await cli.prepareWarm(repo, number: pull.number) { _, _ in pull }
    let checking = AsyncStream.makeStream(of: Bool.self)
    let first = Task {
        defer { checking.continuation.finish() }
        return try await cli.warm(plan, ask: { _ in savedReview }) { _, _ in
            checking.continuation.yield(true)
            try await Task.sleep(for: .milliseconds(200))
            return pull
        }
    }
    for await _ in checking.stream { break }
    let second = try await other.autoWarm(
        repo, pull: pull, language: .simplifiedChinese,
        ask: { _ in
            Issue.record("Billed twice while the first result was being checked.")
            return savedReview
        }, fetch: { _, _ in throw CancellationError() })
    #expect(try await !first.value.cached)
    #expect(second.cached)
}

@Test func warmSafetyUsesSuppliedPullAndChecksOnlyNewAnswers() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (repo, pull) = try await warmPair(f)
    let root = f.root.appendingPathComponent("cache")
    let app = Reader(root: root)
    let count = Mutex(0)
    let fresh = try await app.autoWarm(
        repo, pull: pull, language: .english,
        ask: { _ in
            DSH.meter?.add(
                .init(inputTokens: 100, outputTokens: 120, cacheReadTokens: 50, cacheWriteTokens: 0, totalTokens: 270))
            return savedReview
        },
        fetch: { _, _ in
            count.withLock { $0 += 1 }
            return pull
        })
    #expect(count.withLock { $0 } == 1)
    #expect(!fresh.cached && fresh.snapshot.usage?.input == 150)
    let hit = try await Reader(root: root).autoWarm(
        repo, pull: pull, language: .english,
        ask: { _ in
            throw CancellationError()
        }, fetch: { _, _ in throw CancellationError() })
    #expect(hit.cached && hit.snapshot == fresh.snapshot)
    await #expect(throws: ReaderError.self) {
        try await app.autoWarm(repo, pull: pull, language: .german, ask: { _ in savedReview }, fetch: { _, _ in pull })
    }
}

@Test func warmSafetyEnforcesPeakCeilingAndFreshUsageEveryCall() throws {
    #expect(try WarmBudget.reserve(bytes: 100_000, spent: 0) == 281_920)
    #expect(throws: ReaderError.self) { try WarmBudget.reserve(bytes: 100_000, spent: 218_080) }
    let first = Insight.Usage(model: DSH.model, input: 9000, hit: 2000, output: 500)
    let second = Insight.Usage(model: DSH.model, input: 15_000, hit: 5000, output: 1000)
    #expect(try WarmBudget.charge(before: nil, after: first) == 18_080)
    #expect(try WarmBudget.charge(before: first, after: second) == 10_120)
    #expect(throws: ReaderError.self) { try WarmBudget.charge(before: first, after: first) }
    #expect(throws: ReaderError.self) { try WarmBudget.charge(before: first, after: nil) }
}

@Test func warmSafetyChecksCurrentRemoteBeforeSendingCode() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (repo, pull) = try await warmPair(f)
    try f.git("remote", "set-url", "origin", "https://github.com/elsewhere/reassigned.git")
    let app = Reader(root: f.root.appendingPathComponent("cache"))
    await #expect(throws: ReaderError.self) {
        try await app.autoWarm(
            repo, pull: pull, language: .english,
            ask: { _ in
                Issue.record("Repository no longer belongs to the selected project.")
                return savedReview
            }, fetch: { _, _ in pull })
    }
}

@Test func warmSafetyKeepsInterruptedReservationsAcrossLaunches() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let root = f.root.appendingPathComponent("cache")
    let calls = Mutex(0)
    for key in ["previous", "shared", "shared"] {
        let app = Reader(root: root)
        await DSH.$meter.withValue(DSH.Meter()) {
            do {
                _ = try await app.meteredWarm(
                    String(repeating: "a", count: 110_000), key: key, previousKeys: ["previous"]
                ) { _ in
                    calls.withLock { $0 += 1 }
                    throw CancellationError()
                }
                Issue.record("Unexpected unverified answer.")
            } catch is CancellationError {
                #expect(calls.withLock { $0 } == 1)
            } catch {
                #expect(error.localizedDescription == WarmBudget.exceeded.localizedDescription)
            }
        }
    }
    #expect(calls.withLock { $0 } == 1)
}
