import AppKit
import Foundation
import Testing

import struct SwiftUI.AnyView
import struct SwiftUI.Text

@testable import BetterGitApp
@testable import BetterGitCore

private let before = "# Guide\n\nRun it once.\n\nWait ten minutes for the build.\n\nThe end.\n"
private let after = "# Guide\n\nRun it once.\n\nWait two minutes for the build.\n\nThe end.\n"
private let patch = """
    @@ -1,7 +1,7 @@
     # Guide
    \u{20}
     Run it once.
    \u{20}
    -Wait ten minutes for the build.
    +Wait two minutes for the build.
    \u{20}
     The end.

    """

private actor Requests {
    private(set) var seen: [String] = []
    func note(_ request: String) { seen.append(request) }
}

private func change(_ path: String, _ kind: ChangeKind = .modified, old: String? = nil, binary: Bool = false) -> Change
{
    Change(path: path, oldPath: old, kind: kind, additions: binary ? 0 : 1, deletions: binary ? 0 : 1, binary: binary)
}

private func png(_ width: Int, _ height: Int, _ color: CGColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    -> Data
{
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

private func pdf(_ pages: [String]) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 200, height: 300)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for page in pages {
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: page, attributes: [.font: NSFont.systemFont(ofSize: 20)]))
        context.textPosition = CGPoint(x: 20, y: 200)
        CTLineDraw(line, context)
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

private func file(_ kind: PreviewKind, _ data: Data, _ text: String? = nil) -> PreviewFile {
    PreviewFile(path: "file", kind: kind, data: data, text: text, byteCount: data.count)
}

private nonisolated(unsafe) var scrollKey = 0

@MainActor private func canvas(_ width: CGFloat = 900, height: CGFloat = 600, style: Style = Style()) -> Canvas {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    objc_setAssociatedObject(canvas, &scrollKey, scroll, .OBJC_ASSOCIATION_RETAIN)
    canvas.apply(style, sieve: Sieve())
    canvas.fit(width)
    return canvas
}

@MainActor private func present(_ changes: [Change], _ backend: Fixture, on canvas: Canvas) async throws -> [Block] {
    var backend = backend
    backend.compare = { _ in .fixture(changes) }
    canvas.present(try await book([.commit(1)], backend))
    try await reach { !canvas.blocks.isEmpty && canvas.blocks.allSatisfy { !$0.isPending || $0.isCollapsed } }
    canvas.relayout(keeping: .init())
    return canvas.blocks.filter(\.isFile)
}

@MainActor private func words(on canvas: Canvas) -> [String] {
    canvas.subviews.compactMap { $0 as? ProseView }.filter { !$0.isHidden }.sorted { $0.frame.minY < $1.frame.minY }
        .map(\.string)
}

private func isProse(_ block: Block) -> Bool {
    MainActor.assumeIsolated { if case .prose? = block.preview { true } else { false } }
}

@Test @MainActor func markdownOpensRenderedAndTurnsToItsSource() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try #require(try await present([change("guide.md")], Fixture(patch: { _ in patch }), on: canvas).first)
    #expect(block.isRendered && block.hasFaces && isProse(block))
    #expect(block.diff != nil && block.layout(canvas.metrics) == nil)
    let text = try #require(words(on: canvas).first)
    #expect(text.contains("Guide") && !text.contains("#"))
    #expect(text.contains("Wait ten two minutes for the build."))

    canvas.turn(block)
    #expect(!block.isRendered && block.layout(canvas.metrics) != nil)
    #expect(words(on: canvas).isEmpty)
    canvas.turn(block)
    #expect(block.isRendered && words(on: canvas) == [text])
}

@Test @MainActor func documentsAreReadAsSourceWhenThatIsPreferred() async throws {
    let canvas = canvas(style: Style(rendersDocuments: false))
    defer { canvas.present(nil) }
    let backend = Fixture(
        patch: { _ in patch }, look: { change, _ in file(change.path == "logo.png" ? .image : .svg, png(8, 8)) })
    let blocks = try await present([change("guide.md"), change("logo.png", binary: true)], backend, on: canvas)
    let guide = try #require(blocks.first { $0.path == "guide.md" })
    let logo = try #require(blocks.first { $0.path == "logo.png" })
    #expect(!guide.isRendered && logo.isRendered && !logo.hasFaces)
    canvas.turn(guide)
    #expect(guide.isRendered)
    canvas.turn(logo)
    #expect(logo.isRendered)
}

