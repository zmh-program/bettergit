import AppKit
import SwiftUI
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@MainActor private final class Stage {
    let window: NSWindow
    let scroll = ListScrollView()
    var list: ListView { scroll.list }
    var chosen: [String] = []
    var picks: [Pick] = []

    init(_ rows: [Row], selection: String? = nil, deferred: Bool = true) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered,
            defer: deferred)
        window.contentView = scroll
        scroll.tile()
        list.onPick = { [weak self] id, pick in
            self?.chosen.append(id)
            self?.picks.append(pick)
        }
        list.show(rows, key: "items", selection: selection)
    }

    func click(_ row: Int, _ flags: NSEvent.ModifierFlags = []) throws {
        let point = list.convert(NSPoint(x: 40, y: CGFloat(row) * 28 + 14), to: nil)
        list.mouseDown(
            with: try #require(
                NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }

    func mouse(_ type: NSEvent.EventType, at y: CGFloat, x: CGFloat = 40) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: list.convert(NSPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    // Presses in the middle of a row, then lets go at the given height of the list.
    func drag(_ row: Int, to y: CGFloat, release: Bool = true) throws {
        let start = CGFloat(row) * 28 + 14
        list.mouseDown(with: try mouse(.leftMouseDown, at: start))
        for step in 1...4 {
            list.mouseDragged(with: try mouse(.leftMouseDragged, at: start + (y - start) * CGFloat(step) / 4))
        }
        if release { list.mouseUp(with: try mouse(.leftMouseUp, at: y)) }
    }

    // Lets the rows come to rest, as they have by the time a hand reaches for the next one.
    func rest() {
        for _ in 0..<480 where list.isAnimating { list.advance(by: 1.0 / 120) }
    }

    // One step of the pointer, then one frame of a 120 Hz display.
    func slide(to y: CGFloat) throws {
        list.mouseDragged(with: try mouse(.leftMouseDragged, at: y))
        list.advance(by: 1.0 / 120)
    }

    // Lets frames pass and returns the furthest that any of the rows moved between two of them.
    func settle(watching ids: [String], frames: Int = 240) -> CGFloat {
        var furthest: CGFloat = 0
        var last = ids.map { list.top(of: $0) }
        for _ in 0..<frames {
            list.advance(by: 1.0 / 120)
            let now = ids.map { list.top(of: $0) }
            furthest = max(furthest, zip(now, last).map { abs($0 - $1) }.max() ?? 0)
            last = now
        }
        return furthest
    }

    func press(_ key: NSEvent.SpecialKey, _ flags: NSEvent.ModifierFlags = []) throws {
        let characters = String(Character(key.unicodeScalar))
        list.keyDown(
            with: try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags.union([.function, .numericPad]), timestamp: 0,
                    windowNumber: window.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)))
    }
}

private func rows(_ range: Range<Int>) -> [Row] { range.map { Row(id: String($0), title: .init(text: "Row \($0)")) } }

@Test @MainActor func arrowKeysSkipCaptions() throws {
    let stage = Stage(
        [.caption("first", above: "0")] + rows(0..<2) + [.caption("second", above: "2")] + rows(2..<4), selection: "1")
    try stage.press(.downArrow)
    #expect(stage.chosen == ["2"])
    stage.list.show(stage.list.rows, key: "items", selection: "0")
    try stage.press(.upArrow)
    #expect(stage.chosen == ["2"])
    try stage.press(.end)
    #expect(stage.chosen == ["2", "3"])
}

@Test @MainActor func selectionScrollsIntoViewAndRefreshKeepsThePlace() {
    let stage = Stage(rows(0..<100), selection: "50")
    #expect(stage.list.visibleRect.minY > 0)
    #expect(stage.list.visibleRect.intersects(NSRect(x: 0, y: 50 * 28, width: 300, height: 28)))
    let before = stage.list.visibleRect.minY
    stage.list.show(rows(-10..<100), key: "items", selection: "50")
    #expect(stage.list.visibleRect.minY == before + 10 * 28)
    stage.list.show(rows(0..<5), key: "others", selection: nil)
    #expect(stage.list.visibleRect.minY == 0)
    stage.list.show(rows(-10..<100), key: "items", selection: "50")
    #expect(stage.list.visibleRect.minY == before + 10 * 28)
}

