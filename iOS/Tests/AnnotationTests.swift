import Foundation
import Testing

@testable import PocketCore

@Suite struct AnnotationTests {
    private func file(
        _ patch: String?, _ path: String = "new.swift", previous: String? = nil, added: Int = 1, removed: Int = 1,
        status: FileStatus = .modified
    ) -> ChangedFile {
        ChangedFile(
            path: path, previousPath: previous, sha: "abc", status: status, additions: added, deletions: removed,
            patch: patch)
    }

    private func note(
        _ id: String, _ line: Int? = nil, path: String? = "new.swift", left: Bool = false, start: Int? = nil,
        reply: String? = nil, stale: Bool = false
    ) -> ReviewComment {
        ReviewComment(
            id: id, author: "reader", avatar: nil, date: Date(timeIntervalSince1970: 1), body: id,
            path: path, line: line, startLine: start, isLeft: left, replyTo: reply, outdated: stale, url: nil)
    }

    private func read(_ files: [ChangedFile], _ comments: [ReviewComment] = []) throws -> Review {
        let project = try #require(Project("demo/project"))
        let pull = Pull(
            id: PullID(project: project, number: 1), title: "Change", body: "", author: "reader", avatar: nil,
            state: .open, updated: Date(timeIntervalSince1970: 1), base: "a", head: "b", baseBranch: "main",
            headBranch: "topic", additions: nil, deletions: nil, fileCount: files.count, commentCount: comments.count)
        return try Annotation.review(pull, files: files, comments: comments, warnings: ["Partial discussion"])
    }

    @Test func unifiedHunksKeepBothColumnsAndExactSource() throws {
        let patch =
            "@@ -1,3 +1,3 @@ fn\r\n one\r\n--- removed\r\n+++ added\r\n \r\n"
            + "@@ -17 +18 @@\n-\told\n\\ No newline at end of file\n+\u{301}👩‍💻🇺🇸\n\\ No newline at end of file\n"
        let review = try read([file(patch, added: 2, removed: 2)])
        let result = try #require(review.files.first)
        #expect(!result.incomplete)
        #expect(result.lines.map(\.id) == Array(0..<10))
        #expect(result.lines.map(\.old) == [nil, 1, 2, nil, 3, nil, 17, nil, nil, nil])
        #expect(result.lines.map(\.new) == [nil, 1, nil, 2, 3, nil, nil, nil, 18, nil])
        #expect(result.lines.first?.text == "@@ -1,3 +1,3 @@ fn")
        #expect(result.lines[2].text == "-- removed")
        #expect(result.lines[3].text == "++ added")
        #expect(result.lines[4].text.isEmpty)
        #expect(result.lines[6].text == "\told")
        #expect(result.lines[7].kind == .notice)
        #expect(result.lines[8].text == "\u{301}👩‍💻🇺🇸")
    }

    @Test func renamedFilesKeepTheirSidesRepliesAndMultilineEndpoints() throws {
        let patch = "@@ -4,2 +4,2 @@\n foo\n-before\n+after"
        let files = [
            file(patch, "other.swift"),
            file(patch, previous: "old.swift", status: .renamed),
        ]
        let comments = [
            note("reply2", reply: "reply1"), note("reply1", reply: "left"),
            note("left", 5, path: "old.swift", left: true),
            note("right", 5, start: 4), note("other", 5, path: "other.swift"),
            note("old context", 4, left: true), note("new context", 4),
            note("general", path: nil), note("whole"), note("obsolete", 5, stale: true),
            note("child", reply: "obsolete"), note("missing", 51), note("deleted", 5, path: "elsewhere.swift"),
        ]
        let review = try read(files, comments)
        #expect(review.files.map(\.file) == files)
        #expect(review.files[0].comments[3]?.map(\.id) == ["other"])
        let inline = review.files[1].comments
        #expect(inline[1]?.map(\.id) == ["old context", "new context"])
        #expect(inline[2]?.map(\.id) == ["left", "reply1", "reply2"])
        #expect(inline[3]?.map(\.id) == ["right"])
        #expect(inline[3]?.first?.startLine == 4)
        #expect(inline[-1]?.map(\.id) == ["whole"])
        #expect(review.discussion.map(\.id) == ["general", "obsolete", "child", "missing", "deleted"])
        #expect(review.warnings == ["Partial discussion"])
    }

    @Test func gitPathsAreComparedByBytesAndHunkSeparatorsDoNotCombineWithSource() throws {
        let before = "caf\u{E9}.swift"
        let other = "cafe\u{301}.swift"
        let patch = "@@ -1 +1 @@ \u{301}scope\n-before\n+after"
        let review = try read(
            [file(patch, before), file(patch, other)],
            [
                note("first", 1, path: before), note("second", 1, path: other),
            ])
        #expect(review.files[0].lines.count == 3)
        #expect(review.files[0].comments[2]?.first?.id == "first")
        #expect(review.files[1].comments[2]?.first?.id == "second")
        let single = try read([file("@@ -1 +1 @@\n-before\n+after", before)], [note("absent", 1, path: other)])
        #expect(single.discussion.map(\.id) == ["absent"])
    }