@Test @MainActor func codeAndQuotesStandInAShapeOfTheirOwn() throws {
    let script = Manuscript(
        old: nil,
        new: Writing.markdown("Before.\n\n```\none\ntwo\n```\n\n> Quoted\n>\n> twice\n\nAfter.\n\n---\n\nEnd."))
    let galley = Galley(script, 0..<script.entries.count, side: nil, size: 14)
    galley.fit(700)
    #expect(galley.shapes.map(\.kind) == [.plate, .rail, .line])
    let (plate, rail) = (galley.shapes[0].frame, galley.shapes[1].frame)
    let spans = galley.spans
    #expect(spans.count == 8)
    #expect(spans[0].bottom < plate.minY && plate.minY <= spans[1].top - 8)
    #expect(spans[2].bottom + 8 <= plate.maxY && plate.maxY < spans[3].top)
    #expect(rail.minY <= spans[3].top && spans[4].bottom <= rail.maxY && rail.maxY < spans[5].top)
    for (before, after) in zip(spans, spans.dropFirst()) { #expect(before.bottom <= after.top) }
    func left(_ index: Int) -> CGFloat {
        let glyph = galley.manager.glyphIndexForCharacter(at: spans[index].range.location)
        return galley.inset.x
            + galley.manager.boundingRect(
                forGlyphRange: NSRange(location: glyph, length: 1), in: galley.container
            ).minX
    }
    #expect(left(0) == left(5) && left(1) == left(2) && left(3) == left(4))
    #expect(left(1) >= plate.minX + 10 && left(3) >= rail.maxX + 10)
    #expect(galley.height >= spans[7].bottom + 10)
}

@Test @MainActor func changedCodeStaysLevelSideBySide() throws {
    let script = Manuscript(
        old: Writing.markdown("```\none\ntwo\nlast\n```\n\nEnd."),
        new: Writing.markdown("```\none\n2\n3\n4\nlast\n```\n\nEnd."))
    let galleys = [Side.left, .right].map { Galley(script, 0..<script.entries.count, side: $0, size: 14) }
    for galley in galleys { galley.fit(400) }
    for word in ["one", "last", "End."] {
        let entry = try #require(script.entries.indices.first { script.leaf($0)?.plain == word })
        #expect(galleys[0].top(of: entry) == galleys[1].top(of: entry))
    }
    #expect(galleys[0].shapes.map(\.frame.height) == galleys[1].shapes.map(\.frame.height))
}

@Test @MainActor func tablesTakeTheRoomTheirWordsNeed() throws {
    let long = String(repeating: "many words that go on ", count: 12)
    func height(_ cell: String, _ width: CGFloat) throws -> (galley: Galley, rows: [CGFloat]) {
        let script = Manuscript(
            old: nil,
            new: Writing.markdown("| Setting | Default | Meaning |\n| --- | ---: | --- |\n| `port` | 8080 | \(cell) |"))
        let galley = Galley(script, 0..<2, side: nil, size: 14)
        galley.fit(width)
        return (galley, galley.spans.map { $0.bottom - $0.top })
    }
    let short = try height("Where the whole service listens for requests", 900)
    #expect(abs(short.rows[0] - short.rows[1]) < 3)
    #expect(short.galley.manager.usedRect(for: short.galley.container).width < 520)
    let tall = try height(long, 900)
    #expect(tall.rows[1] > tall.rows[0] * 1.5 && tall.rows[1] < tall.rows[0] * 4)
    let narrow = try height(long, 420)
    #expect(narrow.rows[0] < tall.rows[0] + 3 && narrow.rows[1] > tall.rows[1])
    #expect(narrow.galley.manager.usedRect(for: narrow.galley.container).maxX <= narrow.galley.container.size.width + 1)
}

private func table(_ rows: [String]) -> String {
    "Intro.\n\n| Resource | Read | Update |\n| :--- | ---: | --- |\n" + rows.map { "| \($0) |\n" }.joined() + "\nEnd."
}

private func compared(_ before: String, _ after: String) -> Manuscript {
    Manuscript(old: Writing.markdown(before), new: Writing.markdown(after))
}

@MainActor private func sideBySide(
    _ script: Manuscript, _ width: CGFloat = 1000, size: CGFloat = 14, like old: Sheet? = nil
) -> Sheet {
    Sheet(
        .prose(script), metrics: Metrics(style: Style(size: size, isSplit: true), width: width), revealed: [],
        attached: [:], like: old
    ) { _ in 0 }
}

@MainActor private func pairs(_ sheet: Sheet) -> [(left: Galley, right: Galley)] {
    sheet.rows.compactMap { row in
        guard case .pair(let left?, let right?) = row else { return nil }
        return (left, right)
    }
}

// How far apart the two versions of each entry stand, by its words.
@MainActor private func drift(_ sheet: Sheet) -> [String: CGFloat] {
    var result: [String: CGFloat] = [:]
    for (left, right) in pairs(sheet) {
        for span in left.spans where !span.isBlank {
            guard let other = right.spans.first(where: { $0.entry == span.entry && !$0.isBlank }) else { continue }
            result[left.script.leaf(span.entry, side: .left)?.plain ?? ""] = abs(span.top - other.top)
        }
    }
    return result
}

private let code = "Code | 2 ms | Local"
private let images = "Images | 3 ms | Once per day"
private let activity = "Activity | 4 ms | Every minute"
private let documents = "Documents | 6 ms | On demand"
private let sheets = "PDF | 7 ms | On demand"
private let reviews = "Reviews | 5 ms | Periodically"
private let wordy = "Images | 3 ms | \(String(repeating: "Only when somebody asks for it again ", count: 6))"

private let versions: [(before: [String], after: [String])] = [
    ([code, images, activity, documents], [code, sheets, reviews, images, activity, documents]),
    ([code, sheets, reviews, images, activity, documents], [code, images, activity, documents]),
    ([images, activity, documents], [code, sheets, images, activity, documents]),
    ([code, images, activity], [code, images, activity, documents, sheets]),
    (
        [code, sheets, activity, documents],
        [code, "Fonts | 1 s | Never", reviews, "Sounds | 9 s | Rarely", activity, documents]
    ),
    ([code, images, activity, documents], [code, wordy, activity, documents]),
    ([code, wordy, sheets, activity, documents], [code, images, activity, reviews, documents]),
    (
        [code, images, activity, documents],
        ["`Code` | 2 ms | **Local**", sheets, "`Images` | 3 ms | `once`", activity, documents]
    ),
]

@Test(arguments: versions) @MainActor func rowsOfAChangedTableStayLevelSideBySide(
    _ rows: (before: [String], after: [String])
) throws {
    let script = compared(table(rows.before), table(rows.after))
    for (width, size) in [(1000, 14), (700, 14), (1240, 11), (1240, 13), (900, 17), (1400, 20)] as [(CGFloat, CGFloat)]
    {
        let drift = drift(sideBySide(script, width, size: size))
        #expect(drift.count >= Set(rows.before).intersection(rows.after).count + 3)
        #expect(drift.filter { $0.value > 0.1 } == [:], "\(width) \(size)")
    }
}

@Test @MainActor func rowsThatReplaceEachOtherStandSideBySide() throws {
    let script = compared(
        table([code, sheets, documents]), table([code, "Fonts | 1 s | Never", "Sounds | 9 s | Rarely", documents]))
    let pair = try #require(pairs(sideBySide(script)).first { $0.left.spans.count > 3 })
    let tops = [pair.left, pair.right].map { galley in galley.spans.map { ($0.top * 2).rounded() / 2 } }
    #expect(tops[0] == tops[1])
    #expect(pair.left.spans.count(where: \.isBlank) == 1 && !pair.right.spans.contains(where: \.isBlank))
}

@Test @MainActor func whatWrapsOnOneSideKeepsTheRestLevel() throws {
    let long = String(repeating: "and some more of it ", count: 9)
    for (before, after) in [
        ("One is short.\n\nTwo is short.\n\nEnd.", "One is short \(long).\n\nTwo is short now.\n\nEnd."),
        (
            "- One is a short point\n- Two is a point\n- Three",
            "- One is a short point \(long)\n- Two is one point\n- Three"
        ),
        ("```\nrun it\nkeep\nlast\n```\n\nEnd.", "```\nrun it \(long)\nkeep\nlast\n```\n\nEnd."),
    ] {
        let drift = drift(sideBySide(compared(before, after)))
        #expect(drift.count >= 2)
        #expect(drift.filter { $0.value > 0.1 } == [:])
    }
}

@Test @MainActor func whatChangedIsTintedAsFarDownOnBothSides() throws {
    let long = String(repeating: "and some more of it ", count: 9)
    let script = compared(
        "First.\n\nOne is short.\n\nTwo is short.\n\n```\nrun it\nkeep\n```\n\nLast is here.",
        "First.\n\nWords that are new \(long).\n\nTwo is short now.\n\n```\nrun it \(long)\nkeep\n```\n\nLast is here now."
    )
    var checked = 0
    for (left, right) in pairs(sideBySide(script)) {
        for (one, two) in zip(left.spans.indices, right.spans.indices)
        where script.entries[left.spans[one].entry].kind != .same {
            checked += 1
            #expect(left.band(one).top == right.band(two).top && left.band(one).bottom == right.band(two).bottom)
        }
    }
    #expect(checked == 4)
}

@Test @MainActor func whatOnlyOneSideHasLeavesTheOtherBare() throws {
    let script = compared(
        "One is a short point.\n\nThree is a short point.",
        "One is one short point.\n\nQuite new.\n\nThree is one short point.")
    let left = try #require(pairs(sideBySide(script)).first?.left)
    #expect(left.spans.count == 2)
    #expect(left.band(1).top - left.band(0).bottom > 20)
}

@MainActor private func picture(of galley: Galley, _ width: CGFloat, _ prepare: (ProseView) -> Void = { _ in }) throws
    -> (_ x: CGFloat, _ y: CGFloat) -> NSColor?
{
    let view = ProseView(galley)
    view.appearance = NSAppearance(named: .aqua)
    view.frame = NSRect(x: 0, y: 0, width: width, height: galley.height)
    prepare(view)
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
    return { bitmap.colorAt(x: Int($0 * scale), y: Int($1 * scale))?.usingColorSpace(.sRGB) }
}

@Test(arguments: [true, false]) @MainActor func longPassagesAreCoveredLineByLine(_ isSelected: Bool) throws {
    let long = String(repeating: "and some more of it that goes on ", count: 12)
    let (text, cell) = ("Reads from the journal \(long)", "| Key | Meaning |\n| --- | --- |\n| cache | Reads from")
    for (before, after) in [("Reads from the journal", text), ("\(cell) disk |", "\(cell) the journal \(long) |")] {
        let script = Manuscript(old: Writing.markdown(before), new: Writing.markdown(after))
        let galley = Galley(script, 0..<script.entries.count, side: isSelected ? .right : nil, size: 14)
        galley.fit(420)
        let whole = NSRange(location: 0, length: galley.storage.length)
        let bare = try picture(of: galley, 420)
        let color = isSelected ? try picture(of: galley, 420) { $0.setSelectedRange(whole) } : bare
        let place = (galley.storage.string as NSString).range(of: String(long.dropLast()))
        try #require(place.location != NSNotFound)
        var lines = 0
        let glyphs = galley.manager.glyphRange(forCharacterRange: place, actualCharacterRange: nil)
        galley.manager.enumerateLineFragments(forGlyphRange: glyphs) { line, used, _, part, _ in
            let space = (galley.storage.string as NSString).range(
                of: " ", range: NSRange(location: part.location + 1, length: part.length - 1))
            let box = galley.manager.boundingRect(
                forGlyphRange: NSRange(location: space.location, length: 1), in: galley.container)
            let (x, y) = (galley.inset.x + box.midX, galley.inset.y + line.minY + 9)
            let (seen, plain) = (
                color(x, y), isSelected ? bare(x, y) : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            )
            lines += 1
            #expect(seen != nil && seen != plain, "line \(lines)")
        }
        #expect(lines >= 5)
    }
}

@Test @MainActor func rowsStayLevelWhileTheWindowIsResized() throws {
    let script = compared(table([code, wordy, documents]), table([code, sheets, images, documents]))
    var sheet = sideBySide(script)
    let height = sheet.height
    for width in [700, 701, 1400, 1000] as [CGFloat] {
        sheet = sideBySide(script, width, like: sheet)
        #expect(drift(sheet).filter { $0.value > 0.1 } == [:])
    }
    #expect(sheet.height == height)
}

@Test @MainActor func whatWasFoundStaysMarkedWhileTheWindowIsResized() throws {
    let long = String(repeating: "and some more of it ", count: 9)
    let script = compared("One is short.\n\nTwo is short.", "One is short \(long).\n\nTwo is short now.")
    var sheet = sideBySide(script, 1400)
    let left = try #require(pairs(sheet).first?.left)
    let place = (left.storage.string as NSString).range(of: "Two")
    left.manager.addTemporaryAttribute(.backgroundColor, value: Theme.match, forCharacterRange: place)
    for width in [700, 1000] as [CGFloat] {
        sheet = sideBySide(script, width, like: sheet)
        #expect(pairs(sheet).first?.left === left)
        let mark = left.manager.temporaryAttribute(
            .backgroundColor, atCharacterIndex: place.location, effectiveRange: nil)
        #expect(mark as? NSColor == Theme.match)
    }
}

@Test @MainActor func roomForMissingRowsIsNotCopied() throws {
    let script = compared(table([code, images, documents]), table([code, sheets, reviews, images, documents]))
    let galley = try #require(pairs(sideBySide(script)).first { $0.left.spans.count > 3 }?.left)
    #expect(galley.spans.count(where: \.isBlank) == 2)
    let words = galley.words(in: NSRange(location: 0, length: galley.storage.length)).string
    #expect(words.contains("Local\nImages\n3 ms"))
    #expect(
        galley.entries(in: NSRange(location: 0, length: galley.storage.length)).allSatisfy {
            galley.script.leaf($0, side: .left) != nil
        })
}