@Test @MainActor func selectionThatArrivesWithItsRowsComesIntoView() {
    // The row was chosen before its list was read, as when a file is opened from outside.
    let stage = Stage(rows(0..<3), selection: "42")
    #expect(stage.list.visibleRect.minY == 0)
    stage.list.show(rows(0..<60), key: "items", selection: "42")
    let place = stage.list.visibleRect
    #expect(place.minY > 0 && place.intersects(NSRect(x: 0, y: 42 * 28, width: 300, height: 28)))

    // More rows around a selection that is in the list already leave the place alone.
    stage.list.show(rows(0..<20), key: "items", selection: "5")
    let before = stage.list.visibleRect.minY
    stage.list.show(rows(0..<90), key: "items", selection: "5")
    #expect(stage.list.visibleRect.minY == before)

    // So does a row that was seen and returns, as when the folder around a file is closed and opened again.
    stage.list.show(rows(0..<90), key: "items", selection: "70")
    #expect(stage.list.visibleRect.minY > before)
    stage.list.show(rows(0..<4), key: "items", selection: "70")
    stage.list.show(rows(0..<90), key: "items", selection: "70")
    #expect(stage.list.visibleRect.minY == 0)
}

@Test @MainActor func refreshKeepsTheAccessibleElementOfARow() throws {
    let stage = Stage(rows(0..<3), selection: "1")
    let element = try #require(stage.list.accessibilityChildren()?[1] as? NSAccessibilityElement)
    #expect(element.isAccessibilitySelected())
    stage.list.show(
        [Row(id: "new", title: .init(text: "New"))] + [Row(id: "1", title: .init(text: "Renamed"))], key: "items",
        selection: "new")
    #expect(stage.list.accessibilityChildren()?[1] as? NSAccessibilityElement === element)
    #expect(element.accessibilityLabel() == "Renamed")
    #expect(!element.isAccessibilitySelected())
    #expect(element.accessibilityPerformPress())
    #expect(stage.chosen == ["1"])
}

