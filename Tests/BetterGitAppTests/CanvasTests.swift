import AppKit
import Foundation
import Testing

import struct SwiftUI.AnyView
import struct SwiftUI.Text

@testable import BetterGitApp
@testable import BetterGitCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_BENCH"] == "1"))
@MainActor func scrollAndJumpBenchmark() async throws {
    let reader = Reader()
    let repo = try #require(
        await reader.discover().first { $0.name == ProcessInfo.processInfo.environment["BETTERGIT_TEST_PROJECT"] })
    let pulls = await reader.cachedPulls(repo)
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 720))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(900)
    let bitmap = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1800, pixelsHigh: 1440, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    for number in [63, 75, 248] {
        let pr = try #require(pulls.first { $0.number == number })
        let subject = Subject(repo: repo, kind: .pull(pr, .all))
        let page = try await Page.open(subject, backend: reader)
        canvas.present(Book(Reading([subject]), chapters: [page], shelf: Shelf()))
        let deadline = ContinuousClock.now + .seconds(10)
        while page.blocks.contains(where: { $0.isPending }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(!page.blocks.contains(where: { $0.isPending }))
        canvas.relayout(keeping: .init())
        for split in [false, true] {
            canvas.apply(Style(size: 15, isSplit: split), sieve: Sieve())
            var times = [Double]()
            for index in 0..<80 {
                let start = DispatchTime.now().uptimeNanoseconds
                let block = page.blocks[index * page.blocks.count / 80].id
                canvas.show(block: block)
                canvas.arrange()
                let visible = canvas.visible
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = graphics
                graphics.cgContext.saveGState()
                graphics.cgContext.scaleBy(x: 2, y: -2)
                graphics.cgContext.translateBy(x: 0, y: -visible.maxY)
                canvas.draw(visible)
                graphics.cgContext.restoreGState()
                NSGraphicsContext.restoreGraphicsState()
                times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                #expect(canvas.position().block == block)
            }
            times.sort()
            print("JUMP", number, split, times.count, "p50", times[40], "p95", times[75], "max", times[79])
        }
        canvas.present(nil)
        #expect(canvas.blocks.isEmpty)
    }
}

@Test @MainActor func initialListSelectionBeforeLayout() throws {
    let list = ListView(frame: .zero)
    let rows = (0..<64).map { Row(id: String($0), title: .init(text: "Project \($0)")) }
    list.show(rows, key: "projects", selection: "63")
    #expect(list.accessibilityChildren()?.count == rows.count)
    list.show([], key: "files", selection: nil)
    #expect(list.rows.isEmpty)
    list.show(rows, key: "projects", selection: "0")
    #expect(list.rows.count == rows.count)
}

@Test @MainActor func oldRowCannotActivateDifferentItem() throws {
    let list = ListView(frame: .zero)
    var selected: String?
    list.onPick = { id, _ in selected = id }
    list.show([Row(id: "first", title: .init(text: "First"))], key: "items", selection: nil)
    let button = try #require(list.accessibilityChildren()?.first as? NSAccessibilityElement)
    list.show([Row(id: "second", title: .init(text: "Second"))], key: "items", selection: nil)
    #expect(!button.accessibilityPerformPress())
    #expect(selected == nil)
    let next = try #require(list.accessibilityChildren()?.first as? NSAccessibilityElement)
    #expect(next.accessibilityPerformPress())
    #expect(selected == "second")
}

@Test @MainActor func newWidthShapesWhatIsInSightFirstAndTheRestAfterwards() async throws {
    let long = String(repeating: "long", count: 70)
    let changes = (0..<40).map { Change.fixture("folder/\(long)\($0).swift") }
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 500))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(900)
    canvas.present(try await book([.commit(1)], Fixture(compare: { _ in .fixture(changes) })))
    try await reach { canvas.blocks.count == 41 && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())
    let wide = canvas.tops
    #expect(!canvas.isRough)

    func isShaped(_ index: Int) -> Bool {
        let block = canvas.blocks[index]
        return !block.isStale(canvas.metrics)
            && abs(canvas.tops[index + 1] - canvas.tops[index] - block.height(canvas.metrics) - Metrics.spacing) < 0.5
    }

    let middle = canvas.blocks[20].id
    canvas.show(block: middle)
    canvas.fit(500)
    #expect(canvas.isRough && canvas.position().block == middle)
    #expect(canvas.blocks(in: canvas.visible).allSatisfy(isShaped))
    #expect(canvas.blocks[3].isStale(canvas.metrics) && canvas.blocks[39].isStale(canvas.metrics))
    #expect(canvas.tops[4] - canvas.tops[3] == wide[4] - wide[3])

    // Blocks that come into sight before the rest is done get their shape as they arrive.
    let late = canvas.blocks[38].id
    canvas.show(block: late)
    canvas.arrange()
    #expect(canvas.position().block == late && canvas.blocks(in: canvas.visible).allSatisfy(isShaped))

    try await reach { !canvas.isRough }
    #expect(canvas.blocks.indices.dropFirst().allSatisfy(isShaped))
    #expect(canvas.position().block == late)
    let narrow = canvas.tops
    canvas.relayout(keeping: canvas.position())
    #expect(canvas.tops == narrow && narrow[4] - narrow[3] > wide[4] - wide[3])
    canvas.present(nil)
}