@Test @MainActor func proseUnderAChangedTableStartsLevelSideBySide() throws {
    let table = "| A | B |\n| --- | --- |\n| one | 1 |\n"
    let preview = Preview.prose(
        Manuscript(
            old: Writing.markdown("Intro.\n\n\(table)| two | 2 |\n\nEnd."),
            new: Writing.markdown("Intro.\n\n\(table)| new | 5 |\n| more | 6 |\n| two | 2 |\n\nEnd.")))
    let sheet = Sheet(
        preview, metrics: Metrics(style: Style(isSplit: true), width: 1000), revealed: [], attached: [:], like: nil
    ) { _ in 0 }
    guard case .prose(let script) = preview, case .pair(let left?, let right?)? = sheet.rows.last else {
        throw Fixture.Failure()
    }
    let last = script.entries.count - 1
    #expect(left.key.range == last..<(last + 1) && left.top(of: last) == right.top(of: last))
}

@Test @MainActor func pagesLeaveTheRowsAroundThemInSight() async throws {
    let canvas = canvas(height: 1400)
    defer { canvas.present(nil) }
    let backend = Fixture(look: { _, side in
        file(.pdf, pdf(side == .left ? ["one", "same", "also", "still"] : ["1", "same", "also", "still"]))
    })
    let block = try #require(try await present([change("report.pdf", binary: true)], backend, on: canvas).first)
    let sheet = try #require(block.sheet(canvas.metrics))
    let row = try #require(sheet.rows.firstIndex { if case .gap = $0 { true } else { false } })
    let index = try #require(canvas.blocks.firstIndex { $0 === block })
    canvas.arrange()
    let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
    canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsHigh) / canvas.bounds.height
    let y = canvas.tops[index] + Metrics.header + sheet.tops[row] + Metrics.gap / 2
    let color = try #require(bitmap.colorAt(x: Int(8 * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
    let wanted = try #require(Theme.raised.usingColorSpace(.sRGB))
    #expect(abs(color.redComponent - wanted.redComponent) < 0.01)
}