@Test @MainActor func textMeasuredOutsideDrawingKeepsTheColorsOfTheView() async throws {
    let light = try #require(NSAppearance(named: .aqua))
    let dark = try #require(NSAppearance(named: .darkAqua))
    let scroll = ListScrollView()
    scroll.appearance = dark
    scroll.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
    scroll.tile()
    let list = scroll.list
    func brightness(of text: String) throws -> CGFloat {
        let title = Row.Piece(text: text, color: Theme.text, font: .systemFont(ofSize: 40, weight: .black))
        light.performAsCurrentDrawingAppearance {
            list.show(
                [Row(id: text, title: title, lines: 2, details: [.init(text: text)])], key: "items", selection: nil)
        }
        let bitmap = try #require(list.bitmapImageRepForCachingDisplay(in: list.bounds))
        list.cacheDisplay(in: list.bounds, to: bitmap)
        let y = 18 * bitmap.pixelsHigh / Int(list.bounds.height)
        let colors = (0..<bitmap.pixelsWide).compactMap { bitmap.colorAt(x: $0, y: y) }
        return colors.map { $0.brightnessComponent * $0.alphaComponent }.max() ?? 0
    }
    _ = try brightness(of: "MMMM")
    #expect(try brightness(of: "WWWW") > 0.8)

    let canvas = Canvas(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    canvas.appearance = dark
    canvas.fit(600)
    canvas.present(try await book([.commit(1)]))
    light.performAsCurrentDrawingAppearance {
        _ = canvas.hit(NSPoint(x: 200, y: canvas.tops[1] + Metrics.header + 4))
    }
    let line = try #require(canvas.fragments.values.first?.first?.text)
    let run = try #require((CTLineGetGlyphRuns(line) as? [CTRun])?.first)
    let attributes = CTRunGetAttributes(run) as? [CFString: Any]
    let color = try #require(attributes?[kCTForegroundColorAttributeName])
    #expect(NSColor(cgColor: color as! CGColor)?.brightnessComponent ?? 0 > 0.8)
}

@Test @MainActor func openedFieldTakesTheKeyboardFromTheCode() {
    final class Code: NSView { override var acceptsFirstResponder: Bool { true } }
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    let code = Code(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    window.contentView = code
    #expect(window.makeFirstResponder(code))
    var text = ""
    var commands: [Selector] = []
    let field = NSHostingView(
        rootView: FilterField(
            prompt: "Find",
            text: Binding {
                text
            } set: {
                text = $0
            }, takesFocus: true
        ) { command in
            commands.append(command)
            return true
        })
    field.frame = NSRect(x: 0, y: 0, width: 200, height: 30)
    code.addSubview(field)
    field.layoutSubtreeIfNeeded()
    let editor = window.firstResponder as? NSTextView
    #expect(editor?.isFieldEditor == true)
    editor?.insertText("#75", replacementRange: NSRange(location: NSNotFound, length: 0))
    #expect(text == "#75")
    editor?.doCommand(by: #selector(NSResponder.insertNewline))
    #expect(commands == [#selector(NSResponder.insertNewline)])
}

@Test @MainActor func modifiersChooseSeveralRows() throws {
    let stage = Stage(rows(0..<6), selection: "1")
    try stage.click(3, .command)
    #expect(stage.picks == [.one])
    stage.list.isMultiple = true
    try stage.click(3, .command)
    try stage.click(5, .shift)
    try stage.click(2)
    try stage.press(.downArrow, .shift)
    try stage.press(.upArrow)
    #expect(stage.chosen == ["3", "3", "5", "2", "2", "0"])
    #expect(stage.picks == [.one, .toggle, .extend, .one, .extend, .one])
}

@Test @MainActor func everyChosenRowIsAccessibleAsSelected() throws {
    let stage = Stage(rows(0..<4), selection: "1")
    let elements = try #require(stage.list.accessibilityChildren() as? [NSAccessibilityElement])
    #expect(elements.map { $0.isAccessibilitySelected() } == [false, true, false, false])
    stage.list.show(stage.list.rows, key: "items", selection: "3", marked: ["0", "1", "3"])
    #expect(elements.map { $0.isAccessibilitySelected() } == [true, true, false, true])
}

@Test @MainActor func accessibleRowsStandWhereTheyAreDrawn() throws {
    let stage = Stage(rows(0..<3))
    let elements = try #require(stage.list.accessibilityChildren() as? [NSAccessibilityElement])
    let top = stage.window.convertToScreen(
        stage.list.convert(NSRect(x: 0, y: 0, width: stage.list.bounds.width, height: 28), to: nil))
    #expect(elements[0].accessibilityFrame() == top)
    #expect(elements[1].accessibilityFrame() == top.offsetBy(dx: 0, dy: -28))
}

@Test @MainActor func leadingRowComesIntoViewWithWhatFollows() {
    var items = rows(0..<30)
    items[20].leads = true
    let stage = Stage(items)
    stage.list.show(items, key: "items", selection: "12")
    let bottom = stage.scroll.documentVisibleRect.maxY
    #expect(bottom == 370)
    stage.list.show(items, key: "items", selection: "20")
    let top = stage.scroll.documentVisibleRect.minY
    #expect(top == 554)
}

@Test @MainActor func draggedRowIsDroppedBetweenItsNeighbours() throws {
    var items = [Row.caption("Projects", above: "0")] + rows(0..<4) + [Row(id: "last", title: .init(text: "Last"))]
    for index in 1...4 { items[index].isMovable = true }
    let stage = Stage(items)
    var moves: [String] = []
    stage.list.onMove = { id, before in moves.append("\(id) before \(before ?? "the end")") }
    func top(_ row: Int) -> CGFloat { stage.list.accessibilityChildren().map { _ in 30 + CGFloat(row) * 28 } ?? 0 }

    func order() -> String { stage.list.rows.filter(\.isMovable).map(\.id).joined() }

    // A row is pressed where it is seen, so each drag starts once the rows of the one before have come to rest.
    func drag(_ row: Int, to y: CGFloat) throws {
        try stage.drag(row, to: y)
        stage.rest()
    }

    try drag(1, to: top(2) + 20)
    #expect(moves == ["0 before 3"] && order() == "1203")
    try drag(1, to: top(3) + 100)
    #expect(moves.last == "1 before the end" && order() == "2031")
    try drag(4, to: 2)
    #expect(moves.last == "1 before 2" && order() == "1203")
    #expect(moves.count == 3)

    try drag(2, to: top(1) + 20)
    try drag(2, to: top(1) + 3)
    try drag(2, to: top(1) + 14 + 3)
    #expect(moves.count == 3 && order() == "1203")
    #expect(stage.chosen.isEmpty)
    #expect(stage.list.rows.first?.isCaption == true && stage.list.rows.last?.id == "last")
}

@Test @MainActor func onlyMovableRowsFollowThePointer() throws {
    var items = rows(0..<4)
    items[1].isMovable = true
    items[2].isMovable = true
    let stage = Stage(items)
    var moves = 0
    stage.list.onMove = { _, _ in moves += 1 }
    try stage.drag(0, to: 80)
    #expect(moves == 0 && !stage.list.isDragging)
    try stage.drag(1, to: 80, release: false)
    #expect(stage.list.isDragging)
    stage.list.cancelOperation(nil)
    #expect(!stage.list.isDragging)
    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 80))
    #expect(moves == 0)

    stage.list.onMove = nil
    try stage.drag(1, to: 80, release: false)
    #expect(!stage.list.isDragging)
}

@Test @MainActor func tileShowsThePictureOfTheProject() throws {
    let picture = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
        NSColor.systemRed.setFill()
        rect.fill()
        return true
    }
    let data = try #require(
        picture.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap {
            NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
        })
    let emblem = try #require(Emblem.of(data))
    #expect(Emblem.of(data) === emblem && emblem.tone == nil)
    let stage = Stage([
        Row(id: "a", title: .init(text: "With"), icon: .init(isTile: true, emblem: emblem), iconWidth: 20),
        Row(id: "b", title: .init(text: "Without"), icon: .init(isTile: true), iconWidth: 20),
    ])
    let list = stage.list
    let bitmap = try #require(list.bitmapImageRepForCachingDisplay(in: list.bounds))
    list.cacheDisplay(in: list.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / list.bounds.width
    func color(_ row: CGFloat) -> NSColor? { bitmap.colorAt(x: Int(28 * scale), y: Int((row * 28 + 14) * scale)) }
    #expect(try #require(color(0)).redComponent > 0.8 && #require(color(0)).greenComponent < 0.4)
    #expect(try #require(color(1)).alphaComponent < 0.3)
}