    @Test func zeroLengthAndMissingPatchesDoNotInventCoordinates() throws {
        let files = [
            file("@@ -0,0 +1,2 @@\n+a\n+b", "add", added: 2, removed: 0, status: .added),
            file("@@ -1 +0,0 @@\n-c", "del", added: 0, status: .removed),
            file(nil, "moved", previous: "from", added: 0, removed: 0, status: .renamed),
            file(nil, "binary", added: 0, removed: 0),
            file("", "empty"),
        ]
        let review = try read(
            files,
            [
                note("add", 1, path: "add"), note("wrong add", 1, path: "add", left: true),
                note("wrong del", 1, path: "del"), note("del", 1, path: "del", left: true),
                note("moved", 1, path: "from"), note("binary", 1, path: "binary"),
            ])
        #expect(review.files.map(\.incomplete) == [false, false, false, true, true])
        #expect(review.files[0].comments[1]?.first?.id == "add")
        #expect(review.files[1].comments[1]?.first?.id == "del")
        #expect(review.discussion.map(\.id) == ["wrong add", "wrong del", "moved", "binary"])
    }

    @Test func malformedOrTruncatedHunksLeaveUncertainThreadsInDiscussion() throws {
        for patch in [
            "@@ -1 +1,2 @@\n-a\n+b", "@@ -1 +1 @@\n-a\n+b\n+extra",
            "@@ -1 +1 @@\n-a\n+b\n@@ -1 +1 @@\n-z\n+w",
            "@@ -1 +1 @@\n-a\n+b\n@@ -\(Int.max) +2 @@\n-x\n+y",
            "@@ -1 +1 @@\n-a\n+b\n@@ -8,bad +2 @@\n-z\n+w",
        ] {
            let review = try read([file(patch)], [note("visible", 1), note("outside", 2)])
            #expect(review.files[0].incomplete)
            #expect(review.files[0].comments[2]?.first?.id == "visible")
            #expect(review.discussion.map(\.id) == ["outside"])
        }
        let fewer = try read([file("@@ -1 +1 @@\n-a\n+b", added: 2)])
        #expect(fewer.files[0].incomplete)
    }

    @Test func missingOrCyclicReplyParentsDoNotLoseOrDuplicateComments() throws {
        let comments = [
            note("a", 1, reply: "b"), note("b", 1, reply: "a"), note("orphan", reply: "absent"),
            note("duplicate", 1), note("duplicate", 1), note("ambiguous", reply: "duplicate"),
        ]
        let review = try read([file("@@ -1 +1 @@\n-a\n+b")], comments)
        let inline = review.files.flatMap { $0.comments.values.flatMap { $0 } }
        #expect((inline + review.discussion).map(\.id).sorted() == comments.map(\.id).sorted())
        #expect(review.discussion.contains { $0.id == "orphan" })
        #expect(review.discussion.contains { $0.id == "ambiguous" })
    }

    @Test func extremeSourceDoesNotCrowdOutLaterFilesOrLoseThreads() throws {
        let huge = "@@ -0,0 +1 @@\n+" + String(repeating: "0123456789", count: 100_000)
        let files = [
            file(huge, "min.js", removed: 0), file("@@ -5 +5 @@\n-a\n+b"),
        ]
        let review = try read(files, [note("omitted", 1, path: "min.js"), note("next", 5)])
        #expect(review.files[0].incomplete)
        #expect(review.discussion.map(\.id) == ["omitted"])
        #expect(review.files[1].comments[2]?.first?.id == "next")
    }

    @Test func cancellationStopsTheWholeReview() async throws {
        let work = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try read([])
        }
        await #expect(throws: CancellationError.self) { try await work.value }
    }

    @Test func aReusedNameDoesNotRouteThreadsToItsFormerOwner() throws {
        let patch = "@@ -1 +1 @@\n-a\n+b"
        let files = [
            file(patch, previous: "old.swift", status: .renamed),
            file(patch, "old.swift"),
            file(patch, "copy.swift", previous: "unrelated.swift", status: .copied),
        ]
        let review = try read(
            files,
            [
                note("new owner", 1, path: "old.swift"), note("absent", 1, path: "unrelated.swift"),
            ])
        #expect(review.files[0].comments.isEmpty)
        #expect(review.files[1].comments[2]?.first?.id == "new owner")
        #expect(review.discussion.map(\.id) == ["absent"])
    }

    @Test func malformedSignsDoNotFabricateALine() throws {
        let source = "@@ -1 ++1 @@\n-old\n+wrong"
        let review = try read([file(source)], [note("no evidence", 1)])
        #expect(review.files[0].incomplete)
        #expect(review.discussion.map(\.id) == ["no evidence"])
    }
}