private let pointer =
    "version https://git-lfs.github.com/spec/v1\noid sha256:\(String(repeating: "a", count: 64))\nsize 40\n"

@Test(arguments: ["main", String(repeating: "c", count: 40)])
@MainActor func documentsAreReadAsWhatTheyHoldAndNotAsTheyAreStored(_ ref: String) async throws {
    let backend = Fixture(
        glance: { path, _ in
            file(
                .markdown, Data(),
                path == "Wide.md" ? "# Guide\n\nSurvives reopening.\n" : "# Large\n\nKept beside Git.\n")
        },
        text: { path, _ in Document(text: path == "Wide.md" ? "" : pointer, binary: path == "Wide.md", truncated: false)
        })
    for (path, title, body) in [("Wide.md", "Guide", "Survives reopening."), ("Large.md", "Large", "Kept beside Git.")]
    {
        let canvas = canvas()
        defer { canvas.present(nil) }
        let subject = Subject(repo: .fixture("one"), kind: .file(path, ref: ref))
        canvas.present(try await book([subject], backend))
        let block = try #require(canvas.blocks.first)
        #expect(block.isRendered && block.hasFaces)
        #expect(words(on: canvas) == ["\(title)\n\(body)"])
        canvas.turn(block)
        #expect(block.diff?.lines.map(\.text) == ["# \(title)", "", body])
        canvas.turn(block)

        guard case .prose(let script)? = block.preview else { throw Fixture.Failure() }
        canvas.book?.chapters.first?.refresh()
        try await Task.sleep(for: .milliseconds(60))
        guard case .prose(let later)? = block.preview else { throw Fixture.Failure() }
        #expect(later.id == script.id)
    }
}