@Test @MainActor func logoThatWouldVanishGetsABacking() throws {
    func mark(_ color: NSColor, isSolid: Bool) throws -> Data {
        let picture = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            color.setFill()
            (isSolid ? rect : rect.insetBy(dx: 10, dy: 4)).fill()
            return true
        }
        return try #require(
            picture.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap {
                NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
            })
    }
    #expect(Emblem.of(try mark(.black, isSolid: false))?.tone == .dark)
    #expect(Emblem.of(try mark(.white, isSolid: false))?.tone == .light)
    #expect(Emblem.of(try mark(.systemBlue, isSolid: false))?.tone == nil)
    #expect(Emblem.of(try mark(.black, isSolid: true))?.tone == nil)
    #expect(Emblem.of(Data("not a picture".utf8)) == nil)
}

@Test @MainActor func meterAddsRoomUnderATallRow() throws {
    let plain = Row(id: "plain", title: .init(text: "Tree"), details: [.init(text: "path")])
    var measured = Row(id: "measured", title: .init(text: "Tree"), details: [.init(text: "path")])
    measured.meter = Row.Meter(
        parts: [.init(color: .systemRed, share: 0.5), .init(color: .systemBlue, share: 0.25)], label: "1.20 GB")
    let stage = Stage([measured, plain])
    let elements = try #require(stage.list.accessibilityChildren() as? [NSAccessibilityElement])
    #expect(elements.map { $0.accessibilityFrame().height } == [72, 56])
    #expect(elements[0].accessibilityLabel() == "Tree, path, 1.20 GB")
    let list = stage.list
    let bitmap = try #require(list.bitmapImageRepForCachingDisplay(in: list.bounds))
    list.cacheDisplay(in: list.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / list.bounds.width
    func color(_ x: CGFloat) -> NSColor? { bitmap.colorAt(x: Int(x * scale), y: Int(57 * scale)) }
    let track = list.bounds.width - 36 - 66
    #expect(try #require(color(18 + track * 0.25)).redComponent > 0.7)
    #expect(try #require(color(18 + track * 0.6)).blueComponent > 0.7)
    #expect(try #require(color(18 + track * 0.9)).alphaComponent < 0.3)
}

@MainActor private func movable(_ count: Int) -> [Row] {
    rows(0..<count).map { row in
        var row = row
        row.isMovable = true
        return row
    }
}

@Test @MainActor func movableRowIsChosenWhenItIsLetGo() throws {
    var items = movable(3)
    items[2].isMovable = false
    let stage = Stage(items)
    stage.list.onMove = { _, _ in }
    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 14))
    #expect(stage.chosen.isEmpty && stage.list.pressed == "0")
    stage.list.mouseDragged(with: try stage.mouse(.leftMouseDragged, at: 16))
    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 16))
    #expect(stage.chosen == ["0"] && stage.list.pressed == nil)

    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 70))
    #expect(stage.chosen == ["0", "2"])
    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 70))
    #expect(stage.chosen == ["0", "2"])

    try stage.drag(1, to: 4)
    #expect(stage.chosen == ["0", "2"] && stage.list.rows.map(\.id) == ["1", "0", "2"])
}

