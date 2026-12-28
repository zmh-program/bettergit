import Foundation
import Testing

@testable import BetterGitCore

@Test func analysisIsExplicitAndTranslationKeepsItsOwnLanguage() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let reader = Reader(root: root)
    let input = InsightRequest(.translate, repository: "demo", text: "Keep this line.")
    #expect(input.language == .simplifiedChinese)
    #expect(await reader.cachedInsight(input) == nil)
    let answer = try await reader.insight(input, refresh: false) { prompt in
        #expect(prompt.contains("Simplified Chinese"))
        #expect(prompt.contains("Keep this line."))
        return #"{"summary":"Translation"}"#
    }
    #expect(answer.summary == "Translation")
    #expect(await reader.cachedInsight(input) == answer)
    let other = InsightRequest(.translate, language: .japanese, repository: "demo", text: "Keep this line.")
    #expect(await reader.cachedInsight(other) == nil)
}

private func reviewFixture(_ f: Fixture, files: Int = 0) async throws -> (Reader, InsightRequest) {
    try f.put("ui/Inbox.tsx", "if (account === currentAccount) setMessages(result)\n")
    try f.put("ui/Tag.css", "border-radius: 5px;\n")
    try f.commit("Before")
    try f.put("ui/Inbox.tsx", "setMessages(result)\n")
    try f.put("ui/Tag.css", "border-radius: 6px;\n")
    try f.put("db/migrations/drop.sql", "DROP TABLE customer_invoices;\n")
    try f.put("tests/Inbox.spec.ts", "expect(feed.for(user)).toHaveLength(2)\n")
    try f.put(".env.local", "DATABASE_PASSWORD=fixture-never-share")
    try f.put("blob", "binary\u{0}content")
    for n in 0..<files { try f.put("zzz-\(n).txt", "plain text \(n)\n") }
    try f.commit("After")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let set = try await reader.changes(Repository(path: f.url.path, slug: nil), .commit("HEAD"))
    let request = InsightRequest(.review, repository: f.url.path, title: "Switch accounts", changes: set)
    return (reader, request)
}

