import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@Test @MainActor func reviewIconsKeepOpenSilhouettesAtSidebarSize() throws {
    for mark in Tier.allCases.map(ReaderMark.bell) + [.change(.added), .change(.deleted), .change(.modified)] {
        let ctx = try #require(
            CGContext(
                data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        mark.draw(in: CGRect(x: 0, y: 0, width: 32, height: 32), ctx)
        let opacity = UnsafeBufferPointer(
            start: try #require(ctx.data).assumingMemoryBound(to: UInt8.self), count: 4096)
        let coverage = Double(stride(from: 3, to: 4096, by: 4).reduce(0) { $0 + Int(opacity[$1]) }) / (1024 * 255)
        #expect(coverage > 0.06 && coverage < 0.34, "Unexpected coverage for \(mark): \(coverage)")
    }
}

private func reviewSnippet(_ side: Side, _ quote: String) -> ReviewSegment {
    .init(
        side: side, line: 49, endLine: 49, start: 6, end: 7, quote: quote,
        explanation: "This changes how pending requests complete.")
}

@Test @MainActor func inlineNotesAreAnchoredIndependentlyFromDiscussionAndSurviveReflow() throws {
    let diff = Diff(patch: "@@ -48,3 +48,3 @@\n begin()\n-delay(5)\n+delay(0)\n end()\n", path: "timer.swift")
    let block = Block(path: "timer.swift", owner: "owner", content: .ready(diff))
    let before = reviewSnippet(.left, "5")
    let after = reviewSnippet(.right, "0")
    block.annotate(.init(path: block.path, tier: 1, comment: "Timer", segments: [before, after]))
    block.attach([
        ReviewThread(
            id: "thread", path: block.path, side: .right, line: 49, startLine: nil, originalLine: 49, outdated: false,
            resolved: false, hunk: "", comments: [])
    ])
    let metrics = Metrics(style: Style(), width: 760)
    let layout = try #require(block.layout(metrics))
    #expect(
        layout.rows == [.hunk(0), .line(0), .line(1), .annotation(0), .line(2), .annotation(1), .thread(0), .line(3)])
    #expect(block.openThreads == 1)
    let split = try #require(block.layout(Metrics(style: Style(isSplit: true), width: 820)))
    #expect(
        split.rows == [.hunk(0), .pair(0, 0), .pair(1, 2), .annotation(0), .annotation(1), .thread(0), .pair(3, 3)])
    #expect(split.row(of: 2) == 2)
    block.foldAnnotation(after, folded: true)
    let compact = try #require(block.layout(metrics))
    #expect(compact.height(of: 5) < layout.height(of: 5))
    block.annotate(nil)
    #expect(block.layout(metrics)?.rows == [.hunk(0), .line(0), .line(1), .line(2), .thread(0), .line(3)])
    block.annotate(.init(path: block.path, tier: 2, comment: "Timer", segments: [after]))
    #expect(block.annotations.count == 1)
    block.show(.ready(Diff(patch: "@@ -49 +49 @@\n-delay(5)\n+delay(9)\n", path: "timer.swift")))
    #expect(block.annotations.isEmpty)
}