@Test @MainActor func rowsGlideWhileOneIsDraggedPastThem() throws {
    let stage = Stage(movable(5))
    var moves: [String] = []
    stage.list.onMove = { id, before in moves.append("\(id) before \(before ?? "the end")") }
    let others = ["1", "2", "3", "4"]
    var furthest: CGFloat = 0
    var last = others.map { stage.list.top(of: $0) }
    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 14))
    var before = stage.list.top(of: "0")
    for step in 1...90 {
        let y = 14 + CGFloat(step)
        try stage.slide(to: y)
        // The row never jumps, and once it has made up for the first few points it is held where it was pressed.
        let top = stage.list.top(of: "0")
        #expect(top >= before && top - before < 2.5 && top <= y - 14 + 0.01)
        if step > 40 { #expect(abs(top - (y - 14)) < 0.01) }
        before = top
        let now = others.map { stage.list.top(of: $0) }
        furthest = max(furthest, zip(now, last).map { abs($0 - $1) }.max() ?? 0)
        last = now
    }
    for _ in 0..<60 {
        try stage.slide(to: 104)
        let now = others.map { stage.list.top(of: $0) }
        furthest = max(furthest, zip(now, last).map { abs($0 - $1) }.max() ?? 0)
        last = now
    }
    #expect(stage.list.isDragging && stage.list.lift > 0.9)
    #expect(furthest > 0.5 && furthest < 5)
    #expect(stage.list.top(of: "1") < 1 && stage.list.top(of: "3") < 57 && stage.list.top(of: "4") == 112)

    let held = stage.list.top(of: "0")
    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 104))
    #expect(moves == ["0 before 4"] && stage.list.rows.map(\.id) == ["1", "2", "3", "0", "4"])
    #expect(abs(stage.list.top(of: "0") - held) < 0.01)
    #expect(zip(others, last).allSatisfy { abs(stage.list.top(of: $0) - $1) < 0.01 })
    #expect(stage.list.isAnimating)
    #expect(stage.settle(watching: ["0"] + others) < 5)
    #expect(!stage.list.isAnimating && stage.list.lift == 0)
    #expect((["1", "2", "3", "0", "4"]).map { stage.list.top(of: $0) } == [0, 28, 56, 84, 112])
}

@Test @MainActor func cancelledDragGlidesBack() throws {
    let stage = Stage(movable(4))
    var moves = 0
    stage.list.onMove = { _, _ in moves += 1 }
    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 14))
    for step in 1...60 { try stage.slide(to: 14 + CGFloat(step)) }
    let held = stage.list.top(of: "0")
    stage.list.cancelOperation(nil)
    #expect(!stage.list.isDragging && abs(stage.list.top(of: "0") - held) < 0.01)
    #expect(stage.settle(watching: ["0", "1", "2", "3"]) < 5)
    #expect(moves == 0 && (0..<4).map { stage.list.top(of: String($0)) } == [0, 28, 56, 84])
}

