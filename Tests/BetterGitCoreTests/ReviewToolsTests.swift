import Foundation
import Testing

@testable import BetterGitCore

private actor Publications {
    var values: [Insight] = []
    var opened = 0
    private var reject = false

    func failNext() { reject = true }

    func publish(_ insight: Insight) throws {
        if reject {
            reject = false
            throw ReaderError("Publication failed.")
        }
        values.append(insight)
    }

    func open() { opened += 1 }
}

private func reviewRequest(_ fixture: Fixture) async throws -> InsightRequest {
    try fixture.put("Start.swift", "task = start()\n")
    try fixture.put("Stop.swift", "task.cancel()\n")
    try fixture.put(".env", "PRIVATE=something\n")
    try fixture.commit("Cancel pending tasks")
    let repo = Repository(path: fixture.url.path, slug: "demo/reader")
    let reader = Reader(root: fixture.root.appendingPathComponent("cache"))
    let set = try await reader.changes(repo, .commit("HEAD"))
    let pr = PullRequest(
        slug: "demo/reader", number: 1, title: "Cancel pending tasks", author: "tester", state: "OPEN",
        body: "Stop pending requests on close.", draft: false, updated: Date(),
        base: set.base, head: set.head, baseBranch: "main", headBranch: "feature",
        additions: 3, deletions: 0, changedFiles: 3, commentCount: 0)
    var request = InsightRequest(.review, repository: repo.path, title: pr.title, pull: pr, changes: set)
    request.profile.agent = .codex
    return request
}

