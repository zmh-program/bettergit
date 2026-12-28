import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@Test func patchCoordinates() {
    let text = """
        diff --git a/app.swift b/app.swift
        --- a/app.swift
        +++ b/app.swift
        @@ -4,3 +4,4 @@
         func run() {
        -    let text = "before"
        +    let text = "after"
        +    print(text)
         }
        @@ -20 +21 @@
        -old
        \\ No newline at end of file
        +new
        \\ No newline at end of file
        """
    let diff = Diff(patch: text, path: "app.swift")
    #expect(diff.lines.map(\.old) == [4, 5, 0, 0, 6, 20, 0])
    #expect(diff.lines.map(\.new) == [4, 0, 5, 6, 7, 0, 21])
    #expect(diff.lines[1].marks == [16..<22])
    #expect(diff.lines[2].marks == [16..<21])
    #expect(diff.edits == [1..<4, 5..<7])
    #expect(diff.hunks == [0, 5])
}

@Test func noContextAndCRLF() {
    let diff = Diff(patch: "@@ -0,0 +1,2 @@\n+alpha\r\n+beta\r\n", path: "file")
    #expect(diff.lines.map(\.text) == ["alpha", "beta"])
    #expect(diff.lines.map(\.new) == [1, 2])
    #expect(diff.lines.map(\.old) == [0, 0])
    #expect(Diff(file: "", path: "empty").lines.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_BENCH"] == "1"))
func realPatchesAndReviewAnchors() async throws {
    let reader = Reader()
    let repo = try #require(
        await reader.discover().first { $0.name == ProcessInfo.processInfo.environment["BETTERGIT_TEST_PROJECT"] })
    let pulls = await reader.cachedPulls(repo)
    for number in [63, 75, 248] {
        let pr = try #require(pulls.first { $0.number == number })
        let set = try await reader.changes(repo, .pull(pr))
        let threads = await reader.cachedDiscussion(pr)?.threads ?? []
        let combined = try await LocalGit.patches(set, context: 10000)
        var anchors = 0
        var times = [Double]()
        var lines = 0
        var skipped = 0
        for file in set.changes where !file.binary {
            let start = DispatchTime.now().uptimeNanoseconds
            let document = try await LocalGit.patch(set, file, context: 10000)
            let patch = await Diff.read(patch: document.text, path: file.path, isTruncated: document.truncated)
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            let identical = combined[file.path]?.text == document.text
            #expect(identical, "Batch mismatch: \(file.path)")
            if patch.isTruncated {
                skipped += 1
                continue
            }
            lines += patch.lines.count
            #expect(patch.lines.lazy.filter { $0.kind == .added }.count == file.additions)
            #expect(patch.lines.lazy.filter { $0.kind == .removed }.count == file.deletions)
            for thread in threads where thread.path == file.path && !thread.outdated {
                let number = try #require(thread.line)
                let anchor = patch.lines.first { (thread.side == .left ? $0.old : $0.new) == number }
                #expect(anchor != nil)
                let blob = try await reader.file(set, file, side: thread.side)
                let full = await Diff.read(file: blob.text, path: file.path)
                #expect(full.lines[number - 1].text == anchor?.text)
                anchors += 1
            }
        }
        if number == 248 { #expect(anchors == 1) }
        times.sort()
        print(
            "PATCH", number, times.count, lines, skipped, anchors, "p50", times[times.count / 2], "p95",
            times[Int(Double(times.count - 1) * 0.95)])
    }
}

@Test func splitLayoutPreservesBothReviewSides() {
    let diff = Diff(patch: "@@ -1,2 +1,3 @@\n-old\n+new\n+extra\n context\n", path: "example.ts")
    let rows = Layout.rows(diff, isSplit: true, revealed: [], threads: [0: [1], 1: [2], 2: [3]])
    #expect(rows == [.pair(0, 1), .thread(1), .thread(2), .pair(nil, 2), .thread(3), .pair(3, 3)])
}

@Test func foldedContextKeepsCommentVisible() {
    let body = (1...50).map { " line \($0)" }.joined(separator: "\n")
    let diff = Diff(patch: "@@ -1,50 +1,51 @@\n" + body + "\n+last\n", path: "example.ts")
    let rows = Layout.rows(diff, isSplit: false, revealed: [], threads: [10: [0]])
    #expect(rows.contains(.thread(0)))
    #expect(rows.contains(.line(10)))
    #expect(rows.contains(.line(50)))
    #expect(rows.count < 30)
}

@Test func copyAndSearchRespectTheReadSideAndUTF16() async {
    let diff = Diff(patch: "@@ -1,2 +1,2 @@\n-old\n+new\n 🌱 line\n", path: "file.swift")
    let range = Selection.Caret(line: 0, offset: 0)..<Selection.Caret(line: 2, offset: 7)
    let left = Selection(block: "file.swift", side: .left, anchor: range, head: range)
    let right = Selection(block: "file.swift", side: .right, anchor: range, head: range)
    #expect(left.text(in: diff) == "old\n🌱 line")
    #expect(right.text(in: diff) == "new\n🌱 line")
    let search = await Search.run("LINE", in: [("file.swift", diff)])
    #expect(search.results.count == 1)
    #expect(search.results.first?.range == 3..<7)
    #expect(search.results.first?.line == 2)
}

@Test func copiedCodeCanSayWhereItIs() {
    let patch = "@@ -10,4 +10,5 @@\n keep\n-old\n+new\n+more\n last\n tail\n"
    let diff = Diff(patch: patch, path: "Sources/file.swift")
    func selection(_ lines: ClosedRange<Int>, _ side: Side? = nil) -> Selection {
        let range =
            Selection.Caret(line: lines.lowerBound, offset: 0)..<Selection.Caret(line: lines.upperBound, offset: 99)
        return Selection(block: "file", side: side, anchor: range, head: range)
    }
    // Lines are counted in the file as it is now. Code that was removed is counted in the file as it was.
    #expect(selection(0...4).location(in: diff, path: "Sources/file.swift") == "Sources/file.swift:10-13")
    #expect(selection(2...2).location(in: diff, path: "Sources/file.swift") == "Sources/file.swift:11")
    #expect(selection(1...1).location(in: diff, path: "Sources/file.swift") == "Sources/file.swift:11")
    #expect(selection(0...4, .left).location(in: diff, path: "Sources/file.swift") == "Sources/file.swift:10-12")
    #expect(
        selection(2...3).quote(in: diff, path: "Sources/file.swift")
            == "Sources/file.swift:11-12\n```swift\nnew\nmore\n```")
    #expect(selection(2...2).quote(in: diff, path: "notes").hasPrefix("notes:11\n```\nnew"))
}

@Test @MainActor func worktreeObservationStopsWithPage() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var count = 0
    var watcher: Watcher? = Watcher(folder.resolvingSymlinksInPath().path) { count += 1 }
    let file = folder.appendingPathComponent("entry")
    try Data("initial".utf8).write(to: file)
    let deadline = ContinuousClock.now + .seconds(5)
    while count == 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
    #expect(watcher != nil)
    #expect(count > 0)
    watcher = nil
    let previous = count
    try Data("after closing".utf8).write(to: file)
    try await Task.sleep(for: .milliseconds(700))
    #expect(count == previous)
}