@Test @MainActor func documentsThatCannotBeReadSayWhyOrShowTheirSource() async throws {
    let backend = Fixture(
        glance: { path, _ in
            guard path == "Empty.md" else { throw Fixture.Failure() }
            return file(.markdown, Data(), "")
        },
        text: { path, _ in
            Document(text: path == "Large.md" ? pointer : "", binary: path == "Wide.md", truncated: false)
        })
    func open(_ path: String) async throws -> Block {
        let subject = Subject(repo: .fixture("one"), kind: .file(path, ref: "main"))
        return try #require(try await Page.open(subject, backend: backend).blocks.first)
    }
    let wide = try await open("Wide.md")
    #expect(wide.notice == "Not available" && !wide.isRendered && !wide.isPending)
    let empty = try await open("Empty.md")
    #expect(empty.notice == "Empty file" && !empty.isRendered && !empty.isPending)
    let large = try await open("Large.md")
    #expect(!large.isRendered && large.diff?.lines.first?.text.hasPrefix("version ") == true)
}

@Test @MainActor func changedDocumentsAreComparedAsWhatTheyHold() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let lines = pointer.split(separator: "\n")
    let patch = "@@ -1,3 +1,3 @@\n \(lines[0])\n-\(lines[1])\n+\(lines[1].dropLast())b\n \(lines[2])\n"
    let backend = Fixture(
        patch: { _ in patch }, look: { _, side in file(.markdown, Data(), side == .left ? before : after) })
    let blocks = try await present([change("Large.md"), change("Wide.md", binary: true)], backend, on: canvas)
    #expect(blocks.count == 2)
    for block in blocks {
        guard case .prose(let script)? = block.preview else { throw Fixture.Failure() }
        #expect(
            script.entries.indices.map(script.words) == [
                "Guide", "Run it once.", "Wait ten two minutes for the build.", "The end.",
            ])
    }
    #expect(blocks.map(\.hasFaces) == [true, false])
}

@Test @MainActor func aPlainSpaceStandsBetweenWhatWentAndWhatCame() throws {
    let head = "| Event | Trigger |\n| --- | --- |\n"
    let script = Manuscript(
        old: Writing.markdown("Read from the server on launch.\n\n\(head)| Refresh | Manual |"),
        new: Writing.markdown("Read from the local journal on launch.\n\n\(head)| Refresh | Background |"))
    let galley = Galley(script, 0..<script.entries.count, side: nil, size: 14)
    galley.fit(700)
    let text = galley.storage.string as NSString
    for (words, gap) in [("server local journal", 6), ("Manual Background", 6)] {
        let place = text.range(of: words)
        try #require(place.location != NSNotFound)
        let kept = galley.storage.attributes(at: place.location + gap, effectiveRange: nil)
        #expect(kept[.backgroundColor] == nil && kept[.strikethroughStyle] == nil && kept[.font] != nil)
        for side in [gap - 1, gap + 1] {
            #expect(galley.storage.attribute(.backgroundColor, at: place.location + side, effectiveRange: nil) != nil)
        }
    }
}

@Test(arguments: [11, 14, 20] as [CGFloat]) @MainActor func theSpaceBetweenChangesIsAsLargeAsTheWords(_ size: CGFloat)
    throws
{
    let script = Manuscript(old: Writing.markdown("Read it once today."), new: Writing.markdown("Read it twice today."))
    let galley = Galley(script, 0..<1, side: nil, size: size)
    let place = (galley.storage.string as NSString).range(of: "once twice")
    try #require(place.location != NSNotFound)
    let sizes = (0..<place.length).map {
        (galley.storage.attribute(.font, at: place.location + $0, effectiveRange: nil) as? NSFont)?.pointSize
    }
    #expect(Set(sizes).count == 1)
}

@Test @MainActor func marksAreAsTallOnTheLastLineAsOnAnyOther() throws {
    let script = Manuscript(
        old: Writing.markdown("Read from the server on launch.\n\nRead from the server on launch."),
        new: Writing.markdown("Read from the local journal on launch.\n\nRead from the local journal on launch."))
    let galley = Galley(script, 0..<2, side: nil, size: 14)
    galley.fit(700)
    let view = ProseView(galley)
    view.appearance = NSAppearance(named: .aqua)
    view.frame = NSRect(x: 0, y: 0, width: 700, height: galley.height)
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
    let heights = try galley.spans.map { span in
        let place = (galley.storage.string as NSString).range(of: "local journal", range: span.range)
        try #require(place.location != NSNotFound)
        let glyph = galley.manager.glyphIndexForCharacter(at: place.location + 5)
        let space = galley.manager.boundingRect(
            forGlyphRange: NSRange(location: glyph, length: 1), in: galley.container)
        let x = Int((galley.inset.x + space.midX) * scale)
        return (Int((span.top - 4) * scale)..<min(Int((span.bottom + 8) * scale), bitmap.pixelsHigh)).count { y in
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return min(color.redComponent, color.greenComponent, color.blueComponent) < 0.95
        }
    }
    #expect(heights[0] > 20 && heights[0] == heights[1])
}

