import AppKit
import Testing

import class SwiftUI.NSHostingController

@testable import BetterGitApp
@testable import BetterGitCore

private let lines = 60

private func patch(_ name: String) -> String {
    "@@ -1,\(lines) +1,\(lines) @@\n"
        + (1...lines).map { "-old\($0)(\(name))\n+new\($0)(\(name))\n" }.joined()
}

private func note(_ line: Int, _ explanation: String = "Runs before the request.", side: Side = .right) -> ReviewSegment
{
    let quote = (side == .left ? "old" : "new") + String(line)
    return ReviewSegment(
        side: side, line: line, endLine: line, start: 0, end: quote.count, quote: quote, explanation: explanation)
}

private func connected(_ from: ReviewSegment, with to: ReviewSegment, in path: String) -> ReviewSegment {
    var from = from
    from.related = ReviewLink(path: path, side: to.side, line: to.line, quote: to.quote)
    return from
}

@MainActor private final class Desk {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 820, height: 480))
    let canvas: Canvas
    let page: Page

    init(_ paths: [String]) async throws {
        canvas = Canvas(frame: scroll.bounds)
        scroll.documentView = canvas
        canvas.fit(820)
        var backend = Fixture(compare: { _ in .fixture(paths.map { .fixture($0, lines, lines) }) })
        backend.patch = { patch($0.path) }
        let book = try await book([.commit(1)], backend)
        page = try #require(book.page)
        canvas.present(book)
        let canvas = canvas
        try await reach { canvas.blocks.allSatisfy { !$0.isPending } }
        canvas.relayout(keeping: .init())
    }

    func block(_ path: String) throws -> Block { try #require(canvas.blocks.first { $0.path == path }) }

    func write(_ notes: [String: [ReviewSegment]], sieve: Sieve = Sieve()) {
        canvas.apply(
            Style(), sieve: sieve,
            notes: Dictionary(
                uniqueKeysWithValues: notes.map { path, segments in
                    (
                        "\(page.subject.id)\n\(path)",
                        Insight.Note(path: path, tier: 1, comment: "Read this.", segments: segments)
                    )
                }))
    }

    // The note whose code is marked, and how far under the header of its file that code stands.
    var place: String? {
        canvas.reviewLocation?.note.map { note in
            "\(note.block.split(separator: "\n").last ?? "") \(note.place.quote)"
        }
    }

    func settle() { for _ in 0..<400 where canvas.isGliding { canvas.glide(by: 1.0 / 120) } }

    func top(of line: Int, in path: String) throws -> CGFloat {
        let block = try block(path)
        let index = try #require(canvas.blocks.firstIndex { $0 === block })
        let diff = try #require(block.diff)
        let layout = try #require(block.layout(canvas.metrics))
        let place = try #require(diff.lines.firstIndex { $0.new == line && $0.kind == .added })
        return canvas.tops[index] + layout.top(of: try #require(layout.row(of: place))) - canvas.visible.minY
    }
}

@Test @MainActor func aNoteStaysFoldedWhileAgentRewordsAndConnectsIt() throws {
    let block = Block(path: "a.swift", owner: "owner", content: .ready(Diff(patch: patch("a"), path: "a.swift")))
    func write(_ segments: [ReviewSegment]) {
        block.annotate(.init(path: block.path, tier: 1, comment: "", segments: segments))
    }
    let first = note(4)
    let second = note(9)
    write([first, second])
    #expect(!block.isFolded(first) && block.measureAnnotation(second, height: 210))
    block.foldAnnotation(first, folded: true)
    let reworded = connected(note(4, "Runs after the request."), with: second, in: "a.swift")
    write([reworded, second, note(20)])
    #expect(block.isFolded(reworded) && !block.isFolded(second))
    #expect(block.annotations.map(\.segment.explanation).contains("Runs after the request."))
    // What was measured is still true, so the code below does not move for a moment.
    #expect(!block.measureAnnotation(second, height: 210))
    // Agent starts over and the earlier notes come back.
    write([])
    write([first])
    #expect(block.isFolded(first))
}

@Test @MainActor func connectedNotesLeadToEachOtherAcrossFiles() async throws {
    let desk = try await Desk(["start.swift", "stop.swift"])
    let canvas = desk.canvas
    let (start, stop) = (note(12), note(48, side: .left))
    let from = connected(start, with: stop, in: "stop.swift")
    let to = connected(stop, with: start, in: "start.swift")
    desk.write(["start.swift": [from], "stop.swift": [to]])
    let (first, second) = (try desk.block("start.swift"), try desk.block("stop.swift"))
    let places = try [first, second].map { block in try #require(canvas.blocks.firstIndex { $0 === block }) }
    #expect(canvas.reach(from: from, in: places[0]) == .below && canvas.reach(from: to, in: places[1]) == .above)

    // The file at the other end was read already, and its note was folded. It is there to be read again.
    second.foldAnnotation(to, folded: true)
    second.isCollapsed = true
    canvas.relayout(keeping: canvas.position())
    canvas.follow(linkOf: from, in: first)
    #expect(desk.place == "stop.swift old48" && !second.isCollapsed && !second.isFolded(to))
    #expect(canvas.reviewLocation?.side == .left)

    // The same key goes back and forth.
    canvas.followLink()
    #expect(desk.place == "start.swift new12")
    canvas.followLink()
    #expect(desk.place == "stop.swift old48")
    desk.settle()

    // Once the mark is gone, it is the connected note in sight that leads on.
    canvas.clearReviewLocation()
    canvas.followLink()
    #expect(desk.place == "start.swift new12")
    canvas.present(nil)
}

@Test @MainActor func aConnectionWithinAFileKnowsItsWay() async throws {
    let desk = try await Desk(["a.swift"])
    let (first, last) = (note(8), note(52))
    let (from, to) = (connected(first, with: last, in: "a.swift"), connected(last, with: first, in: "a.swift"))
    desk.write(["a.swift": [to, from]])
    let index = try #require(desk.canvas.blocks.firstIndex { $0.path == "a.swift" })
    #expect(desk.canvas.reach(from: from, in: index) == .below && desk.canvas.reach(from: to, in: index) == .above)
    // The other note was taken back. What is left does not lead anywhere.
    desk.write(["a.swift": [from]])
    #expect(desk.canvas.reach(from: from, in: index) == nil)
    desk.canvas.followLink()
    #expect(desk.place == nil)
    desk.canvas.present(nil)
}

@Test @MainActor func aConnectionIntoAHiddenFileSaysSoAndGoesNowhere() async throws {
    let desk = try await Desk(["rates.ts", "rates.test.ts"])
    let canvas = desk.canvas
    let (code, test) = (note(5), note(6))
    let from = connected(code, with: test, in: "rates.test.ts")
    let notes = ["rates.ts": [from], "rates.test.ts": [connected(test, with: code, in: "rates.ts")]]
    desk.write(notes)
    let index = try #require(canvas.blocks.firstIndex { $0.path == "rates.ts" })
    #expect(canvas.reach(from: from, in: index) == .below)
    desk.write(notes, sieve: Sieve(categories: [.tests]))
    #expect(canvas.reach(from: from, in: index) == .hidden)
    canvas.scroll(toY: canvas.tops[index])
    let place = canvas.visible.minY
    canvas.followLink()
    canvas.follow(linkOf: from, in: canvas.blocks[index])
    #expect(desk.place == nil && canvas.visible.minY == place)
    canvas.present(nil)
}

@Test @MainActor func notesThatArriveLeaveTheReaderInPlace() async throws {
    let desk = try await Desk(["a.swift", "b.swift"])
    let canvas = desk.canvas
    desk.write(["b.swift": [note(30)]])
    canvas.follow(note(30), in: try desk.block("b.swift").id)
    desk.settle()
    let top = try desk.top(of: 30, in: "b.swift")
    #expect(desk.place == "b.swift new30" && top == 56)

    // Others come in above and below, and this one is worded anew. The code stays where it is and stays marked.
    desk.write(["a.swift": [note(3), note(40)], "b.swift": [note(2), note(30, "Holds the lock."), note(55)]])
    let after = try desk.top(of: 30, in: "b.swift")
    #expect(desk.place == "b.swift new30" && abs(after - top) < 0.5)
    desk.write(["a.swift": [note(3)]])
    #expect(canvas.reviewLocation == nil)
    canvas.present(nil)
}

@Test @MainActor func aNoteIsStillReachedWhenOthersArriveBeforeItsFile() async throws {
    let desk = try await Desk(["a.swift", "b.swift"])
    let canvas = desk.canvas
    let block = try desk.block("b.swift")
    let diff = try #require(block.diff)
    block.show(.loading)
    desk.write(["b.swift": [note(30)]])
    canvas.follow(note(30), in: block.id)
    #expect(canvas.reviewLocation == nil && canvas.pendingSegment != nil)
    desk.write(["a.swift": [note(3)], "b.swift": [note(30, "Holds the lock.")]])
    #expect(canvas.pendingSegment != nil)
    block.show(.ready(diff))
    desk.page.onUpdate?(.block(block))
    try await reach { desk.place == "b.swift new30" }
    desk.settle()
    let top = try desk.top(of: 30, in: "b.swift")
    #expect(abs(top - 56) < 0.5)
    canvas.present(nil)
}

// A page that is being turned ends at the same line, whatever comes in on the way.
@Test @MainActor func notesThatArriveDoNotStopAGlide() async throws {
    let desk = try await Desk(["a.swift"])
    let canvas = desk.canvas
    func turn(_ arrival: () -> Void) -> Canvas.Position {
        canvas.scroll(toY: 300)
        canvas.turnPage(1)
        for _ in 0..<6 { canvas.glide(by: 1.0 / 120) }
        let passed = canvas.visible.minY
        #expect(canvas.isGliding && passed > 300)
        arrival()
        #expect(canvas.isGliding && canvas.visible.minY == passed)
        desk.settle()
        return canvas.position()
    }
    let usual = turn {}
    let next = turn { desk.write(["a.swift": [note(14), note(15), note(50)]]) }
    #expect(next.line == usual.line && next.offset == usual.offset)
    // Going somewhere else by hand still ends it there.
    canvas.turnPage(1)
    canvas.glide(by: 1.0 / 120)
    canvas.relayout(keeping: Canvas.Position(block: usual.block))
    #expect(!canvas.isGliding)
    canvas.present(nil)
}

@Test @MainActor func steppingReadsTheNotesInOrder() async throws {
    let desk = try await Desk(["a.swift", "b.swift", "c.swift"])
    let canvas = desk.canvas
    desk.write(["c.swift": [note(20)], "a.swift": [note(40), note(10, side: .left), note(10)], "b.swift": [note(7)]])
    canvas.scroll(toY: 0)
    var read: [String?] = []
    for _ in 0..<6 {
        canvas.step(.note, 1)
        read.append(desk.place)
    }
    #expect(
        read == [
            "a.swift old10", "a.swift new10", "a.swift new40", "b.swift new7", "c.swift new20", "c.swift new20",
        ])
    canvas.step(.note, -1)
    #expect(desk.place == "b.swift new7")

    // Whoever has read on by hand goes on from there.
    canvas.scroll(toY: canvas.tops[3] + 900)
    canvas.step(.note, -1)
    #expect(desk.place == "c.swift new20")
    canvas.scroll(toY: 0)
    canvas.step(.note, 1)
    #expect(desk.place == "a.swift old10")

    // A file that was viewed is done with.
    try await withStore { store in
        let viewed = Viewed(store: store)
        canvas.viewed = viewed
        let block = try desk.block("b.swift")
        viewed.set(true, block)
        block.isCollapsed = true
        canvas.relayout(keeping: canvas.position())
        canvas.follow(note(40), in: try desk.block("a.swift").id)
        canvas.step(.note, 1)
        #expect(desk.place == "c.swift new20" && block.isCollapsed)
    }
    canvas.present(nil)
}

@Test @MainActor func allNotesFoldAtOnceAndTheNextOnesWithThem() async throws {
    let desk = try await Desk(["a.swift", "b.swift"])
    let canvas = desk.canvas
    let (a, b) = (try desk.block("a.swift"), try desk.block("b.swift"))
    desk.write(["a.swift": [note(4)], "b.swift": [note(5)]])
    canvas.toggleNotes()
    #expect(a.isFolded(note(4)) && b.isFolded(note(5)))
    desk.write(["a.swift": [note(4), note(30)], "b.swift": [note(5)]])
    #expect(a.isFolded(note(30)))

    // Going to one opens it and no other.
    canvas.follow(note(30), in: a.id)
    #expect(!a.isFolded(note(30)) && a.isFolded(note(4)) && b.isFolded(note(5)))
    canvas.toggleNotes()
    #expect(a.isFolded(note(30)))
    canvas.toggleNotes()
    #expect(!a.isFolded(note(4)) && !a.isFolded(note(30)) && !b.isFolded(note(5)))

    // From a note itself, it is that note that stays where it was clicked.
    canvas.scroll(toY: canvas.tops[1] + 600)
    canvas.arrange()
    let top = try desk.top(of: 30, in: "a.swift")
    canvas.foldNotes(true, around: note(30), in: a)
    let after = try desk.top(of: 30, in: "a.swift")
    #expect(a.isFolded(note(4)) && abs(after - top) < 0.5)
    canvas.present(nil)
}

@Test @MainActor func theKeysGoFromNoteToNoteAndAlongAConnection() async throws {
    let desk = try await Desk(["a.swift", "b.swift"])
    let (first, last) = (note(12), note(30))
    desk.write([
        "a.swift": [connected(first, with: last, in: "b.swift")],
        "b.swift": [note(26), connected(last, with: first, in: "a.swift")],
    ])
    desk.canvas.scroll(toY: 0)
    try await withStore { store in
        let browser = browser(Fixture(), store)
        @MainActor func press(_ key: String, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            browser.handle(
                try #require(
                    NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                        context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)))
        }
        // They wait for something to read.
        #expect(try !press("a") && !press("l"))
        try await browser.openFromCLI(ReaderLaunch(repo: .fixture("one"), target: .pulls([.fixture(1)])))
        browser.canvas = desk.canvas
        #expect(try press("a") && desk.place == "a.swift new12")
        #expect(try press("l") && desk.place == "b.swift new30")
        #expect(try press("A", .shift) && desk.place == "b.swift new26")
        // Nothing is connected with that one, but its neighbour in sight is.
        #expect(try press("l") && desk.place == "a.swift new12")
    }
    desk.canvas.present(nil)
}

