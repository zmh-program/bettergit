import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@MainActor private func selectionReader(
    split: Bool = false, files: [String] = ["example.swift"]
) async throws -> CodeScrollView {
    let scroll = CodeScrollView()
    scroll.frame = NSRect(x: 0, y: 0, width: 880, height: 480)
    scroll.tile()
    let canvas = scroll.canvas
    canvas.fit(scroll.contentSize.width)
    canvas.apply(Style(isSplit: split), sieve: Sieve())
    let fixture = Fixture(
        compare: { _ in .fixture(files.map { .fixture($0, 500, 0) }) },
        patch: { _ in "@@ -0,0 +1,500 @@\n" + (1...500).map { "+line \($0) with text\n" }.joined() })
    canvas.present(try await book([.commit(1)], fixture))
    try await reach { canvas.blocks.count { $0.diff?.lines.count == 500 } == files.count }
    canvas.relayout(keeping: .init())
    canvas.scroll(toY: canvas.tops[1] + 2200)
    return scroll
}

@MainActor private func key(_ characters: String, code: UInt16 = 0, in window: NSWindow? = nil) throws -> NSEvent {
    try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
            keyCode: code))
}

@MainActor private func press(_ type: NSEvent.EventType, _ header: FileHeader) throws -> NSEvent {
    try #require(
        NSEvent.mouseEvent(
            with: type, location: header.convert(NSPoint(x: 145, y: 21), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: header.window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1))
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

@Test @MainActor func selectionEndsWhereThePointerIsLetGo() async throws {
    let scroll = try await selectionReader()
    defer { scroll.canvas.present(nil) }
    let canvas = scroll.canvas
    try mouse(.leftMouseDown, in: canvas, y: 130)
    try mouse(.leftMouseDragged, in: canvas, y: 218)
    let dragged = try #require(canvas.selection?.head.lowerBound.line)
    try mouse(.leftMouseUp, in: canvas, y: 218 + canvas.metrics.lineHeight * 2)
    #expect(canvas.selection?.head.lowerBound.line == dragged + 2 && canvas.selectionDrag == nil)
    // A release after the selection was given up moves nothing.
    try mouse(.leftMouseDown, in: canvas, y: 130)
    try mouse(.leftMouseDragged, in: canvas, y: 218)
    canvas.cancelOperation(nil)
    try mouse(.leftMouseUp, in: canvas, y: 300)
    #expect(canvas.selection?.head.lowerBound.line == dragged)
}

@Test @MainActor func goingToAnotherFileLetsGoOfTheSelection() async throws {
    let scroll = try await selectionReader(files: ["Atlas.swift", "Beacon.swift"])
    defer { scroll.canvas.present(nil) }
    let canvas = scroll.canvas
    let beacon = try #require(canvas.blocks.firstIndex { $0.path == "Beacon.swift" })
    for y in [3, canvas.visible.height / 2, canvas.visible.height - 1] {
        canvas.scroll(toY: canvas.tops[1] + 2200)
        try mouse(.leftMouseDown, in: canvas, y: 167)
        try mouse(.leftMouseDragged, in: canvas, y: y)
        let held = try #require(canvas.selection)
        canvas.step(.file, 1)
        #expect(canvas.visible.minY == canvas.tops[beacon] && canvas.selectionDrag == nil)
        for _ in 0..<12 { #expect(!canvas.advanceSelection(by: 1.0 / 60)) }
        try mouse(.leftMouseDragged, in: canvas, y: 240)
        try mouse(.leftMouseUp, in: canvas, y: 240)
        #expect(canvas.visible.minY == canvas.tops[beacon])
        #expect(canvas.selection?.block == held.block && canvas.selection?.head == held.head)
    }
}

@Test @MainActor func selectionKeepsItsLinesWhenTheSidesJoinAndPart() async throws {
    let scroll = CodeScrollView()
    scroll.frame = NSRect(x: 0, y: 0, width: 860, height: 260)
    scroll.tile()
    let canvas = scroll.canvas
    canvas.fit(scroll.contentSize.width)
    canvas.apply(Style(isSplit: true), sieve: Sieve())
    let fixture = Fixture(
        compare: { _ in .fixture([.fixture("Atlas.swift"), .fixture("Beacon.swift")]) },
        patch: { change in
            "@@ -1,30 +1,30 @@\n"
                + (1...30).map { "-old \($0) in \(change.path)\n+new \($0) in \(change.path)\n" }.joined()
        })
    canvas.present(try await book([.commit(1)], fixture))
    defer { canvas.present(nil) }
    try await reach { canvas.blocks.count { $0.diff != nil } == 2 }
    canvas.relayout(keeping: .init())
    let atlas = try #require(canvas.blocks.first { $0.path == "Atlas.swift" })
    let beacon = try #require(canvas.blocks.first { $0.path == "Beacon.swift" })
    let diff = try #require(atlas.diff)
    func items(at y: CGFloat) throws -> [String] {
        let location = canvas.convert(NSPoint(x: 133, y: canvas.visible.minY + y), to: nil)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: location, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        return canvas.menu(for: event)?.items.map(\.title) ?? []
    }

    canvas.open(block: atlas.id)
    try mouse(.leftMouseDown, in: canvas, y: Metrics.header + 10, x: 133, clicks: 3)
    try mouse(.leftMouseUp, in: canvas, y: Metrics.header + 10, x: 133, clicks: 3)
    #expect(canvas.selection?.side == .left)
    #expect(canvas.selectedRange(in: atlas, line: 0, of: diff.lines[0], side: .left) != nil)
    canvas.apply(Style(isSplit: false), sieve: Sieve())
    #expect(canvas.selection?.side == nil && canvas.selection?.text(in: diff) == "old 1 in Atlas.swift")
    #expect(canvas.selectedRange(in: atlas, line: 0, of: diff.lines[0], side: nil) != nil)
    let own = try items(at: Metrics.header + 10)
    #expect(own.contains("Copy with Location"))
    canvas.apply(Style(isSplit: true), sieve: Sieve())
    #expect(canvas.selection?.side == .left && canvas.selection?.text(in: diff) == "old 1 in Atlas.swift")
    canvas.apply(Style(isSplit: false), sieve: Sieve())

    // What is selected in one file is not offered in the menu of another, and the file that is read is the one that
    // is selected as a whole.
    canvas.show(block: beacon.id)
    let other = try items(at: Metrics.header + 10)
    #expect(!other.isEmpty && !other.contains("Copy with Location"))
    canvas.selectAll(nil)
    #expect(canvas.selection?.block == beacon.id)
    canvas.open(block: atlas.id)
    try mouse(.leftMouseDown, in: canvas, y: Metrics.header + 10, x: 133)
    try mouse(.leftMouseUp, in: canvas, y: Metrics.header + 10, x: 133)
    canvas.selectAll(nil)
    #expect(canvas.selection?.block == atlas.id && canvas.selection?.span.isEmpty == false)
}

@Test @MainActor func pressOnAHeaderCatchesCodeOnItsWayAndFoldsNothing() async throws {
    let scroll = try await selectionReader(files: ["Atlas.swift", "Beacon.swift"])
    let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: true)
    window.contentView = scroll
    let canvas = scroll.canvas
    defer { canvas.present(nil) }
    let atlas = try #require(canvas.blocks.first { $0.path == "Atlas.swift" })
    let header = try #require(canvas.subviews.compactMap { $0 as? FileHeader }.first { !$0.isHidden })
    canvas.turnPage(1)
    for _ in 0..<4 { canvas.glide(by: 1.0 / 60) }
    let caught = canvas.visible.minY
    header.mouseDown(with: try press(.leftMouseDown, header))
    #expect(!canvas.isGliding)
    for _ in 0..<12 { canvas.glide(by: 1.0 / 60) }
    header.mouseUp(with: try press(.leftMouseUp, header))
    #expect(canvas.visible.minY == caught && !atlas.isCollapsed)

    // Code that has all but arrived is stopped, and the press counts.
    canvas.turnPage(1)
    for _ in 0..<60 where abs(canvas.destination - canvas.visible.minY) > 4 { canvas.glide(by: 1.0 / 60) }
    #expect(canvas.isGliding)
    let pinned = try #require(canvas.subviews.compactMap { $0 as? FileHeader }.first { !$0.isHidden })
    pinned.mouseDown(with: try press(.leftMouseDown, pinned))
    #expect(!canvas.isGliding)
    pinned.mouseUp(with: try press(.leftMouseUp, pinned))
    #expect(atlas.isCollapsed)
    canvas.perform(.toggle, on: atlas)

    // A press that the window loses folds nothing.
    let again = try #require(canvas.subviews.compactMap { $0 as? FileHeader }.first { !$0.isHidden })
    again.mouseDown(with: try press(.leftMouseDown, again))
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    again.mouseUp(with: try press(.leftMouseUp, again))
    #expect(!atlas.isCollapsed)
}

@Test @MainActor func codeBehindTheConversationIsOutOfReach() async throws {
    let scroll = try await selectionReader()
    let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: true)
    window.contentView = scroll
    let canvas = scroll.canvas
    defer { canvas.present(nil) }
    try mouse(.leftMouseDown, in: canvas, y: 152)
    try mouse(.leftMouseDragged, in: canvas, y: 479)
    #expect(window.firstResponder === canvas && canvas.selectionDrag != nil)
    let place = canvas.visible.minY
    canvas.turnPage(1)
    canvas.isReading = false
    #expect(scroll.isHidden && !canvas.acceptsFirstResponder && window.firstResponder !== canvas)
    #expect(canvas.selectionDrag == nil && !canvas.isGliding && !canvas.advanceSelection(by: 1.0 / 60))
    #expect(!window.makeFirstResponder(canvas) || window.firstResponder !== canvas)
    #expect(canvas.visible.minY == place)
    canvas.isReading = true
    #expect(!scroll.isHidden && window.firstResponder === canvas && canvas.visible.minY == place)
    let down = String(Character(NSEvent.SpecialKey.downArrow.unicodeScalar))
    canvas.keyDown(with: try key(down, code: 125, in: window))
    #expect(canvas.visible.minY == place + canvas.metrics.lineHeight * 3)
}