@Test(arguments: ["Words after it.", "## A heading", "- A point", "> A quote"]) @MainActor
func whatFollowsATableStandsClearOfIt(_ next: String) throws {
    let script = Manuscript(
        old: nil, new: Writing.markdown("| Event | Trigger |\n| --- | --- |\n| Retire | Expired |\n\n\(next)"))
    let galley = Galley(script, 0..<script.entries.count, side: nil, size: 14)
    galley.fit(700)
    let spans = galley.spans
    #expect(spans.count == 3 && spans[2].top - spans[1].bottom >= 8)
}

@Test @MainActor func aMarkEndsWithItsWordsWhereALineBreaks() throws {
    let script = Manuscript(
        old: Writing.markdown(
            "Keep a copy of it here and refresh your extraordinarilylongconnection now, please, all of you."),
        new: Writing.markdown(
            "Keep a copy of it here and open any extraordinarilylongjournalentry now, please, all of you."))
    let galley = Galley(script, 0..<1, side: nil, size: 14)
    galley.fit(420)
    let view = ProseView(galley)
    view.appearance = NSAppearance(named: .aqua)
    view.frame = NSRect(x: 0, y: 0, width: 420, height: galley.height)
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
    var checked = 0
    let glyphs = galley.manager.glyphRange(for: galley.container)
    galley.manager.enumerateLineFragments(forGlyphRange: glyphs) { line, used, _, _, _ in
        let x = galley.inset.x + used.maxX + 6
        guard x < galley.inset.x + line.maxX - 4 else { return }
        checked += 1
        let color = bitmap.colorAt(x: Int(x * scale), y: Int((galley.inset.y + used.minY + 10) * scale))
        #expect(
            color?.usingColorSpace(.sRGB).map { min($0.redComponent, $0.greenComponent, $0.blueComponent) > 0.98 }
                == true)
    }
    #expect(checked >= 2)
}

@Test @MainActor func wordsAfterAChangeAreFoundWhereTheyStand() async throws {
    let script = Manuscript(
        old: Writing.markdown("Read from the server on launch."),
        new: Writing.markdown("Read from the local journal on launch."))
    let galley = Galley(script, 0..<1, side: nil, size: 14)
    galley.fit(700)
    let view = ProseView(galley)
    view.highlight(
        await Search.run("journal on", in: [Search.Text(block: "", id: script.id, lines: [script.words(0)])]))
    var found = NSRange()
    let place = (view.string as NSString).range(of: "journal on")
    let color = galley.manager.temporaryAttribute(
        .backgroundColor, atCharacterIndex: place.location, longestEffectiveRange: &found,
        in: NSRange(location: 0, length: galley.storage.length))
    #expect(color != nil && found == place)
}

@Test @MainActor func turningKeepsThePlaceThatIsRead() async throws {
    let paragraphs = (0..<120).map { "Paragraph \($0) says a little more than the one before it." }
    let body = paragraphs.map { "+\($0)\n+" }.joined(separator: "\n")
    let canvas = canvas(height: 400)
    defer { canvas.present(nil) }
    let block = try #require(
        try await present(
            [change("notes.md", .added)], Fixture(patch: { _ in "@@ -0,0 +1,240 @@\n\(body)\n" }), on: canvas
        ).first)
    guard case .prose(let script)? = block.preview else { throw Fixture.Failure() }
    let target = try #require(block.sheet(canvas.metrics)?.y(of: 60))
    let index = try #require(canvas.blocks.firstIndex { $0 === block })
    canvas.scroll(toY: canvas.tops[index] + target - 12)
    #expect(canvas.readingPlace(in: block) == 60)
    for _ in 0..<3 {
        canvas.turn(block)
        let line = try #require(canvas.readingPlace(in: block))
        #expect(block.diff?.lines[line].new == script.line(of: 60))
        canvas.turn(block)
        #expect(canvas.readingPlace(in: block) == 60)
    }
}

@Test @MainActor func commentsStandUnderTheParagraphTheyAreAbout() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    canvas.makeThread = { _, thread in AnyView(Text(thread.id)) }
    let block = try #require(try await present([change("guide.md")], Fixture(patch: { _ in patch }), on: canvas).first)
    block.attach([
        .fixture("old", "guide.md", .left, line: 5), .fixture("top", "guide.md"), .fixture("end", "guide.md", line: 7),
    ])
    canvas.relayout(keeping: .init())
    let sheet = try #require(block.sheet(canvas.metrics))
    #expect(sheet.outline == ["thread 1", "prose 0..<3", "thread 0", "prose 3..<4", "thread 2"])
    #expect(words(on: canvas).count == 2)

    canvas.show(thread: block.threads[2])
    #expect(block.isRendered)
    let note = ReviewSegment(
        side: .right, line: 5, endLine: 5, start: 5, end: 8, quote: "two", explanation: "Much faster.")
    block.annotate(.init(path: block.path, tier: 1, comment: "Guide", segments: [note]))
    #expect(
        block.sheet(canvas.metrics)?.outline == [
            "thread 1", "prose 0..<3", "annotation 0", "thread 0", "prose 3..<4", "thread 2",
        ])
}

