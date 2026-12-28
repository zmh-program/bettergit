import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@MainActor private func selectionReader(split: Bool = false) async throws -> CodeScrollView {
    let scroll = CodeScrollView()
    scroll.frame = NSRect(x: 0, y: 0, width: 880, height: 480)
    scroll.tile()
    let canvas = scroll.canvas
    canvas.fit(scroll.contentSize.width)
    canvas.apply(Style(isSplit: split), sieve: Sieve())
    let fixture = Fixture(patch: { _ in
        "@@ -0,0 +1,500 @@\n" + (1...500).map { "+line \($0) with text\n" }.joined()
    })
    canvas.present(try await book([.commit(1)], fixture))
    try await reach { canvas.blocks.last?.diff?.lines.count == 500 }
    canvas.relayout(keeping: .init())
    canvas.scroll(toY: canvas.tops[1] + 2200)
    return scroll
}

@MainActor private func mouse(
    _ type: NSEvent.EventType, in canvas: Canvas, y: CGFloat, x: CGFloat = 135, clicks: Int = 1
) throws {
    let location = canvas.convert(NSPoint(x: x, y: canvas.visible.minY + y), to: nil)
    let event = try #require(
        NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 1, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1))
    switch type {
    case .leftMouseDown: canvas.mouseDown(with: event)
    case .leftMouseDragged: canvas.mouseDragged(with: event)
    case .leftMouseUp: canvas.mouseUp(with: event)
    default: Issue.record("Unexpected mouse event")
    }
}

@Test @MainActor func draggingFollowsWheelWhilePointerIsStillAndStopsOnRelease() async throws {
    let scroll = try await selectionReader()
    defer { scroll.canvas.present(nil) }
    let canvas = scroll.canvas
    try mouse(.leftMouseDown, in: canvas, y: 130)
    let anchor = try #require(canvas.selection?.anchor.lowerBound)
    try mouse(.leftMouseDragged, in: canvas, y: 218)
    let head = try #require(canvas.selection?.head.lowerBound)
    #expect(head.line == anchor.line + 4)
    let origin = canvas.visible.minY
    scroll.contentView.scroll(to: NSPoint(x: 0, y: origin + canvas.metrics.lineHeight * 12))
    #expect(canvas.selection?.head.lowerBound.line == anchor.line + 16)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: origin - canvas.metrics.lineHeight * 10))
    #expect(canvas.selection?.head.lowerBound.line == anchor.line - 6)
    #expect(canvas.selection?.anchor.lowerBound == anchor)
    let beforeRelease = canvas.visible
    try mouse(.leftMouseUp, in: canvas, y: 218)
    #expect(canvas.visible == beforeRelease)
    canvas.scroll(toY: origin)
    #expect(canvas.selection?.head.lowerBound.line == anchor.line - 6)
}

@Test @MainActor func selectionScrollAcceleratesNearEachEdgeAndStopsInTheMiddle() async throws {
    let scroll = try await selectionReader()
    defer { scroll.canvas.present(nil) }
    let canvas = scroll.canvas
    let height = canvas.visible.height
    let start = canvas.visible.minY
    try mouse(.leftMouseDown, in: canvas, y: 170)
    let anchor = try #require(canvas.selection?.anchor)
    try mouse(.leftMouseDragged, in: canvas, y: height / 2)
    #expect(!canvas.advanceSelection(by: 1 / 60))
    #expect(canvas.visible.minY == start)

    func move(_ y: CGFloat, frames: Int = 30, hz: Double = 60) throws -> CGFloat {
        try mouse(.leftMouseDragged, in: canvas, y: y)
        let before = canvas.visible.minY
        for _ in 0..<frames { _ = canvas.advanceSelection(by: 1 / hz) }
        return canvas.visible.minY - before
    }
    let near = try move(height - 28)
    let far = try move(height + 70)
    #expect(near > 0 && far > near * 2 && far <= height * 1.5)
    let down = try #require(canvas.selection?.head)
    #expect(down.lowerBound.line > anchor.lowerBound.line)
    #expect(try move(height / 2) == 0)
    let up = try move(-70, frames: 60, hz: 120)
    #expect(abs(up + far) <= 1)
    #expect(try move(Metrics.header + 20) < 0)
    #expect(canvas.selection?.anchor == anchor)
    #expect(try #require(canvas.selection?.head.lowerBound.line) < anchor.lowerBound.line)

    try mouse(.leftMouseUp, in: canvas, y: -70)
    let released = canvas.visible
    #expect(!canvas.advanceSelection(by: 1 / 60))
    #expect(canvas.visible == released)
}