private final class Paper: NSView {
    override var isFlipped: Bool { true }
}

// Something to read in a scroll view, with what takes the keys for it.
@MainActor private func reading(height: CGFloat = 2000) -> (scroll: NSScrollView, keys: KeyScrolling.Probe) {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    let paper = Paper(frame: NSRect(x: 0, y: 0, width: 400, height: height))
    let keys = KeyScrolling.Probe(frame: paper.bounds)
    paper.addSubview(keys)
    scroll.documentView = paper
    return (scroll, keys)
}

private func special(_ key: NSEvent.SpecialKey) -> String { String(Character(key.unicodeScalar)) }

@Test @MainActor func keysGoThroughWhatIsReadInAScrollView() throws {
    let (scroll, keys) = reading()
    var top: CGFloat { scroll.contentView.bounds.minY }
    func read(_ characters: String) throws -> Bool { keys.read(try key(characters)) }
    #expect(try read(special(.downArrow)))
    #expect(top == 66)
    #expect(try read(special(.upArrow)))
    #expect(try read(special(.upArrow)))
    #expect(top == 0)
    #expect(try read(special(.end)))
    #expect(top == 1700)
    #expect(try read(special(.home)))
    #expect(top == 0)
    let isRead = try read("j")
    #expect(!isRead && top == 0 && !keys.isGliding)
}