@Test @MainActor func rowsThatAreShownAgainStayInTheHandAndOnTheirWay() throws {
    func renamed(_ order: [Int], _ name: String) -> [Row] {
        order.map { index in
            var row = Row(id: String(index), title: .init(text: index == 3 ? name : "Row \(index)"))
            row.isMovable = true
            return row
        }
    }
    let stage = Stage(movable(4))
    stage.list.onMove = { _, _ in }
    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 14))
    stage.list.show(renamed([0, 1, 2, 3], "Counted"), key: "items", selection: nil)
    #expect(stage.list.pressed == "0")
    for step in 1...60 { try stage.slide(to: 14 + CGFloat(step)) }
    var held = stage.list.top(of: "0")
    stage.list.show(renamed([0, 1, 2, 3], "Counted again"), key: "items", selection: nil)
    #expect(stage.list.isDragging && stage.list.top(of: "0") == held)

    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 74))
    #expect(stage.list.rows.map(\.id) == ["1", "2", "0", "3"])
    held = stage.list.top(of: "0")
    stage.list.show(renamed([1, 2, 0, 3], "Moved"), key: "items", selection: nil)
    #expect(stage.list.isAnimating && stage.list.top(of: "0") == held)

    // The owner puts the rows in another order than the one they were left in. Nothing jumps to its new place.
    let seen = ["0", "1", "2", "3"].map { stage.list.top(of: $0) }
    stage.list.show(renamed([1, 0, 2, 3], "Sorted"), key: "items", selection: nil)
    #expect(zip(["0", "1", "2", "3"], seen).allSatisfy { abs(stage.list.top(of: $0) - $1) < 0.01 })
    #expect(stage.settle(watching: ["0", "1", "2", "3"]) < 5)
    #expect(["1", "0", "2", "3"].map { stage.list.top(of: $0) } == [0, 28, 56, 84])

    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 14))
    for step in 1...30 { try stage.slide(to: 14 + CGFloat(step)) }
    stage.list.show(renamed([0, 1, 2], "Gone"), key: "items", selection: nil)
    #expect(!stage.list.isDragging && stage.list.pressed == nil)
    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 44))
    #expect(stage.chosen.isEmpty && stage.list.rows.map(\.id) == ["0", "1", "2"])
}

@Test @MainActor func rowInHandResistsBeyondItsNeighbours() throws {
    var items = movable(4)
    items[3].isMovable = false
    let stage = Stage(items)
    stage.list.onMove = { _, _ in }
    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 14))
    for step in 1...40 { try stage.slide(to: 14 + CGFloat(step) * 4) }
    let top = stage.list.top(of: "0")
    #expect(top > 56 && top < 90)
    try stage.slide(to: 400)
    #expect(stage.list.top(of: "0") > top && stage.list.top(of: "0") < 100)
}

@Test func springSettlesOnItsTargetAndKeepsItsSpeedWhenRedirected() {
    var spring = Spring(value: 0, target: 100)
    var steps: [CGFloat] = []
    for frame in 0..<240 {
        if frame == 12 { spring.target = -40 }
        let before = spring.value
        spring.advance(by: 1.0 / 120)
        steps.append(spring.value - before)
    }
    #expect(steps[12] > 0 && steps[12] < steps[11])
    #expect(spring.isSettled && spring.value == -40)

    var thrown = Spring(value: 0, target: 0, damping: 0.85)
    thrown.velocity = 600
    var reach: CGFloat = 0
    for _ in 0..<240 {
        thrown.advance(by: 1.0 / 120)
        reach = max(reach, thrown.value)
    }
    #expect(reach > 8 && thrown.isSettled && thrown.value == 0)

    var coarse = Spring(value: 0, target: 100)
    for _ in 0..<12 { coarse.advance(by: 1.0 / 30) }
    var fine = Spring(value: 0, target: 100)
    for _ in 0..<48 { fine.advance(by: 1.0 / 120) }
    #expect(abs(coarse.value - fine.value) < 0.01 && !fine.isSettled)
}

@Test @MainActor func heldProjectFollowsClipAndDropsWhereItIsShown() throws {
    let stage = Stage(movable(30))
    var moves: [String] = []
    stage.list.onMove = { id, next in moves.append("\(id) before \(next ?? "-")") }
    try stage.drag(0, to: 74, release: false)
    let released = try stage.mouse(.leftMouseUp, at: 74)
    let top = stage.list.top(of: "0")
    stage.scroll.contentView.scroll(to: NSPoint(x: 0, y: 128))
    #expect(stage.list.top(of: "0") == top + 128)
    stage.list.mouseUp(with: released)
    #expect(moves == ["0 before 7"])
}