@Test @MainActor func pagesTurnedInARowAddUpAndGlideWithoutAJump() async throws {
    let changes = (0..<60).map { Change.fixture("folder/file\($0).swift") }
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(700)
    canvas.present(try await book([.commit(1)], Fixture(compare: { _ in .fixture(changes) })))
    try await reach { canvas.blocks.count == 61 && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())
    canvas.scroll(toY: 0)
    let page = canvas.visible.height - Metrics.header - canvas.metrics.lineHeight * 2

    func glide(_ frames: Int) -> CGFloat {
        var furthest: CGFloat = 0
        for _ in 0..<frames {
            let before = canvas.visible.minY
            canvas.glide(by: 1.0 / 120)
            furthest = max(furthest, abs(canvas.visible.minY - before))
        }
        return furthest
    }

    // No frame takes more than a small part of the way, however far it is.
    canvas.turnPage(1)
    #expect(canvas.visible.minY == 0 && canvas.isGliding)
    #expect(glide(6) < page / 8 && canvas.visible.minY > 0 && canvas.visible.minY < page)
    // A second press while the first is still on its way goes on from there to two pages, not to one and a bit.
    let passed = canvas.visible.minY
    canvas.turnPage(1)
    #expect(canvas.visible.minY == passed)
    #expect(glide(240) < page / 4 && !canvas.isGliding)
    #expect(canvas.visible.minY == page * 2)

    // Anything that moves the code by itself ends the glide where it is.
    canvas.turnPage(1)
    _ = glide(4)
    canvas.scroll(toY: 100)
    #expect(!canvas.isGliding && canvas.visible.minY == 100)
    canvas.turnPage(-1)
    #expect(glide(240) < page / 8 && canvas.visible.minY == 0)
    canvas.present(nil)
}

// The scroll view goes with the canvas, which does not keep it.
@MainActor private func reading(
    files: Int, cover: @escaping () -> Void = {}
) async throws -> (canvas: Canvas, scroll: NSScrollView) {
    let changes = (0..<files).map { Change.fixture("folder/file\($0).swift") }
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.makeCover = { _, _ in
        cover()
        return AnyView(Text("Cover").frame(height: 120))
    }
    canvas.fit(700)
    canvas.present(try await book([.commit(1)], Fixture(compare: { _ in .fixture(changes) })))
    try await reach { canvas.blocks.count == files + 1 && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())
    return (canvas, scroll)
}

// Taking a view out of the window and putting it back costs more than a frame, so what leaves sight waits in place.
@Test @MainActor func coverThatLeavesSightWaitsInPlaceForItsReturn() async throws {
    var made = 0
    let (canvas, scroll) = try await reading(files: 60) { made += 1 }
    defer { withExtendedLifetime(scroll) {} }
    let cover = try #require(canvas.subviews.first { !($0 is FileHeader) })
    #expect(made == 1 && !cover.isHidden && cover.frame.minY == 0)

    canvas.show(block: canvas.blocks[40].id)
    canvas.arrange()
    #expect(cover.superview === canvas && cover.isHidden)

    canvas.show(block: canvas.blocks[1].id)
    canvas.arrange()
    #expect(cover.superview === canvas && !cover.isHidden && made == 1)
    canvas.present(nil)
    #expect(cover.superview == nil)
}

@Test @MainActor func headersOutOfSightWaitInPlaceForTheNextFiles() async throws {
    let (canvas, scroll) = try await reading(files: 60)
    defer { withExtendedLifetime(scroll) {} }
    func headers() -> [FileHeader] { canvas.subviews.compactMap { $0 as? FileHeader } }
    func shown() -> [FileHeader] { headers().filter { !$0.isHidden } }
    func identities(_ headers: [FileHeader]) -> Set<ObjectIdentifier> { Set(headers.map(ObjectIdentifier.init)) }

    canvas.show(block: canvas.blocks[10].id)
    canvas.arrange()
    let first = shown()
    #expect(first.count > 1)

    // Other files take over the headers that are there. None is taken out of the canvas or put into it.
    canvas.show(block: canvas.blocks[40].id)
    canvas.arrange()
    #expect(identities(shown()) == identities(first))
    #expect(shown().contains { $0.accessibilityLabel()?.hasPrefix(canvas.blocks[40].path) == true })

    // Folded files bring more headers into sight. Once they open again, the headers left over hide where they are,
    // out of the way of the pointer.
    for block in canvas.blocks { block.isCollapsed = true }
    canvas.relayout(keeping: canvas.position())
    let many = shown()
    #expect(many.count > first.count)
    for block in canvas.blocks { block.isCollapsed = false }
    canvas.relayout(keeping: canvas.position())
    #expect(shown().count == first.count && identities(shown()).isSubset(of: identities(many)))
    #expect(identities(many).isSubset(of: identities(headers())) && headers().allSatisfy { $0.superview === canvas })
    for header in headers() where header.isHidden {
        #expect(canvas.hitTest(NSPoint(x: header.frame.midX, y: header.frame.midY)) !== header)
    }
    canvas.present(nil)
}