// The panel hangs 96 points below the top of a window that can be as small as 900 by 560.
@Test @MainActor func theKeysCanAllBeReadInTheSmallestWindow() {
    let help = NSHostingController(rootView: KeyboardHelp())
    let low = help.sizeThatFits(in: NSSize(width: 900, height: 560 - 96))
    #expect(low.width <= 900 && low.height <= 560 - 96)
    let high = help.sizeThatFits(in: NSSize(width: 900, height: 900))
    #expect(high.width < low.width && high.height > low.height)
}

@Test func onlyCodeBetweenBackticksIsSetAsCode() {
    func spans(_ text: String) -> [String] { NoteText.spans(of: text).map { $0.isCode ? "[\($0.text)]" : $0.text } }
    #expect(spans("Call `start()` before `stop()`.") == ["Call ", "[start()]", " before ", "[stop()]", "."])
    // Names and types keep every letter, and nothing becomes a link or a tag.
    for text in [
        "An Array<Int> in __init__, *p and **kwargs", "See [the docs](https://example.com) or <a href='x'>this</a>",
        "One ` alone", "", "Two `` that never end",
    ] {
        #expect(NoteText.spans(of: text).map(\.text).joined() == text)
        #expect(NoteText.spans(of: text).allSatisfy { !$0.isCode })
    }
    #expect(spans("Use ``a ` b`` here") == ["Use ", "[a ` b]", " here"])
    #expect(spans("Before:\n```swift\nlet a = 1\n```\nAfter") == ["Before:\n", "[let a = 1]", "\nAfter"])
    #expect(NoteText.opening(of: "\n The `task` outlives it.\n\nMore.") == "The task outlives it.")
    let styled = NoteText.styled("See `a` at https://example.com", size: 14)
    #expect(styled.runs.allSatisfy { $0.link == nil } && String(styled.characters) == "See a at https://example.com")
}

@Test @MainActor func theGuideListsWhatToReadAndLeavesRoutineFilesOut() async throws {
    let page = try await Page.open(
        .pull(1), backend: Fixture(compare: { _ in .fixture(["a", "b", "c", "d"].map { .fixture("\($0).swift") }) }))
    let insight = Insight(
        summary: "",
        notes: [
            .init(path: "a.swift", tier: 3, comment: "Routine."),
            .init(path: "b.swift", tier: 2, comment: "A new default."),
            .init(path: "c.swift", tier: 1, comment: "Owns the task."),
            .init(path: "d.swift", tier: 3, comment: "Routine, but for one line.", segments: [note(3)]),
            .init(path: "gone.swift", tier: 1, comment: "Not part of the change."),
        ])
    #expect(Guide.agenda(of: insight, in: page).map(\.path) == ["c.swift", "b.swift", "d.swift"])
}
