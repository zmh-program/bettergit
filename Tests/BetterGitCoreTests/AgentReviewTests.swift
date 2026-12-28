import Foundation
import Testing

@testable import BetterGitCore

@Test func profilesKeepLegacyAnswersButIsolateOtherSettings() throws {
    var request = InsightRequest(.explain, repository: "demo", text: "start()")
    let original = try request.key(account: "one")
    let profiles = [
        AgentProfile(agent: .codex), AgentProfile(agent: .claude),
        AgentProfile(agent: .codex, model: "model-a"),
        AgentProfile(agent: .codex, effort: "high"),
        AgentProfile(agent: .codex, instructions: "Check shutdown"),
        AgentProfile(agent: .external),
    ]
    var keys = Set([original])
    for profile in profiles {
        request.profile = profile
        #expect(try keys.insert(request.key(account: "one")).inserted)
    }
    request.profile = .init()
    #expect(try request.key(account: "one") == original)
    #expect(throws: ReaderError.self) { try AgentProfile(agent: .codex, model: "--run").validate() }
    #expect(throws: ReaderError.self) { try AgentProfile(agent: .claude, effort: "other").validate() }
    #expect(throws: ReaderError.self) { try AgentProfile(instructions: "token=example_123456789").validate() }
}

@Test func reviewDeliveryUsesAnImmutableCommitAndKeepsExternalDataSeparate() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("a.swift", "let delay = 1\n")
    try f.commit("Before")
    try f.put("a.swift", "let delay = 1000\n")
    try f.commit("After")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let cmd = try ReaderCommand(["commit", "HEAD"], cwd: f.url)
    let review = try await reader.externalReview(cmd, language: .english)
    let set = try #require(review.request.changes)
    #expect(review.request.title == "After")
    #expect(review.request.profile.agent == .external)
    try f.put("a.swift", "let delay = 2000\n")
    try f.commit("Newer")
    let pinned = try await reader.resolve(review.command)
    guard case .commits(let commits) = pinned.target else {
        Issue.record("Expected commit")
        return
    }
    #expect(commits.first?.sha == set.head)
    let result = Insight(summary: "Read the duration")
    try await reader.publish(result, for: review)
    var manual = review.request
    manual.profile = .init()
    #expect(await reader.cachedInsight(manual) == nil)
    #expect(await reader.cachedInsight(review.request)?.summary == result.summary)
    let newer = try await reader.externalReview(cmd, language: .english)
    #expect(await reader.cachedInsight(newer.request) == nil)
}

@Test func temporarySessionIsPrivateAndExpiresOnClose() throws {
    let request = InsightRequest(.translate, repository: "demo", text: "Sentences.")
    let channel = try ReviewSession(request: request)
    defer { channel.close() }
    let other = try ReviewSession(id: channel.id)
    #expect(try other.request().action == .translate)
    #expect(try other.request().text == nil)
    channel.close()
    #expect(throws: (any Error).self) { try other.request() }
}

@Test func agentWarmCommandValidatesOptionsBeforeResolvingRepositories() throws {
    let command = try #require(
        try WarmCommand([
            "warm", "pr", "17", "--agent", "codex", "--model", "custom", "--effort", "xhigh", "--json",
        ]))
    #expect(command.profile?.agent == .codex)
    #expect(command.profile?.effort == "xhigh")
    #expect(command.profile?.model == "custom")
    #expect(try WarmCommand(["warm", "pr", "17"])?.profile == nil)
    for extra in [
        ["--agent", "unsupported"], ["--agent", "codex", "--agent", "deepseek"],
        ["--agent", "claude", "--effort", "random"], ["--model", "--version"],
        ["--agent", "antigravity"],
    ] {
        #expect(throws: ReaderError.self) { try WarmCommand(["warm", "pr", "17"] + extra) }
    }
}

@Test func isolatedReviewDeliversValidatedProgressBeforeCompletion() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("code.swift", "var state = 1\n")
    try f.commit("Before")
    try f.put("code.swift", "var state = 2\n")
    try f.commit("After")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let set = try await reader.changes(Repository(path: f.url.path, slug: nil), .commit("HEAD"))
    var input = InsightRequest(.review, repository: f.url.path, changes: set)
    input.profile = AgentProfile(agent: .codex, instructions: "Check state ownership.")
    let (stream, continuation) = AsyncStream<Insight>.makeStream()
    let capture: @Sendable (Insight) async -> Void = { continuation.yield($0) }
    let result = try await ToolReview.$progress.withValue(capture) {
        try await ToolReview.run(input) { prompt, session in
            #expect(prompt.contains("Check state ownership."))
            #expect(!prompt.contains(f.url.path))
            let request = try ReviewSession(id: session.id).request()
            let tools = ReviewTools(request, publish: { try session.publish($0) })
            _ = try await tools.call("read_diff", Data(#"{"path":"code.swift"}"#.utf8))
            _ = try await tools.call(
                "annotate",
                Data(
                    #"{"path":"code.swift","line":1,"side":"right","quote":"2","explanation":"The initial state changes."}"#
                        .utf8))
            let timeout = Task {
                try await Task.sleep(for: .seconds(3))
                continuation.finish()
            }
            defer { timeout.cancel() }
            var iterator = stream.makeAsyncIterator()
            let update = await iterator.next()
            #expect(update?.notes.first?.segments.first?.quote == "2")
            #expect(update?.summary.isEmpty == true)
            _ = try await tools.call("summarize", Data(#"{"summary":"The initial state is now two."}"#.utf8))
            return "Done"
        }
    }
    #expect(result.agent == .codex && result.summary == "The initial state is now two.")
    #expect(result.notes.count == 1)
}

@Test func plainTranslationHasNoMCPFileScopeAndNoStructuredOutputRequirement() async throws {
    let input = InsightRequest(.translate, language: .english, repository: "/private/repo", text: "Example")
    let answer = try await ToolReview.run(input) { prompt, session in
        #expect(prompt.contains("Example") && !prompt.contains("/private/repo"))
        let scope = try session.request()
        #expect(scope.repository.isEmpty && scope.text == nil)
        #expect(ReviewTools(scope, publish: { _ in }).tools.isEmpty)
        return "A plain reply."
    }
    #expect(answer.summary == "A plain reply.")
}