@Test @MainActor func pageOnItsWayGivesWayToTheNextKey() throws {
    let (scroll, keys) = reading()
    var top: CGFloat { scroll.contentView.bounds.minY }
    func read(_ characters: String) throws { #expect(keys.read(try key(characters))) }
    func glide(_ frames: Int) { for _ in 0..<frames { keys.glide(by: 1.0 / 120) } }
    let page: CGFloat = 236

    // A page turns as a glide and arrives.
    try read(" ")
    #expect(top == 0 && keys.isGliding)
    glide(8)
    #expect(top > 20 && top < page && keys.isGliding)
    glide(240)
    #expect(top == page && !keys.isGliding)

    // A jump takes over from a page on its way, and the page does not come back.
    try read(" ")
    glide(8)
    #expect(top > page + 20 && top < page * 2)
    try read(special(.home))
    #expect(top == 0 && !keys.isGliding)
    glide(240)
    #expect(top == 0)

    // A step starts from where the page has come to.
    try read(" ")
    glide(8)
    let reached = top
    try read(special(.downArrow))
    #expect(top == reached + 66 && !keys.isGliding)
    glide(240)
    #expect(top == reached + 66)

    // Pages turned in a row add up, and a page back takes one of them away again.
    try read(special(.home))
    try read(" ")
    glide(8)
    try read(" ")
    glide(8)
    #expect(keys.isGliding)
    glide(240)
    #expect(top == page * 2 && !keys.isGliding)
    try read(" ")
    glide(8)
    try read(special(.pageUp))
    glide(240)
    #expect(top == page * 2 && !keys.isGliding)
}

@Test @MainActor func pageOnItsWayEndsWhereSomethingElseTakesIt() throws {
    let (scroll, keys) = reading()
    var top: CGFloat { scroll.contentView.bounds.minY }
    func glide(_ frames: Int) { for _ in 0..<frames { keys.glide(by: 1.0 / 120) } }
    // A hand on the trackpad ends the glide where the hand leaves it.
    #expect(keys.read(try key(" ")))
    glide(8)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 900))
    glide(240)
    #expect(top == 900 && !keys.isGliding)
    // The next page starts from there, and stops at the end of what there is to read.
    #expect(keys.read(try key(" ")))
    glide(240)
    #expect(top == 1136)
    for _ in 0..<4 { #expect(keys.read(try key(" "))) }
    glide(480)
    #expect(top == 1700 && !keys.isGliding)
    // Something short that is all in sight has nowhere to go.
    let (short, still) = reading(height: 200)
    #expect(still.read(try key(" ")))
    for _ in 0..<60 { still.glide(by: 1.0 / 120) }
    #expect(still.read(try key(special(.downArrow))))
    #expect(short.contentView.bounds.minY == 0 && !still.isGliding)
}