@Test @MainActor func projectPressCancelsOnExitOrScrollingAway() throws {
    let stage = Stage(movable(30))
    stage.list.onMove = { _, _ in Issue.record("Unexpected move") }
    try stage.click(0)
    let release = try stage.mouse(.leftMouseUp, at: 14)
    stage.scroll.contentView.scroll(to: NSPoint(x: 0, y: 128))
    stage.list.mouseUp(with: release)
    #expect(stage.chosen.isEmpty)
    stage.scroll.contentView.scroll(to: .zero)
    try stage.click(0)
    let outside = try #require(
        NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: -25, y: release.locationInWindow.y), modifierFlags: [],
            timestamp: 0,
            windowNumber: stage.window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
    stage.list.mouseUp(with: outside)
    #expect(stage.chosen.isEmpty)
}

@Test @MainActor func projectDragCancellationPrecedesSearchAndNeverMovesOnRelease() async throws {
    try await withStore { store in
        let reader = browser(Fixture(), store)
        reader.beginSearch()
        let stage = Stage(movable(10), deferred: false)
        var moves = 0
        stage.list.onMove = { _, _ in moves += 1 }
        for action in 0..<4 {
            try stage.drag(0, to: 74, release: false)
            try #require(stage.list.isDragging)
            switch action {
            case 0:
                let event = try #require(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: stage.window.windowNumber,
                        context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false,
                        keyCode: 53))
                try #require(event.window === stage.window)
                try #require(stage.window.firstResponder === stage.list)
                #expect(reader.handle(event))
                #expect(reader.isSearching)
            case 1: stage.window.makeFirstResponder(nil)
            case 2: NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: stage.window)
            default: stage.list.isEnabled = false
            }
            #expect(!stage.list.isDragging)
            stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 74))
        }
        #expect(moves == 0 && stage.chosen.isEmpty)
    }
}

@Test @MainActor func fileHeaderCannotToggleAnotherFileOnRelease() throws {
    let header = FileHeader(frame: NSRect(x: 0, y: 0, width: 500, height: Metrics.header))
    let first = Block(.fixture("first.swift"), owner: "one")
    let second = Block(.fixture("first.swift"), owner: "two")
    var toggles = 0
    let down = try #require(
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 50, y: 20), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    let up = try #require(
        NSEvent.mouseEvent(
            with: .leftMouseUp, location: down.locationInWindow, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    header.show(first, isPinned: false) { _ in toggles += 1 }
    header.mouseDown(with: down)
    header.show(second, isPinned: false) { _ in toggles += 1 }
    header.mouseDragged(with: down)
    header.mouseUp(with: up)
    #expect(toggles == 0)
    header.mouseDown(with: down)
    header.mouseUp(with: up)
    #expect(toggles == 1)
}

@Test @MainActor func projectDragScrollContinuesWhileHeldAndStopsAfterRelease() throws {
    let stage = Stage(movable(40))
    stage.list.onMove = { _, _ in }
    try stage.drag(0, to: stage.scroll.contentSize.height + 25, release: false)
    let start = stage.scroll.contentView.bounds.minY
    for _ in 0..<30 { _ = stage.list.advanceDragScroll(by: 1 / 60) }
    let moved = stage.scroll.contentView.bounds.minY
    #expect(moved > start + 100)
    try stage.slide(to: moved + 90)
    #expect(!stage.list.advanceDragScroll(by: 1 / 60))
    try stage.slide(to: moved - 30)
    for _ in 0..<30 { _ = stage.list.advanceDragScroll(by: 1 / 60) }
    #expect(stage.scroll.contentView.bounds.minY < moved - 100)
    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 60))
    #expect(!stage.list.advanceDragScroll(by: 1 / 60))
}