private let start = Data(
    #"{"path":"Start.swift","side":"right","line":1,"quote":"start()","explanation":"Begins a request."}"#.utf8)
private let stop = Data(
    #"{"path":"Stop.swift","side":"right","line":1,"quote":"task.cancel()","explanation":"Cancels pending work."}"#.utf8
)
private let link = Data(#"{"from":"n1","to":"n2"}"#.utf8)

@Test func reviewToolsStreamVerifiedBidirectionalNotesWithoutChangingGit() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let output = Publications()
    let tools = try await ReviewTools(
        reviewRequest(f), publish: { try await output.publish($0) }, open: { await output.open() })
    #expect(
        Set(tools.tools.map(\.name)) == [
            "list_files", "read_diff", "read_context", "annotate", "connect", "prioritize", "summarize",
            "translate", "open_review",
        ])
    for tool in tools.tools {
        let schema = try #require(JSONSerialization.jsonObject(with: tool.inputSchema) as? [String: Any])
        #expect(schema["additionalProperties"] as? Bool == false)
        #expect(schema["type"] as? String == "object")
    }
    let files = try await tools.call("list_files", Data("{}".utf8))
    #expect(!files.contains(".env"))
    _ = try await tools.call("open_review", Data("{}".utf8))
    #expect(await output.opened == 1)
    _ = try await tools.call("read_diff", Data(#"{"path":"Start.swift"}"#.utf8))
    _ = try await tools.call("read_context", Data(#"{"path":"Stop.swift","side":"right","line":1}"#.utf8))
    #expect(await output.values.isEmpty)
    let priority = Data(#"{"path":"Start.swift","tier":1,"rationale":"Follow the request lifetime."}"#.utf8)
    _ = try await tools.call("prioritize", priority)
    let id = try await tools.call("annotate", start)
    #expect(id == #"{"id":"n1"}"#)
    _ = try await tools.call("annotate", stop)
    _ = try await tools.call("connect", link)
    _ = try await tools.call("summarize", Data(#"{"summary":"Review **cancellation** in start()."}"#.utf8))
    _ = try await tools.call("translate", Data(#"{"translation":"Close cancels pending requests."}"#.utf8))
    let edits = await output.values
    #expect(edits.count == 6)
    #expect(edits[0].notes.first?.segments.isEmpty == true)
    #expect(edits[1].notes.first?.segments.first?.related == nil)
    let result = try #require(edits.last)
    #expect(result.agent == .codex)
    #expect(result.translation == "Close cancels pending requests.")
    #expect(result.summary == "Review **cancellation** in start().")
    #expect(result.sampledFiles == 2 && result.totalFiles == 3 && result.partial)
    let first = try #require(result.notes.first { $0.path == "Start.swift" })
    let second = try #require(result.notes.first { $0.path == "Stop.swift" })
    #expect(first.tier == 1 && first.comment == "Follow the request lifetime.")
    #expect(first.segments.first?.related?.path == second.path)
    #expect(second.segments.first?.related?.quote == "start()")
    #expect(try JSONDecoder().decode(Insight.self, from: JSONEncoder().encode(result)) == result)
    #expect(try f.git("status", "--porcelain").isEmpty)
}

@Test func reviewToolsFailClosedWithoutPartialWrites() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let request = try await reviewRequest(f)
    let output = Publications()
    let tools = ReviewTools(request, publish: { try await output.publish($0) })
    #expect(!tools.tools.contains { $0.name == "open_review" })
    let badCalls = [
        ("open_review", "{}"), ("list_files", #"{"path":"Start.swift"}"#), ("read_diff", "[]"),
        ("execute", "{}"), ("read_diff", #"{"path":".env"}"#), ("read_diff", #"{"path":"Start.swift","offset":true}"#),
        ("read_context", #"{"path":"Stop.swift","side":"right","line":0}"#),
        ("annotate", #"{"path":"Start.swift","side":"right","line":1,"quote":"invented","explanation":"Text"}"#),
        ("prioritize", #"{"path":"Start.swift","tier":1,"rationale":"No evidence yet."}"#),
        ("prioritize", #"{"path":"Start.swift","tier":false,"rationale":"Wrong type."}"#),
        ("prioritize", #"{"path":".env","tier":1,"rationale":"Hidden."}"#),
        ("summarize", #"{"summary":"[run](file:///tmp/test)"}"#),
        ("summarize", #"{"summary":"<img src='file:///tmp/test'>"}"#),
        ("summarize", #"{"summary":"  "}"#), ("summarize", #"{"summary":"password = credential-fixture"}"#),
        ("translate", #"{"translation":"![image](https://example.com)"}"#),
        ("connect", #"{"from":"n1","to":"n1"}"#),
    ]
    for (name, body) in badCalls {
        await #expect(throws: ReaderError.self) { try await tools.call(name, Data(body.utf8)) }
    }
    let large = try JSONEncoder().encode(["summary": String(repeating: "a", count: 140_000)])
    await #expect(throws: ReaderError.self) { try await tools.call("summarize", large) }
    await output.failNext()
    await #expect(throws: ReaderError.self) { try await tools.call("annotate", start) }
    #expect(await output.values.isEmpty)
    let id = try await tools.call("annotate", stop)
    #expect(id == #"{"id":"n1"}"#)
    await #expect(throws: ReaderError.self) { try await tools.call("connect", link) }
    #expect(await output.values.last?.notes.map(\.path) == ["Stop.swift"])
}

@Test func reviewToolsPreserveLinksWhenUpdatingExplanations() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let output = Publications()
    let tools = try await ReviewTools(reviewRequest(f), publish: { try await output.publish($0) })
    _ = try await tools.call("annotate", start)
    _ = try await tools.call("annotate", stop)
    _ = try await tools.call("connect", link)
    let text = String(decoding: start, as: UTF8.self).replacing("Begins a request.", with: "New explanation.")
    let id = try await tools.call("annotate", Data(text.utf8))
    #expect(id == #"{"id":"n1"}"#)
    let snapshot = await output.values.last
    let marks = try #require(snapshot).notes.flatMap(\.segments)
    #expect(marks.count == 2)
    #expect(marks.allSatisfy { $0.related != nil })
    #expect(marks.contains { $0.explanation == "New explanation." })
}

@Test func reviewToolsCannotReadOrPublishForOtherActions() async throws {
    for action in [InsightRequest.Action.translate, .explain, .review] {
        let request = InsightRequest(action, repository: "repo", text: "text")
        let tools = ReviewTools(request, publish: { _ in Issue.record("Unexpected publication.") })
        #expect(tools.tools.isEmpty)
        await #expect(throws: ReaderError.self) { try await tools.call("list_files", Data("{}".utf8)) }
        await #expect(throws: ReaderError.self) {
            try await tools.call("summarize", Data(#"{"summary":"Unsupported."}"#.utf8))
        }
    }
}

@Test func reviewToolsRejectActiveMarkdownEvenAfterPreprocessing() throws {
    for text in [
        "[run]<!--hidden-->(file:///tmp/test)", "![tracking](https://example.com)",
        "[app][x]\n\n[x]: someapp://trigger", "<a href='file:///tmp/test'>run</a>", "<!-- -->",
        "javascript\0code", "token = secret-fixture",
    ] {
        #expect(throws: ReaderError.self) { try ReviewTools.validateProse(text, limit: 1024) }
    }
    let markdown = "**Result**\n\nThe guard uses `value < limit`."
    #expect(try ReviewTools.validateProse(markdown, limit: 1024) == markdown)
}

@Test func reviewToolsDistinguishPageSkipsFromFullReview() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("Steps.swift", (1...350).map { "step(\($0))" }.joined(separator: "\n"))
    try f.commit("Add steps")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let set = try await reader.changes(Repository(path: f.url.path, slug: nil), .commit("HEAD"))
    let output = Publications()
    let tools = ReviewTools(
        .init(.review, repository: f.url.path, changes: set), publish: { try await output.publish($0) })
    for offset in [300, 0, 300] {
        _ = try await tools.call("read_diff", Data(#"{"path":"Steps.swift","offset":\#(offset)}"#.utf8))
        _ = try await tools.call("summarize", Data(#"{"summary":"Review the order of steps."}"#.utf8))
    }
    let statuses = await output.values.map(\.partial)
    #expect(statuses == [true, true, false])
}