private let sampleAnswer = #"""
    {"summary":"Check account switching.","notes":[
    {"path":"ui/Tag.css","tier":3,"evidence":"border-radius: 6px;","comment":"Style only."},
    {"path":"ui/Inbox.tsx","tier":1,"evidence":"setMessages(result)","comment":"Check stale responses."}]}
    """#

@Test func reviewIsBoundToTheLocalRevisionAndVerbatimEvidence() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f)
    try f.put("ui/Inbox.tsx", "private worktree text")
    let answer = try await reader.insight(request, refresh: false) { prompt in
        #expect(prompt.contains("setMessages(result)"))
        #expect(!prompt.contains("private worktree text"))
        #expect(!prompt.contains("fixture-never-share"))
        #expect(!prompt.contains(".env.local"))
        #expect(!prompt.contains(f.root.path))
        return sampleAnswer
    }
    #expect(answer.notes.map(\.tier) == [1, 3])
    #expect(answer.notes.first?.path == "ui/Inbox.tsx")
    #expect(answer.sampledFiles == 4 && answer.totalFiles == 6 && answer.partial)
    #expect(try await reader.insight(request, refresh: false) { _ in throw CancellationError() } == answer)
    let changed = sampleAnswer.replacingOccurrences(of: "ui/Inbox.tsx", with: "ui/Other.tsx")
    let mismatch = sampleAnswer.replacingOccurrences(of: "setMessages(result)", with: "not in the patch")
    for bad in [changed, mismatch, sampleAnswer.replacingOccurrences(of: "tier\":1", with: "tier\":7"), "not JSON"] {
        await #expect(throws: ReaderError.self) {
            try await reader.insight(request, refresh: true) { _ in bad }
        }
    }
    #expect(await reader.cachedInsight(request) == answer)
    try f.commit("New revision")
    let newer = try await reader.changes(Repository(path: f.url.path, slug: nil), .commit("HEAD"))
    #expect(
        await reader.cachedInsight(.init(.review, repository: f.url.path, title: request.title, changes: newer)) == nil)
}

@Test func explanationAndTranslationSendOnlyRequestedContent() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f)
    let input = InsightRequest(
        .explain, repository: f.url.path, changes: request.changes, path: "ui/Tag.css", text: "border-radius: 5px;")
    _ = try await reader.insight(input, refresh: false) { prompt in
        #expect(prompt.contains("border-radius: 5px;"))
        #expect(!prompt.contains("border-radius: 6px;"))
        #expect(!prompt.contains("Inbox"))
        return #"{"summary":"Corner radius"}"#
    }
    let revised = InsightRequest(
        .explain, repository: f.url.path, changes: request.changes, path: "ui/Tag.css", text: "border-radius: 6px;")
    #expect(await reader.cachedInsight(revised) == nil)
    let translate = InsightRequest(
        .translate, language: .english, repository: f.url.path, title: "Private title", changes: request.changes,
        path: "ui/Tag.css", text: "Translate me.")
    _ = try await reader.insight(translate, refresh: false) { prompt in
        #expect(!prompt.contains("Private title") && !prompt.contains("Tag.css"))
        #expect(prompt.contains("Translate me."))
        return #"{"summary":"Translate me."}"#
    }
}

@Test func disallowedInputsDoNotReachTheModel() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f)
    let working = try await reader.changes(Repository(path: f.url.path, slug: nil), .workingTree(f.url.path))
    let cases: [InsightRequest] = [
        .init(.review, repository: "demo", changes: working),
        .init(.explain, repository: "demo", changes: request.changes, path: "../outside"),
        .init(.explain, repository: "demo", path: ".env", text: "sensitive"),
        .init(.translate, repository: "demo", text: "-----BEGIN PRIVATE KEY-----"),
        .init(.translate, repository: "demo", text: "   "),
    ]
    for item in cases {
        await #expect(throws: ReaderError.self) {
            try await reader.insight(item, refresh: false) { _ in
                Issue.record("Disallowed input reached dsh.")
                return #"{"summary":"Unexpected"}"#
            }
        }
    }
}

@Test func reviewCanRequestOneBoundedReadWithinTheComparison() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f, files: 55)
    await #expect(throws: ReaderError.self) {
        try await reader.insight(request, refresh: true) { _ in #"{"read":["../../outside"]}"# }
    }
    let answer = try await reader.insight(request, refresh: true) { prompt in
        guard prompt.contains("plain text 49") else { return #"{"read":["zzz-49.txt"]}"# }
        return
            #"{"summary":"One more","notes":[{"path":"zzz-49.txt","tier":3,"evidence":"plain text 49","comment":"Plain file."}]}"#
    }
    #expect(answer.notes.first?.path == "zzz-49.txt")
    #expect(answer.partial && answer.sampledFiles < answer.totalFiles)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_DSH_LIVE"] == "1"))
func dshSyntheticReviewExplanationAndTranslation() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f)
    let start = Date()
    let result = try await reader.insight(request)
    print("Synthetic comparison", Date().timeIntervalSince(start), result.notes.map { ($0.path, $0.tier) })
    #expect(result.notes.contains { $0.path == "ui/Inbox.tsx" && $0.tier == 1 })
    #expect(result.notes.filter { $0.path == "ui/Tag.css" }.allSatisfy { $0.tier == 3 && $0.segments.isEmpty })
    #expect(result.notes.contains { $0.tier == 1 && $0.segments.contains { $0.line == 1 } })
    #expect(result.notes.contains { $0.path == "db/migrations/drop.sql" && $0.tier == 1 })
    let same = Reader(root: f.root.appendingPathComponent("cache"))
    #expect(await same.cachedInsight(request) == result)
    let explanation = try await reader.insight(
        .init(.explain, repository: f.url.path, changes: request.changes, path: "ui/Inbox.tsx"))
    #expect(explanation.summary.contains("setMessages"))
    let translation = try await reader.insight(
        .init(
            .translate, repository: f.url.path,
            text: "The request belongs to the previous account. Keep setMessages unchanged."))
    #expect(translation.summary.contains("setMessages"))
    for answer in [result, explanation, translation] {
        #expect(answer.summary.unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) })
        print("Synthetic dsh", answer.summary.prefix(180))
    }
}

@Test func highImpactCodeNearEndOfLargeComparisonMakesTheSample() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, before) = try await reviewFixture(f, files: 50)
    let base = try #require(before.changes?.base)
    try f.put("zzz/view.tsx", "sendAnalytics({ ...event, customerEmail })\n")
    try f.put("zzz/key.ts", "const header = 'Bearer abcdefghijklmnopqrstuvwxyz'\n")
    try f.commit("Add telemetry")
    let set = try await reader.changes(
        Repository(path: f.url.path, slug: nil), .revisions(base: base, head: "HEAD", mergeBase: false))
    let request = InsightRequest(.review, repository: f.url.path, changes: set)
    _ = try await reader.insight(request, refresh: false) { prompt in
        #expect(prompt.contains("customerEmail"))
        #expect(!prompt.contains("Bearer abcdefghijklmnopqrstuvwxyz"))
        #expect(prompt.utf8.count < 140_000)
        return sampleAnswer
    }
    await #expect(throws: ReaderError.self) {
        try await reader.insight(
            .init(.translate, repository: "demo", text: "Authorization: Bearer abcdefghijklmnopqrstuvwxyz"),
            refresh: false
        ) { _ in
            Issue.record("Possible credential reached the model.")
            return #"{"summary":"Unexpected"}"#
        }
    }
}

@Test func noTitleOrPRDetailsForSelectedCode() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let reader = Reader(root: f.root)
    let query = InsightRequest(
        .explain, repository: f.url.path, title: "unrelated issue description", path: "Badge.tsx",
        text: "const value = 9")
    _ = try await reader.insight(query, refresh: false) { prompt in
        #expect(!prompt.contains("unrelated issue description"))
        #expect(prompt.contains("Badge.tsx") && prompt.contains("const value = 9"))
        return #"{"summary":"Defines a constant."}"#
    }
}

@Test func concurrentRequestsShareOneCallAndCancelledAnswersNeverLand() async throws {
    actor Count {
        var value = 0
        func answer() async throws -> String {
            value += 1
            try await Task.sleep(for: .milliseconds(150))
            return #"{"summary":"Updated"}"#
        }
    }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let reader = Reader(root: root)
    let question = InsightRequest(.translate, repository: "demo", text: "Text")
    let count = Count()
    func fetch() -> Task<Insight, Error> {
        Task { try await reader.insight(question, refresh: false) { _ in try await count.answer() } }
    }
    let one = fetch()
    for _ in 0..<250 {
        if await count.value == 1 { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    one.cancel()
    _ = await one.result
    #expect(await reader.cachedInsight(question) == nil)
    let a = fetch()
    let b = fetch()
    _ = try await a.value
    _ = try await b.value
    #expect(await count.value == 2)
}

@Test func shiftedExcerptCannotIncludeUnscreenedText() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let source =
        String(repeating: "let n = 1\n", count: 4_200) + "\nauthorization.grant()\n"
        + String(repeating: "let m = 3\n", count: 210) + "\npassword = \"DemoCredential1234\"\n"
    try f.put("auth.swift", source)
    try f.commit("Exercise truncation")
    let reader = Reader(root: f.root)
    let set = try await reader.changes(Repository(path: f.url.path, slug: nil), .commit("HEAD"))
    for action: InsightRequest.Action in [.explain, .review] {
        let input = InsightRequest(action, repository: f.url.path, changes: set, path: "auth.swift")
        _ = try? await reader.insight(input, refresh: false) { payload in
            if payload.contains("DemoCredential") { Issue.record("Unchecked part of the patch was included.") }
            return #"{"summary":"Fixture"}"#
        }
    }
}

@Test func deletedFileDoesNotExposeAnUnrelatedReplacementDirectory() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("settings", "configuration\n")
    try f.commit("Create a file")
    try FileManager.default.removeItem(at: f.url.appendingPathComponent("settings"))
    try f.put("settings/.env", "INTERNAL_HOST=fixture.invalid\n")
    try f.commit("Switch to a directory")
    let reader = Reader(root: f.root)
    let set = try await reader.changes(Repository(path: f.url.path, slug: nil), .commit("HEAD"))
    let input = InsightRequest(.explain, repository: f.url.path, changes: set, path: "settings")
    let answer = try await reader.insight(input, refresh: false) { payload in
        #expect(!payload.contains("INTERNAL_HOST"))
        #expect(payload.contains("configuration"))
        return #"{"summary":"One deleted file."}"#
    }
    #expect(answer.summary == "One deleted file.")
}

@Test func gitHeadersAreNotEvidenceForAReviewNote() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f)
    for header in ["@@", "diff --git", "ui/Inbox.tsx", "index "] {
        let answer = sampleAnswer.replacingOccurrences(of: "setMessages(result)", with: header)
        await #expect(throws: ReaderError.self) {
            try await reader.insight(request, refresh: true) { _ in answer }
        }
    }
}

@Test func unexaminedFilesCannotReceiveTiersOrInvalidateSupportedNotes() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f, files: 52)
    let answer = try await reader.insight(request, refresh: true) { prompt in
        #expect(!prompt.contains("plain text 49"))
        return #"""
            {"summary":"Check account switching.","notes":[
            {"path":"ui/Inbox.tsx","tier":1,"evidence":"setMessages(result)","comment":"Check stale responses."},
            {"path":"zzz-49.txt","tier":3,"evidence":"","comment":"This file has no diff."}]}
            """#
    }
    #expect(answer.partial && answer.notes.map(\.path) == ["ui/Inbox.tsx"])
}

@Test func guideExplainsOnlySpecificVerifiedCode() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f)
    let answer = try await reader.insight(request, refresh: true) { prompt in
        #expect(prompt.contains("segments"))
        return #"""
            {"summary":"Check account isolation.","notes":[
            {"path":"ui/Inbox.tsx","tier":1,"comment":"A stale response can win.","evidence":"setMessages(result)","segments":[
            {"quote":"missing()","explanation":"The source does not contain this text."},
            {"quote":"setMessages(result)","side":"right","explanation":"After switching accounts, the first request can finish last and replace the second account's messages. Delay the first response to check which one is displayed."},
            {"quote":"setMessages","side":"right","explanation":"This would duplicate the explanation of the same operation."}]},
            {"path":"ui/Tag.css","tier":3,"comment":"Spacing.","evidence":"border-radius: 6px","segments":[
            {"quote":"6","explanation":"A small visual adjustment to a rounded corner."}]}]}
            """#
    }
    let segment = try #require(answer.notes.first?.segments.first)
    #expect(segment.side == .right && segment.line == 1 && segment.start == 0)
    #expect(segment.quote == "setMessages(result)")
    #expect(answer.notes.map { $0.segments.count } == [1, 0])
    #expect(await reader.cachedInsight(request) == answer)
}

@Test func guideSnapshotIncludesTranslationAndIsSpecificToBothSHAs() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, base) = try await reviewFixture(f)
    let set = try #require(base.changes)
    let pr = PullRequest(
        slug: "org/app", number: 1, title: "Session", author: "test", state: "OPEN",
        body: "Check the cache key.", draft: false, updated: .now, base: set.base, head: set.head, baseBranch: "main",
        headBranch: "topic", additions: 1, deletions: 1, changedFiles: 1, commentCount: 0)
    let request = InsightRequest(.review, repository: base.repository, title: pr.title, pull: pr, changes: set)
    let answer = try await reader.insight(request, refresh: false) { input in
        #expect(input.contains("translation") && input.contains("Check the cache key."))
        return sampleAnswer.replacingOccurrences(
            of: #""summary":"#, with: #""translation":"Check the key.","summary":"#)
    }
    #expect(answer.translation == "Check the key.")
    #expect(await reader.cachedInsight(request) == answer)
    for (before, after) in [(set.base, "newHead"), ("newBase", set.head)] {
        let changed = ChangeSet(
            base: before, head: after, changes: set.changes, warning: nil, directory: set.directory, working: false)
        let revision = InsightRequest(.review, repository: base.repository, title: pr.title, pull: pr, changes: changed)
        #expect(await reader.cachedInsight(revision) == nil)
    }
}

@Test func isolatedFormattingFaultsCannotMoveOrEraseAVerifiedReference() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f)
    let result = try await reader.insight(request, refresh: true) { _ in
        #"""
        {"summary":"Check the new call.","notes":[
        {"path":"ui/Tag.css","tier":2","evidence":"not in the patch","comment":"An unsubstantiated claim."},
        {"path":"ui/Inbox.tsx","tier":1,"evidence":"currentAccount","comment":"Check identity after work completes."}]}
        """#
    }
    #expect(result.notes.map(\.path) == ["ui/Inbox.tsx"])
    let anchor = try #require(result.notes.first?.segments.first)
    #expect(anchor.quote == "currentAccount" && anchor.side == .left && anchor.line == 1)
    #expect(anchor.explanation == "Check identity after work completes.")
}

@Test func evidenceMayContainAGitPrefixButTheCodeReferenceDoesNot() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let (reader, request) = try await reviewFixture(f)
    let result = try await reader.insight(request, refresh: true) { _ in
        sampleAnswer.replacingOccurrences(of: "setMessages(result)", with: "+setMessages(result)")
    }
    let mark = try #require(result.notes.first?.segments.first)
    #expect(mark.side == .right && mark.quote == "setMessages(result)" && mark.start == 0)
}

@Test func routinePullCanHaveASummaryAndTranslationWithoutInventedAnnotations() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("tag.css", "border-radius: 5px;\n")
    try f.commit("Before")
    try f.put("tag.css", "border-radius: 6px;\n")
    try f.commit("After")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let set = try await reader.changes(Repository(path: f.url.path, slug: nil), .commit("HEAD"))
    let pull = PullRequest(
        slug: "org/app", number: 9, title: "Round the tag", author: "test", state: "OPEN",
        body: "Align the tag with the toolbar.", draft: false, updated: .now, base: set.base, head: set.head,
        baseBranch: "main", headBranch: "topic", additions: 1, deletions: 1, changedFiles: 1, commentCount: 0)
    let request = InsightRequest(.review, repository: f.url.path, title: pull.title, pull: pull, changes: set)
    let complete = #"{"summary":"The tag radius increases by one pixel.","translation":"Align the tag.","notes":[]}"#
    for invalid in [
        complete.replacingOccurrences(of: "[]", with: "null"),
        complete.replacingOccurrences(of: "Align the tag.", with: ""),
        complete.replacingOccurrences(of: "The tag radius increases by one pixel.", with: pull.title),
        complete.replacingOccurrences(of: "The tag radius increases by one pixel.", with: "OK"),
        complete.replacingOccurrences(
            of: "[]", with: #"[{"path":"tag.css","tier":2,"comment":"Wrong.","evidence":"margin"}]"#),
    ] {
        await #expect(throws: ReaderError.self) {
            try await reader.insight(request, refresh: true) { _ in invalid }
        }
    }
    let result = try await reader.insight(request, refresh: false) { _ in complete }
    #expect(result.summary == "The tag radius increases by one pixel.")
    #expect(result.notes.isEmpty && result.translation == "Align the tag.")
    #expect(await reader.cachedInsight(request) == result)
}

@Test func signedMultilineEvidenceRequiresContiguousVerbatimChangedLines() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("check.ts", "if (ready) {\n  send()\n}\n")
    try f.commit("Before")
    try f.put("check.ts", "if (active) {\n  queue()\n  send()\n}\n")
    try f.commit("After")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let set = try await reader.changes(Repository(path: f.url.path, slug: nil), .commit("HEAD"))
    let request = InsightRequest(.review, repository: f.url.path, changes: set)
    let answer = #"""
        {"summary":"Queue before sending.","notes":[
        {"path":"check.ts","tier":2,"comment":"Ordering changed.","evidence":"+if (active) {\n+  queue()"}]}
        """#
    for invalid in [
        answer.replacingOccurrences(of: "  queue()", with: " queue()"),
        answer.replacingOccurrences(of: "  queue()", with: "  send()"),
        answer.replacingOccurrences(of: "+if (active) {", with: "-if (ready) {"),
    ] {
        await #expect(throws: ReaderError.self) {
            try await reader.insight(request, refresh: true) { _ in invalid }
        }
    }
    let result = try await reader.insight(request, refresh: false) { _ in answer }
    let mark = try #require(result.notes.first?.segments.first)
    #expect(mark.side == .right && mark.line == 1 && mark.endLine == 2)
    #expect(mark.quote == "if (active) {\n  queue()")
}

@Test func reviewOmitsSensitiveContextWhenAllExcerptsAreBlocked() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("route.ts", "const password = 'private-fixture-value'\nsubmit(false)\n")
    try f.put("config.ts", "configure()\n")
    try f.commit("Before")
    let base = try f.git("rev-parse", "HEAD")
    try f.put("route.ts", "const password = 'private-fixture-value'\nsubmit(true)\n")
    try f.put("config.ts", "const password = 'changed-fixture-value'\n")
    try f.commit("After")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let set = try await reader.changes(
        Repository(path: f.url.path, slug: nil), .revisions(base: base, head: "HEAD", mergeBase: false))
    let answer = try await reader.insight(.init(.review, repository: f.url.path, changes: set), refresh: true) {
        prompt in
        #expect(!prompt.contains("fixture-value") && !prompt.contains("config.ts"))
        #expect(prompt.contains("submit(true)"))
        return
            #"{"summary":"The route now submits eagerly.","notes":[{"path":"route.ts","tier":2,"comment":"Check repeat submissions.","evidence":"submit(true)"}]}"#
    }
    #expect(answer.partial && answer.sampledFiles == 1)
    #expect(answer.notes.first?.segments.first?.line == 2)
}
