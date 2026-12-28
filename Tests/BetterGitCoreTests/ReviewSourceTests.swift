import Foundation
import Testing

@testable import BetterGitCore

private func sourceRequest(_ fixture: Fixture, working: Bool = false) async throws -> InsightRequest {
    let reader = Reader(root: fixture.root.appendingPathComponent("cache"))
    let project = Repository(path: fixture.url.path, slug: nil)
    let set = try await reader.changes(project, working ? .workingTree(project.path) : .commit("HEAD"))
    return InsightRequest(.review, repository: project.path, title: "Switch accounts", changes: set)
}

@Test func reviewSourceReadsPinnedObjectsAndAnchorsBothSidesOfARename() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let prefix = String(repeating: "shared context to preserve rename detection\r\n", count: 6)
    try f.put("old.swift", prefix + "delay(30)\r\nfinish()\r\n")
    try f.commit("Before")
    try f.git("mv", "old.swift", "new name.swift")
    let path = "new name.swift"
    try f.put(path, prefix + "let target = \"🎯\"; delay(300)\r\nfinishNow()\r\n")
    try f.commit("After")
    let source = try await ReviewSource(sourceRequest(f))
    try f.put(path, "not part of the review")
    let manifest = try await source.files()
    #expect(manifest.contains("Simplified Chinese"))
    #expect(manifest.contains("old.swift") && manifest.contains(path))
    #expect(!manifest.contains(f.root.path))
    let diff = try await source.diff(path: path, offset: 0)
    #expect(diff.contains("-delay(30)") && diff.contains("+let target"))
    #expect(!diff.contains("not part of the review"))
    let left = try await source.context(path: path, side: .left, line: 7, radius: 0)
    #expect(left.contains("delay(30)") && !left.contains("finish()"))
    let right = try await source.context(path: path, side: .right, line: 7, radius: 1)
    #expect(right.contains("delay(300)") && right.contains("finishNow()"))
    let number = try await source.anchor(path: path, side: .right, line: 7, quote: "300", explanation: "Longer wait.")
    #expect(number.start == "let target = \"🎯\"; delay(".utf16.count)
    let old = try await source.anchor(path: path, side: .left, line: 7, quote: "30", explanation: "Prior wait.")
    #expect(old.line == 7 && old.side == .left)
    let block = try await source.anchor(
        path: path, side: .right, line: 7, quote: "delay(300)\nfinishNow()", explanation: "New sequence.")
    #expect(block.line == 7 && block.endLine == 8)
    for (line, text) in [(7, "30"), (6, "shared"), (8, "300"), (7, "delay(300)\nfinish()"), (Int.max, "300")] {
        await #expect(throws: ReaderError.self) {
            try await source.anchor(path: path, side: .right, line: line, quote: text, explanation: "Wrong location.")
        }
    }
}

@Test func reviewSourceRejectsUnsafeOrUncommittedReads() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("unchanged", "not in scope\n")
    try f.put("removed", "gone\n")
    try f.commit("Before")
    try f.git("rm", "-q", "removed")
    try f.put("added", "delay(2) + delay(2)\n")
    try f.put(".env.local", "development\n")
    try f.put("binary", "abc\0def")
    try f.put("split", "let api_key =\n    \"long-fixture-value\"\n")
    try f.put("config", "password = \"credential-fixture\"\n")
    try f.commit("After")
    let source = try await ReviewSource(sourceRequest(f))
    let manifest = try await source.files()
    #expect(!manifest.contains(".env.local") && !manifest.contains("binary"))
    for path in [
        ".env.local", "unchanged", "binary", "config", "split", "../added", ":(glob)*", "added\0", "/etc/hosts",
    ] {
        await #expect(throws: ReaderError.self) { try await source.diff(path: path, offset: 0) }
        await #expect(throws: ReaderError.self) {
            try await source.context(path: path, side: .right, line: 1, radius: 0)
        }
    }
    await #expect(throws: ReaderError.self) {
        try await source.anchor(path: "added", side: .right, line: 1, quote: "2", explanation: "Ambiguous.")
    }
    for (path, side) in [("added", Side.left), ("removed", .right)] {
        await #expect(throws: ReaderError.self) {
            try await source.context(path: path, side: side, line: 1, radius: 0)
        }
    }
    try f.put("added", "local edit\n")
    let working = try await ReviewSource(sourceRequest(f, working: true))
    await #expect(throws: ReaderError.self) { try await working.files() }
    await #expect(throws: ReaderError.self) { try await working.diff(path: "added", offset: 0) }
}

@Test func reviewSourcePagesBeyondTheInitialExcerptAndBoundsArguments() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let lines = (1...4000).map { "performStep(number: \($0))" }
    try f.put("steps", lines.joined(separator: "\n"))
    try f.commit("Large root change")
    let source = try await ReviewSource(sourceRequest(f))
    let first = try await source.diff(path: "steps", offset: 0)
    #expect(first.utf8.count < 40_000 && first.contains("next offset"))
    #expect(!first.contains("number: 3999"))
    let last = try await source.diff(path: "steps", offset: 3998)
    #expect(last.contains("number: 3999"))
    let late = try await source.anchor(
        path: "steps", side: .right, line: 3999, quote: "3999", explanation: "Late change.")
    #expect(late.line == 3999)
    for bound in [-1, Int.max] {
        await #expect(throws: ReaderError.self) { try await source.diff(path: "steps", offset: bound) }
        await #expect(throws: ReaderError.self) {
            try await source.context(path: "steps", side: .right, line: bound, radius: 0)
        }
        await #expect(throws: ReaderError.self) {
            try await source.context(path: "steps", side: .right, line: 1, radius: bound)
        }
    }
}

@Test func reviewSourceIsolatesFilesWhenThePathBecomesADirectory() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("settings", "prior configuration\n")
    try f.commit("Before")
    try f.git("rm", "-q", "settings")
    try f.put("settings/.env.local", "do not include this text\n")
    try f.commit("After")
    let source = try await ReviewSource(sourceRequest(f))
    let patch = try await source.diff(path: "settings", offset: 0)
    #expect(patch.contains("prior configuration"))
    #expect(!patch.contains("do not include"))
    await #expect(throws: ReaderError.self) {
        try await source.context(path: "settings/.env.local", side: .right, line: 1, radius: 1)
    }
}