@Test @MainActor func pressOnWhatIsReadCatchesAPageOnItsWay() throws {
    let (scroll, keys) = reading()
    // An event finds its window by number, which a window has once it is made and not only planned.
    let window = NSWindow(contentRect: scroll.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = scroll
    var top: CGFloat { scroll.contentView.bounds.minY }
    func glide(_ frames: Int) { for _ in 0..<frames { keys.glide(by: 1.0 / 120) } }
    func press(y: CGFloat) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 200, y: y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    func catches(y: CGFloat) throws -> Bool { keys.catches(try press(y: y)) }
    // With nothing on its way a press is only a press.
    let isIdle = try !catches(y: 150)
    #expect(isIdle)
    // A press beside what is read leaves the page on its way.
    #expect(keys.read(try key(" ")))
    glide(8)
    let isBeside = try !catches(y: 310)
    #expect(isBeside && keys.isGliding)
    // A press on it stops the page where it is, and is nothing but the catch while much of the way is left.
    let reached = top
    let isCatch = try catches(y: 150)
    #expect(isCatch && !keys.isGliding)
    glide(240)
    #expect(top == reached)
    // A page that has all but arrived stops as well, and the press goes to what is under it.
    #expect(keys.read(try key(" ")))
    while keys.isGliding, reached + 236 - top > 4 { glide(1) }
    let near = top
    #expect(keys.isGliding)
    let isPress = try !catches(y: 150)
    #expect(isPress && !keys.isGliding)
    glide(240)
    #expect(top == near)
}

@Test @MainActor func pageLeftForTheStartUnderATitleBarDoesNotComeBack() throws {
    let (scroll, keys) = reading()
    scroll.automaticallyAdjustsContentInsets = false
    scroll.contentInsets = NSEdgeInsets(top: 52, left: 0, bottom: 0, right: 0)
    var top: CGFloat { scroll.contentView.bounds.minY }
    func glide(_ frames: Int) { for _ in 0..<frames { keys.glide(by: 1.0 / 120) } }
    #expect(keys.read(try key(special(.home))))
    #expect(top == -52)
    #expect(keys.read(try key(" ")))
    glide(7)
    #expect(top > 0 && keys.isGliding)
    #expect(keys.read(try key(special(.home))))
    #expect(top == -52 && !keys.isGliding)
    glide(42)
    #expect(top == -52)
    #expect(keys.read(try key(" ")))
    glide(240)
    #expect(top == 184 && !keys.isGliding)
}