// Line numbers are set from the digits of their font, one by one. They have to land on the pixels that the same
// number takes when it is shaped as text.
@Test @MainActor func lineNumbersLandWhereShapedTextDoes() async throws {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(700)
    var backend = Fixture()
    backend.patch = { _ in "@@ -1098,2 +20476,2 @@\n same\n-old\n+new\n" }
    canvas.present(try await book([.commit(1)], backend))
    try await reach { canvas.blocks.count == 2 && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())
    let block = canvas.blocks[1]
    let diff = try #require(block.diff)
    let layout = try #require(block.layout(canvas.metrics))
    let metrics = canvas.metrics
    let edge = metrics.numberEdge(diff.digits)
    let area = NSRect(x: 0, y: 0, width: 700, height: 500)
    func top(_ line: Int) -> CGFloat {
        canvas.tops[1] + Metrics.header + layout.top(of: layout.row(of: line) ?? 0)
    }

    func render(_ draw: (CGContext) -> Void) throws -> NSBitmapImageRep {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 1400, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.scaleBy(x: 2, y: -2)
        graphics.cgContext.translateBy(x: 0, y: -area.maxY)
        canvas.effectiveAppearance.performAsCurrentDrawingAppearance { draw(graphics.cgContext) }
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    let drawn = try render { _ in canvas.draw(area) }
    let rows: [(number: Int, ink: NSColor, paper: NSColor)] = [
        (20476, Theme.faint, Theme.surface), (1099, Theme.removed, Theme.removedRow),
        (20477, Theme.added, Theme.addedRow),
    ]
    let shaped = try render { context in
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (line, expected) in rows.enumerated() {
            let top = top(line)
            expected.paper.setFill()
            NSRect(x: 0, y: top, width: 700, height: metrics.lineHeight).fill()
            let text = CTLineCreateWithAttributedString(
                NSAttributedString(
                    string: String(expected.number),
                    attributes: [
                        .font: metrics.numberFont,
                        NSAttributedString.Key(kCTForegroundColorAttributeName as String): expected.ink.cgColor,
                    ]))
            context.textPosition = NSPoint(
                x: edge - CTLineGetTypographicBounds(text, nil, nil, nil), y: top + metrics.baseline)
            CTLineDraw(text, context)
        }
    }

    var inked = 0
    for row in rows.indices {
        let top = top(row)
        for y in Int(top * 2)..<Int((top + metrics.lineHeight) * 2) {
            for x in 0..<Int(edge * 2) + 2 {
                let (mine, theirs) = (try #require(drawn.colorAt(x: x, y: y)), try #require(shaped.colorAt(x: x, y: y)))
                if theirs != rows[row].paper.usingColorSpace(.deviceRGB) { inked += 1 }
                let distance =
                    [
                        mine.redComponent - theirs.redComponent, mine.greenComponent - theirs.greenComponent,
                        mine.blueComponent - theirs.blueComponent,
                    ].map(abs).max() ?? 0
                try #require(distance < 0.02, "pixel \(x), \(y) of row \(row)")
            }
        }
    }
    #expect(inked > 300)
    canvas.present(nil)
}

// What the header shows once the code has moved past its title is worked out anew. That waits for the frame after
// the one that brings the code into sight.
@Test @MainActor func headerLearnsThatTheCodeMovedOnAfterTheFrame() async throws {
    let (canvas, scroll) = try await reading(files: 60)
    defer { withExtendedLifetime(scroll) {} }
    var told: [Bool] = []
    canvas.onScroll = { told.append($0) }

    canvas.show(block: canvas.blocks[40].id)
    canvas.arrange()
    #expect(told.isEmpty)
    try await reach { told == [true] }

    canvas.scroll(toY: 0)
    canvas.arrange()
    canvas.show(block: canvas.blocks[40].id)
    canvas.arrange()
    #expect(told == [true])
    try await reach { told == [true, false, true] }
    canvas.present(nil)
}
