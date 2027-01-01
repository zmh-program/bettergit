import AppKit
import Testing

import struct SwiftUI.Color
import class SwiftUI.NSHostingView

@testable import BetterGitApp
@testable import BetterGitCore

private func context(_ name: String, _ count: Int) -> [String] { (0..<count).map { " const \(name)\($0) = \($0);" } }

// A change, lines that are left out, and a change of layout alone between two others.
private let patch: String = {
    let body =
        ["-const a = 1;", "+const a = 2;"] + context("x", 30) + ["-const b = 1;", "+const b = 2;"] + context("y", 10)
        + ["-const c=1;", "+const c = 1;"] + context("z", 10) + ["-const d = 1;", "+const d = 2;"]
    let (old, new) = (body.count { !$0.hasPrefix("+") }, body.count { !$0.hasPrefix("-") })
    return "@@ -1,\(old) +1,\(new) @@\n" + body.joined(separator: "\n") + "\n"
}()

@Test(arguments: [false, true], [false, true])
@MainActor func rowsThatStandForLinesHaveRoundCorners(_ isSplit: Bool, _ isHovered: Bool) async throws {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 900))
    scroll.appearance = NSAppearance(named: .aqua)
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(900)
    canvas.apply(Style(isSplit: isSplit), sieve: Sieve())
    var backend = Fixture(compare: { _ in .fixture([.fixture("app.ts")]) })
    backend.patch = { _ in patch }
    canvas.present(try await book([.commit(1)], backend))
    defer { canvas.present(nil) }
    try await reach { canvas.blocks.count == 2 && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())

    let block = canvas.blocks[1]
    let layout = try #require(block.layout(canvas.metrics))
    let (fill, pane) = ((isHovered ? Theme.hover : Theme.raised).drawn(), Theme.surface.drawn())
    var plates = 0
    for (index, row) in layout.rows.enumerated() {
        switch row {
        case .gap(let range): if isHovered { canvas.hoveredGap = (block.id, range) }
        case .digest(let digest):
            if isHovered { canvas.hover(Canvas.Hover(block: block.id, digest: digest, isLink: false)) }
        default: continue
        }
        plates += 1
        let color = try colors(of: canvas)
        let top = canvas.tops[1] + Metrics.header + layout.top(of: index)
        // It fills the row between its edges, also across the two sides of a split diff.
        #expect([10, 450, 600, 890].allSatisfy { fill.isLike(color($0, top + Metrics.gap / 2)) })
        for (x, y) in [(6.5, 3.5), (893, 3.5), (6.5, Metrics.gap - 4), (893, Metrics.gap - 4)] {
            #expect(pane.isLike(color(x, top + y)), "the corner at \(x), \(y)")
        }
        #expect(pane.isLike(color(2, top + Metrics.gap / 2)) && pane.isLike(color(600, top + 1)))
    }
    #expect(plates == 2)
}

@Test @MainActor func aPressedHeaderStaysWholeUnderARoundPlate() throws {
    let header = FileHeader(frame: NSRect(x: 0, y: 0, width: 500, height: Metrics.header))
    header.appearance = NSAppearance(named: .aqua)
    header.show(Block(.fixture("first.swift"), owner: "one"), isPinned: false) { _ in }
    func event(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 50, y: 20), modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    let (bar, plate) = (Theme.raised.drawn(), Theme.hover.drawn())
    header.mouseDown(with: try event(.leftMouseDown))
    let pressed = try colors(of: header)
    #expect(plate.isLike(pressed(300, 22)))
    // Code passes under the header, so nothing of that may show around the plate.
    for (x, y) in [(1, 1), (1, 22), (499, 22), (300, 2), (300, 42), (6.5, 4.5), (493, 39)] {
        #expect(bar.isLike(pressed(x, y)), "\(x), \(y)")
    }
    header.mouseUp(with: try event(.leftMouseUp))
    #expect(bar.isLike(try colors(of: header)(300, 22)))
}

@Test @MainActor func codeInProseStandsOnOneRoundPlate() throws {
    // Written in two fonts, which a text sets as two runs. The plate is red, as a view draws in the colors of the
    // display, and those of the theme are too close to each other to be told apart there.
    var code = AttributedString("路径.rows")
    code.inlinePresentationIntent = .code
    code.backgroundColor = Color(red: 1, green: 0, blue: 0)
    let text = AttributedString("Go through ") + code + AttributedString(" again")
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 300, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
    window.appearance = NSAppearance(named: .aqua)
    let host = NSHostingView(
        rootView: PlatedText(text).font(.system(size: 14)).frame(width: 300, height: 40).background(Color.surface))
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let color = try colors(of: host)
    // The places on one line of pixels that belong to the plate.
    func extent(_ y: CGFloat) -> [CGFloat] {
        stride(from: 60, to: 240, by: 0.5).filter { x in
            color(x, y).map { $0.redComponent > 0.8 && $0.greenComponent < 0.5 } ?? false
        }
    }
    let edge = try #require(stride(from: 0, to: 40, by: 0.5).first { extent($0).count > 20 })
    let (top, below) = (extent(edge), extent(edge + 5))
    #expect(try #require(top.first) - #require(below.first) >= 1.5)
    // No letter reaches the top of the plate, so a second plate would show as a gap there.
    #expect(zip(top, top.dropFirst()).allSatisfy { $1 - $0 == 0.5 })
}
