import Foundation
import Testing

@testable import BetterGitCore

private let timingPatch = """
    diff --git a/run.swift b/run.swift
    --- a/run.swift
    +++ b/run.swift
    @@ -3,3 +5,4 @@ func refresh()
     begin()
    -\told.delay(1)
    +\tlet mark = "🎯"; delay(10, 0)
    +\tfinish()
     end()
    @@ -19 +29 @@
    -finish()
    +delay(0)
    """

private func anchor(
    _ quote: String, side: Side? = nil, line: Int? = nil, within: String? = nil, visible: String = timingPatch,
    patch: String = timingPatch
) -> ReviewSegment? {
    ReviewSegment.resolve(
        quote: quote, explanation: "The delay affects cancellation.", in: patch, visible: visible,
        side: side, line: line, within: within)
}

@Test func segmentResolvesExactNumericTokenInUTF16() throws {
    #expect(anchor("0") == nil)
    let found = try #require(anchor("0", line: 6))
    #expect(found.side == .right)
    #expect(found.line == 6 && found.endLine == 6)
    #expect(found.start == "\tlet mark = \"🎯\"; delay(10, ".utf16.count)
    #expect(found.end == found.start + 1)
    #expect(found.quote == "0")
    #expect(found.explanation == "The delay affects cancellation.")
    #expect(anchor("0", within: "10, 0") == found)
    #expect(anchor("0", line: 29)?.start == 6)
    #expect(anchor("1", side: .right) == nil)
    #expect(anchor("1")?.side == .left)
    #expect(anchor("1")?.line == 4)
    #expect(anchor("1", line: 3) == nil)
}

@Test func segmentKeepsSplitSidesAndContiguousSourceLines() throws {
    let quote = "delay(10, 0)\n\tfinish()\nend"
    let found = try #require(anchor(quote))
    #expect(found.line == 6 && found.endLine == 8)
    #expect(found.start == "\tlet mark = \"🎯\"; ".utf16.count)
    #expect(found.end == 3)
    #expect(anchor("begin()\n\told.delay(1)")?.side == .left)
    #expect(anchor("finish()") == nil)
    #expect(anchor("finish()", side: .left)?.line == 19)
    #expect(anchor("end()\ndelay(0)") == nil)
    #expect(anchor("old.delay(1)\n\tlet mark") == nil)
    #expect(anchor("end()") == nil)
    #expect(anchor("refresh()") == nil)
    #expect(anchor("run.swift") == nil)
    #expect(anchor("") == nil)
    #expect(anchor("  ") == nil)
}

@Test func segmentChecksExactBytesInsideModelExcerpt() {
    let excerpt = "+\tfinish()\n end()"
    #expect(anchor("finish()", visible: excerpt)?.line == 7)
    #expect(anchor("finish()", side: .left, visible: excerpt) == nil)
    #expect(anchor("0", line: 6, visible: excerpt) == nil)
    #expect(anchor("finish()", visible: "+\tfinish(") == nil)
    #expect(anchor("finish()", visible: "+\tfinish()\n invented") == nil)
    #expect(anchor("delay(0)", visible: "+delay(0)")?.line == 29)
    #expect(anchor("1", visible: "-\told.delay(1)")?.line == 4)
}

@Test func segmentDisambiguatesSameLineAndRejectsOverlaps() {
    let patch = "@@ -0,0 +1 @@\n+let value = retry(0) ?? timeout(0)"
    #expect(anchor("0", visible: patch, patch: patch) == nil)
    #expect(anchor("0", within: "timeout(0)", visible: patch, patch: patch)?.start == 32)
    #expect(anchor("0", within: "other(0)", visible: patch, patch: patch) == nil)
    let overlap = "@@ -0,0 +1 @@\n+aaaa"
    #expect(anchor("aaa", visible: overlap, patch: overlap) == nil)
}

@Test func segmentHonorsHunkCountsAndNewlineMarkers() {
    let patch = "@@ -3 +4 @@\r\n-old\r\n\\ No newline at end of file\r\n+new\r\n+extra\r\n"
    #expect(anchor("new", visible: patch, patch: patch)?.line == 4)
    #expect(anchor("old", visible: patch, patch: patch)?.line == 3)
    #expect(anchor("extra", visible: patch, patch: patch) == nil)
    #expect(anchor("newline", visible: patch, patch: patch) == nil)
}

@Test func segmentNumericLiteralMustBeComplete() {
    let patch = "@@ -0,0 +1 @@\n+let limit = 123.45, penalty = 7_000, budget = 100"
    #expect(anchor("23.4", visible: patch, patch: patch) == nil)
    #expect(anchor("123.45", visible: patch, patch: patch)?.start == 12)
    #expect(anchor("45", visible: patch, patch: patch) == nil)
    #expect(anchor("000", visible: patch, patch: patch) == nil)
    #expect(anchor("10", visible: "+let limit = 123.45, penalty = 7_000, budget = 10", patch: patch) == nil)
}

@Test func segmentDoesNotConflateRepeatedVisibleWindows() {
    let patch = "@@ -0,0 +1,2 @@\n+wait(0)\n+wait(0)"
    #expect(anchor("0", line: 1, visible: "+wait(0)", patch: patch) == nil)
    #expect(anchor("0", line: 2, visible: patch, patch: patch)?.line == 2)
    #expect(anchor("0", within: "wait(0)", visible: "it(0)\n+wait", patch: patch) == nil)
}