@Test @MainActor func selectionScrollHonorsFileEndsSplitSideAndCancellation() async throws {
    let scroll = try await selectionReader(split: true)
    defer { scroll.canvas.present(nil) }
    let canvas = scroll.canvas
    try mouse(.leftMouseDown, in: canvas, y: 162, x: 555, clicks: 3)
    try mouse(.leftMouseDragged, in: canvas, y: 680)
    for _ in 0..<600 { _ = canvas.advanceSelection(by: 1 / 60) }
    #expect(!canvas.advanceSelection(by: 1 / 60))
    #expect(canvas.selection?.side == .right)
    #expect(canvas.selection?.head.upperBound.line == 499)
    #expect(canvas.selection?.head.upperBound.offset == "line 500 with text".utf16.count)
    try mouse(.leftMouseDragged, in: canvas, y: -20)
    for _ in 0..<600 { _ = canvas.advanceSelection(by: 1 / 60) }
    #expect(!canvas.advanceSelection(by: 1 / 60))
    #expect(canvas.selection?.head.lowerBound == .init(line: 0, offset: 0))
    #expect(canvas.visible.minY == canvas.tops[1])
    try mouse(.leftMouseDragged, in: canvas, y: 550)
    canvas.cancelOperation(nil)
    #expect(!canvas.advanceSelection(by: 1 / 60))
    try mouse(.leftMouseDown, in: canvas, y: 162, x: 555)
    try mouse(.leftMouseDragged, in: canvas, y: 550)
    canvas.present(nil)
    #expect(!canvas.advanceSelection(by: 1 / 60))
    #expect(canvas.selection == nil)
}

@Test @MainActor func selectionScrollTracksPressBeforeMotionAndLeavesNoDeferredScroll() async throws {
    let scroll = try await selectionReader()
    defer { scroll.canvas.present(nil) }
    let canvas = scroll.canvas
    canvas.turnPage(1)
    try mouse(.leftMouseDown, in: canvas, y: 194)
    let anchor = try #require(canvas.selection?.anchor.lowerBound)
    #expect(!canvas.isGliding)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: canvas.visible.minY + 220))
    #expect(canvas.selection?.head.lowerBound.line == anchor.line + 10)
    try mouse(.leftMouseDragged, in: canvas, y: 3)
    guard case .text(_, _, let firstVisible, _) = canvas.hit(NSPoint(x: 135, y: canvas.visible.minY + Metrics.header))
    else {
        Issue.record("Expected visible text under the pinned header")
        return
    }
    #expect(canvas.selection?.head.lowerBound.line == firstVisible.line)
    let beforeRelease = canvas.visible
    try mouse(.leftMouseUp, in: canvas, y: 3)
    #expect(!canvas.glide(by: 1 / 60))
    #expect(!canvas.advanceSelection(by: 1 / 60))
    #expect(canvas.visible == beforeRelease)
}

@Test @MainActor func selectionScrollKeepsMovingAtTheInnerEdgeOnHighRefreshDisplays() async throws {
    let scroll = try await selectionReader()
    defer { scroll.canvas.present(nil) }
    let canvas = scroll.canvas
    try mouse(.leftMouseDown, in: canvas, y: 170)
    try mouse(.leftMouseDragged, in: canvas, y: canvas.visible.height - 35)
    let top = canvas.visible.minY
    for _ in 0..<120 { try #require(canvas.advanceSelection(by: 1 / 120)) }
    let moved = canvas.visible.minY - top
    #expect(moved > 10 && moved < 30)
    try mouse(.leftMouseUp, in: canvas, y: canvas.visible.height - 35)
}

@Test @MainActor func selectionDragEndsWhenTheWindowLosesFocus() async throws {
    let scroll = try await selectionReader()
    let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: true)
    window.contentView = scroll
    let canvas = scroll.canvas
    defer { canvas.present(nil) }
    try mouse(.leftMouseDown, in: canvas, y: 152)
    try mouse(.leftMouseDragged, in: canvas, y: 479)
    let selected = try #require(canvas.selection?.head)
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    canvas.scroll(toY: canvas.visible.minY + 90)
    #expect(canvas.selection?.head == selected)
    #expect(!canvas.advanceSelection(by: 1 / 60))
}