@Test @MainActor func sideBySideSetsBothVersionsNextToEachOther() async throws {
    let canvas = canvas(1200, style: Style(isSplit: true))
    defer { canvas.present(nil) }
    let block = try #require(try await present([change("guide.md")], Fixture(patch: { _ in patch }), on: canvas).first)
    #expect(block.sheet(canvas.metrics)?.outline == ["pair 0..<2", "pair 2..<3", "pair 3..<4"])
    let views = canvas.subviews.compactMap { $0 as? ProseView }.filter { $0.string.contains("Wait") }
    #expect(
        Set(views.map { $0.string.trimmingCharacters(in: .newlines) }) == [
            "Wait ten minutes for the build.", "Wait two minutes for the build.",
        ])
    #expect(Set(views.map(\.frame.minY)).count == 1 && Set(views.map(\.frame.minX)).count == 2)
}

@Test @MainActor func unchangedProseOpensInPlace() async throws {
    let lines = (0..<60).flatMap { [" Paragraph \($0).", " "] }
    let long = "@@ -1,121 +1,121 @@\n" + lines.joined(separator: "\n") + "\n-Old end.\n+New end.\n"
    let canvas = canvas(height: 900)
    defer { canvas.present(nil) }
    let block = try #require(try await present([change("long.md")], Fixture(patch: { _ in long }), on: canvas).first)
    #expect(block.canExpand && !block.isFullyRevealed)
    let folded = block.height(canvas.metrics)
    #expect(block.sheet(canvas.metrics)?.outline.first == "gap 0..<58")
    canvas.reveal(0..<58, in: block, all: true)
    #expect(block.isFullyRevealed && block.height(canvas.metrics) > folded + 800)
    canvas.perform(.expand, on: block)
    #expect(block.height(canvas.metrics) == folded)
}

@Test @MainActor func aPreviewAsksForTheSidesThatExist() async throws {
    let requests = Requests()
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(look: { change, side in
        await requests.note("\(change.path) \(side)")
        return file(.image, png(side == .left ? 40 : 60, 40))
    })
    let blocks = try await present(
        [
            change("a.png", .added, binary: true), change("b.png", .deleted, binary: true),
            change("c.png", .renamed, old: "x.png", binary: true), change("d.png", .untracked, binary: true),
        ], backend, on: canvas)
    #expect(await requests.seen.sorted() == ["a.png right", "b.png left", "c.png left", "c.png right", "d.png right"])
    for block in blocks {
        guard case .picture(let exhibit)? = block.preview else {
            Issue.record("No picture for \(block.path)")
            continue
        }
        #expect((exhibit.old != nil) == ["b.png", "c.png"].contains(block.path))
        #expect((exhibit.new != nil) == (block.path != "b.png"))
        #expect(block.height(canvas.metrics) > Metrics.header + 40)
    }
}

@Test @MainActor func anImageThatOnlyMovedIsShownOnce() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(look: { _, _ in file(.image, png(40, 40)) })
    let moved = change("new.png", .renamed, old: "old.png", binary: true)
    let block = try #require(try await present([moved], backend, on: canvas).first)
    guard case .picture(let exhibit)? = block.preview else { throw Fixture.Failure() }
    #expect(exhibit.old == nil && exhibit.new != nil && !exhibit.isCompared)
}

@Test @MainActor func aPreviewThatFailsLeavesWhatCanStillBeRead() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(look: { change, side in
        if change.path == "half.png", side == .right { return file(.image, png(30, 30)) }
        throw Fixture.Failure()
    })
    let blocks = try await present(
        [change("icon.svg"), change("logo.png", binary: true), change("half.png", binary: true)], backend, on: canvas)
    let icon = try #require(blocks.first { $0.path == "icon.svg" })
    #expect(!icon.isRendered && !icon.hasFaces && icon.layout(canvas.metrics) != nil)
    let logo = try #require(blocks.first { $0.path == "logo.png" })
    #expect(logo.notice == "Not available" && logo.height(canvas.metrics) == Metrics.header + Metrics.note)
    let half = try #require(blocks.first { $0.path == "half.png" })
    guard case .picture(let exhibit)? = half.preview else { throw Fixture.Failure() }
    #expect(exhibit.new != nil && exhibit.old == nil && exhibit.remark?.contains("Not available") == true)
}

@Test @MainActor func foldedFilesAreNotDecodedUntilTheyOpen() async throws {
    let requests = Requests()
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(look: { change, side in
        await requests.note(change.path)
        return file(.image, png(40, 40, CGColor(srgbRed: side == .left ? 0 : 1, green: 0, blue: 0, alpha: 1)))
    })
    let blocks = try await present(
        [change("app.swift"), change("tests/shot.png", binary: true)], backend, on: canvas)
    let shot = try #require(blocks.last)
    #expect(shot.isCollapsed && shot.preview == nil)
    #expect(await requests.seen.isEmpty)
    canvas.perform(.toggle, on: shot)
    try await reach { shot.preview != nil }
    #expect(await requests.seen.count == 2)
}

@Test @MainActor func leavingWhileAPreviewIsReadStopsItAndReturningFinishesIt() async throws {
    let requests = Requests()
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(
        compare: { _ in .fixture([change("logo.png", binary: true)]) },
        look: { _, _ in
            await requests.note("asked")
            if await requests.seen.count <= 2 { try await Task.sleep(for: .seconds(30)) }
            return file(.image, png(40, 40))
        })
    let first = try await book([.commit(1)], backend)
    canvas.present(first)
    while await requests.seen.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
    let block = try #require(canvas.blocks.last)
    #expect(block.isPending)
    canvas.present(nil)
    canvas.present(first)
    try await reach { !block.isPending }
    guard case .picture? = block.preview else { throw Fixture.Failure() }
}