@Test @MainActor func rowComesToTheHandWhenTheFirstSampleIsFarAway() throws {
    let stage = Stage(movable(8))
    var moves: [String] = []
    stage.list.onMove = { id, before in moves.append("\(id) before \(before ?? "the end")") }
    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 14))
    stage.list.mouseDragged(with: try stage.mouse(.leftMouseDragged, at: 110))
    #expect(stage.list.isDragging && stage.list.top(of: "0") == 0)
    var (last, furthest): (CGFloat, CGFloat) = (0, 0)
    var isCovering = true
    for _ in 0..<60 {
        stage.list.advance(by: 1.0 / 120)
        furthest = max(furthest, stage.list.top(of: "0") - last)
        last = stage.list.top(of: "0")
        // The card covers the rows it passes before it has had the time to rise.
        isCovering = isCovering && (last < 12 || stage.list.lift == 1)
    }
    #expect(last == 96)
    #expect(furthest > 0.5 && furthest < 12)
    #expect(isCovering)
    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 110))
    #expect(moves == ["0 before 4"])
    #expect(stage.settle(watching: ["0"]) < 5 && stage.list.top(of: "0") == 84)
}

@Test @MainActor func listThatMovesUnderARestingPointerIsNoDrag() throws {
    let stage = Stage(movable(30))
    stage.list.onMove = { _, _ in Issue.record("Unexpected move") }
    let down = try stage.mouse(.leftMouseDown, at: 14)
    stage.list.mouseDown(with: down)
    // A small move of the list leaves the row under the pointer, which can still take it or choose it.
    stage.scroll.contentView.scroll(to: NSPoint(x: 0, y: 6))
    #expect(stage.list.pressed == "0")
    stage.scroll.contentView.scroll(to: NSPoint(x: 0, y: 96))
    #expect(stage.list.pressed == nil)
    let aside = NSPoint(x: down.locationInWindow.x + 1, y: down.locationInWindow.y)
    for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
        let event = try #require(
            NSEvent.mouseEvent(
                with: type, location: aside, modifierFlags: [], timestamp: 0, windowNumber: stage.window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        if type == .leftMouseUp { stage.list.mouseUp(with: event) } else { stage.list.mouseDragged(with: event) }
        #expect(!stage.list.isDragging)
    }
    #expect(stage.chosen.isEmpty)
}

@Test @MainActor func rowOnItsWayIsPressedWhereItIsSeen() throws {
    let stage = Stage(movable(8))
    stage.list.onMove = { _, _ in Issue.record("Unexpected move") }
    var target = ""
    stage.list.makeMenu = { id in
        target = id
        return NSMenu()
    }
    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 14))
    for step in 1...50 { try stage.slide(to: 14 + CGFloat(step) * 2) }
    stage.list.cancelOperation(nil)
    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: 114))
    for _ in 0..<4 { stage.list.advance(by: 1.0 / 120) }
    let seen = stage.list.top(of: "0")
    #expect(seen > 60)
    _ = stage.list.menu(for: try stage.mouse(.rightMouseDown, at: seen + 14))
    #expect(target == "0")
    // The pressed row stops under the pointer, however long the press takes, and goes home once it is chosen.
    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: seen + 14))
    for _ in 0..<24 { stage.list.advance(by: 1.0 / 120) }
    #expect(stage.list.top(of: "0") == seen && stage.list.pressed == "0")
    stage.list.mouseUp(with: try stage.mouse(.leftMouseUp, at: seen + 14))
    #expect(stage.chosen == ["0"])
    #expect(stage.settle(watching: ["0"]) < 8)
    #expect(stage.list.top(of: "0") == 0 && stage.list.lift == 0 && !stage.list.isAnimating)
}

@Test @MainActor func rowInTheAirKeepsItsCardUntilItIsNearlyHome() throws {
    let stage = Stage(movable(8))
    stage.list.onMove = { _, _ in Issue.record("Unexpected move") }
    stage.list.mouseDown(with: try stage.mouse(.leftMouseDown, at: 14))
    for step in 1...60 { try stage.slide(to: 14 + CGFloat(step) * 2) }
    stage.list.cancelOperation(nil)
    var lifts: [(away: CGFloat, lift: CGFloat)] = []
    for _ in 0..<240 {
        stage.list.advance(by: 1.0 / 120)
        lifts.append((stage.list.top(of: "0"), stage.list.lift))
    }
    #expect(lifts.filter { $0.away > 12 }.allSatisfy { $0.lift > 0.9 })
    #expect(lifts.last?.lift == 0 && !stage.list.isAnimating)
}