@Test @MainActor func pagesThatStayTheSameFoldAwayAndInsertedOnesAreFound() async throws {
    let canvas = canvas(height: 1200)
    defer { canvas.present(nil) }
    let old = (0..<8).map { "Page \($0)" }
    var new = old
    new.insert("Extra", at: 1)
    new[8] = "Rewritten"
    let sides = (pdf(old), pdf(new))
    let backend = Fixture(look: { _, side in file(.pdf, side == .left ? sides.0 : sides.1) })
    let block = try #require(try await present([change("report.pdf", binary: true)], backend, on: canvas).first)
    guard case .paper(let booklet)? = block.preview else { throw Fixture.Failure() }
    #expect(booklet.spreads.map(\.old) == [0, nil, 1, 2, 3, 4, 5, 6, 7])
    #expect(booklet.spreads.map(\.new) == [0, 1, 2, 3, 4, 5, 6, 7, 8])
    #expect(booklet.spreads.map(\.isChanged) == [false, true, false, false, false, false, false, false, true])
    #expect(booklet.spreads[8].newMarks.isEmpty == false && booklet.spreads[0].newMarks.isEmpty)
    #expect(block.sheet(canvas.metrics)?.outline == ["gap 0..<1", "spread 1", "gap 2..<8", "spread 8"])
    let image = await booklet.press.image(.right, 8, width: 300)
    #expect(image?.width == 300 && image?.height == 450)
}

@Test @MainActor func aDocumentInTheTreeIsReadWhole() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(text: { _, _ in Document(text: after, binary: false, truncated: false) })
    canvas.present(try await book([Subject(repo: .fixture("one"), kind: .file("guide.md", ref: "main"))], backend))
    let block = try #require(canvas.blocks.first)
    #expect(block.isRendered && block.hasFaces && !block.canExpand)
    #expect(words(on: canvas).first?.hasPrefix("Guide\nRun it once.") == true)

    let sheets = Fixture(
        glance: { _, _ in file(.pdf, pdf(["One", "Two"])) },
        text: { _, _ in Document(text: "", binary: true, truncated: false) })
    canvas.present(try await book([Subject(repo: .fixture("one"), kind: .file("a.pdf", ref: "main"))], sheets))
    #expect(canvas.blocks.first?.sheet(canvas.metrics)?.outline == ["spread 0", "spread 1"])
}

@Test @MainActor func picturesOfTheRepositoryShowInsideADocument() async throws {
    let requests = Requests()
    let source = "![Logo](../art/logo.png)\n\nText ![Badge](https://example.com/b.png)\n"
    let backend = Fixture(
        glance: { path, ref in
            await requests.note("\(path) \(ref)")
            return file(.image, png(80, 40))
        }, text: { _, _ in Document(text: source, binary: false, truncated: false) })
    let canvas = canvas()
    defer { canvas.present(nil) }
    canvas.present(try await book([Subject(repo: .fixture("one"), kind: .file("docs/guide.md", ref: "main"))], backend))
    guard case .prose(let script)? = canvas.blocks.first?.preview else { throw Fixture.Failure() }
    #expect(await requests.seen == ["art/logo.png main"])
    #expect(script.new.map(\.kind) == [.image, .text] && script.new[0].picture?.width == 80)
    #expect(script.new[1].plain == "Text Badge")
}

@Test @MainActor func findingLooksThroughWhatIsShown() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try #require(try await present([change("guide.md")], Fixture(patch: { _ in patch }), on: canvas).first)
    canvas.find("guide")
    try await reach { canvas.search.current != nil }
    #expect(canvas.search.results.count == 1)
    canvas.find("# guide")
    try await reach { canvas.search.query == "# guide" && canvas.searchTask != nil }
    await canvas.searchTask?.value
    #expect(canvas.search.results.isEmpty)
    canvas.turn(block)
    await canvas.searchTask?.value
    #expect(canvas.search.results.count == 1)
}

@Test @MainActor func renderedWordsAreCopiedWithTheLinesTheyComeFrom() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    _ = try await present([change("docs/guide.md")], Fixture(patch: { _ in patch }), on: canvas)
    let view = try #require(canvas.subviews.compactMap { $0 as? ProseView }.first)
    let range = (view.string as NSString).range(of: "Run it once.")
    view.setSelectedRange(range)
    let quote = try #require(canvas.renderedQuote())
    #expect(quote.location == "docs/guide.md:3" && quote.text == "Run it once.")
}

@Test func linksInADocumentLeadToPlacesInTheRepository() {
    #expect(Writing.resolve("../src/a.swift#L3", from: "docs/guide.md") == "src/a.swift")
    #expect(Writing.resolve("./b%20c.md", from: "docs/guide.md") == "docs/b c.md")
    #expect(Writing.resolve("/README.md", from: "docs/deep/guide.md") == "README.md")
    #expect(Writing.resolve("../../x.md", from: "docs/guide.md") == nil)
    #expect(Writing.resolve("https://example.com/a", from: "docs/guide.md") == nil)
    #expect(Writing.resolve("#install", from: "docs/guide.md") == nil)
}
