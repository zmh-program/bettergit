import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private func patch(_ body: [String]) -> String {
    let old = body.count { !$0.hasPrefix("+") }
    let new = body.count { !$0.hasPrefix("-") }
    return "@@ -1,\(old) +1,\(new) @@\n" + body.joined(separator: "\n") + "\n"
}

private func context(_ name: String, _ count: Int) -> [String] { (0..<count).map { " const \(name)\($0) = \($0);" } }

// A real change, a change of layout alone, and another real change, with unchanged lines in between.
private let mixed = patch(
    [" start();", "-const b = 1;", "+const b = 2;"] + context("x", 10) + ["-const c=1;", "+const c = 1;"]
        + context("y", 10) + ["-const d = 1;", "+const d = 2;", " end();"])

private let moved = patch(
    ["-function result() {", "-  return bar();", "-}"] + context("x", 20)
        + ["+function result() {", "+  return bar();", "+}"])

private let imports = patch(
    ["+import a from 'a';", "+import b from 'b';", "+import c from 'c';", "+import d from 'd';", "+run(a, b, c, d);"])

@MainActor private func block(_ patch: String, path: String = "app.ts") -> Block {
    Block(path: path, owner: "owner", content: .ready(Diff(patch: patch, path: path)))
}

private func metrics(_ rules: Rules = Rules(), isSplit: Bool = false) -> Metrics {
    Metrics(style: Style(isSplit: isSplit, rules: rules), width: 900)
}

private func all() -> Rules {
    var rules = Rules()
    for kind in ReadingGroup.Kind.all { rules[kind] = .all }
    return rules
}

private func off() -> Rules {
    var rules = Rules()
    rules.isOn = false
    return rules
}

private func digests(_ layout: Layout?) -> [Digest] {
    layout?.rows.compactMap { if case .digest(let digest) = $0 { digest } else { nil } } ?? []
}

private func lines(_ range: ClosedRange<Int>) -> [Layout.Row] { range.map(Layout.Row.line) }

// Every line of the diff the rows stand for, as often as they do.
private func covered(_ rows: [Layout.Row]) -> [Int] {
    rows.flatMap { row -> [Int] in
        switch row {
        case .line(let line): [line]
        case .pair(let left, let right): left == right ? [left].compactMap { $0 } : [left, right].compactMap { $0 }
        case .gap(let range): Array(range)
        case .digest(let digest): (digest.folded + digest.unchanged).flatMap { Array($0) }
        case .hunk, .thread, .annotation, .fact: []
        }
    }
}

@MainActor private func open(
    _ patch: String, path: String = "app.ts", style: Style = Style(), height: CGFloat = 400
) async throws -> (canvas: Canvas, scroll: NSScrollView, block: Block) {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: height))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(900)
    canvas.apply(style, sieve: Sieve())
    var backend = Fixture(compare: { _ in .fixture([.fixture(path)]) })
    backend.patch = { _ in patch }
    canvas.present(try await book([.commit(1)], backend))
    try await reach { canvas.blocks.contains(where: \.isFile) && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())
    let file = canvas.blocks.first { $0.isFile }
    return (canvas, scroll, try #require(file))
}

@MainActor private func top(of digest: Digest, in canvas: Canvas, _ block: Block) throws -> CGFloat {
    let layout = try #require(block.layout(canvas.metrics))
    let row = try #require(layout.row(naming: digest.groups[0], near: digest.place))
    return canvas.tops[1] + Metrics.header + layout.top(of: row)
}

@Test @MainActor func oneRowStandsBetweenTwoRealChanges() throws {
    let block = block(mixed)
    let layout = try #require(block.layout(metrics()))
    let digest = Digest(groups: [13], place: 7, folded: [13..<15], unchanged: [7..<13, 15..<21])
    #expect(layout.rows == lines(0...6) + [.digest(digest)] + lines(21...27))
    let split = try #require(block.layout(metrics(isSplit: true)))
    #expect(digests(split) == [digest])
    #expect(split.rows.contains(.pair(1, 2)) && split.rows.contains(.pair(25, 26)))
}

@Test @MainActor func theExactDiffIsOneSwitchAway() throws {
    let block = block(mixed)
    let diff = try #require(block.diff)
    for isSplit in [false, true] {
        let exact = try #require(block.layout(metrics(off(), isSplit: isSplit)))
        #expect(digests(exact).isEmpty)
        #expect(exact.rows == Layout.rows(diff, isSplit: isSplit, revealed: [], threads: [:]))
    }
}

@Test @MainActor func noLineIsEverLostOrShownTwice() throws {
    let before = (1...24).map { "-const v\($0)=\($0);" }
    var after = (1...24).map { "+  const v\($0) = \($0);" }
    after[12] = "+  const v13 = 99;"
    after.insert("+  audit();", at: 6)
    for source in [mixed, moved, imports, patch(context("x", 9) + before + after + context("y", 9))] {
        for rules in [Rules(), all(), off()] {
            for isSplit in [false, true] {
                let block = block(source)
                let diff = try #require(block.diff)
                let metrics = metrics(rules, isSplit: isSplit)
                #expect(covered(try #require(block.layout(metrics)).rows).sorted() == Array(diff.lines.indices))
                for group in diff.groups {
                    block.fold([group.id], false)
                    #expect(covered(try #require(block.layout(metrics)).rows).sorted() == Array(diff.lines.indices))
                }
            }
        }
    }
}

@Test @MainActor func realChangesStayInSightAmidFormatting() throws {
    let before = (1...24).map { "-const v\($0)=\($0);" }
    var after = (1...24).map { "+  const v\($0) = \($0);" }
    after[12] = "+  const v13 = 99;"
    let block = block(patch(before + after))
    let layout = try #require(block.layout(metrics()))
    let shown = layout.rows.compactMap { if case .line(let line) = $0 { line } else { nil } }
    #expect(shown == [12, 36])
    // What went and what came stay next to each other.
    #expect(try #require(layout.row(of: 36)) == (try #require(layout.row(of: 12))) + 1)
    #expect(try #require(block.layout(metrics(isSplit: true))).rows.contains(.pair(12, 36)))
}

@Test @MainActor func whatNeedsALookIsNamedButNotFolded() throws {
    let block = block(imports)
    let layout = try #require(block.layout(metrics()))
    let digest = try #require(digests(layout).first)
    #expect(digest.isOpen && layout.groups(of: digest).allSatisfy { !$0.isAutomatic })
    #expect(covered(layout.rows) == Array(0..<5))
    let folded = try #require(digests(block.layout(metrics(all()))).first)
    #expect(folded.folded == [0..<4])
    var rules = Rules()
    rules[.imports] = .show
    #expect(digests(block.layout(metrics(rules))).isEmpty)
}

// Side by side, code that moved can stand across from lines that have nothing to do with it.
@Test @MainActor func aTitleStandsForLinesOfItsOwnGroup() throws {
    let source = patch(
        ["-function result() {", "-  return bar();", "-}"] + context("x", 20)
            + ["-alpha();", "-beta();", "-gamma();", "+function result() {", "+  return bar();", "+}"])
    let diff = Diff(patch: source, path: "app.ts")
    let group = ReadingGroup(
        id: 0, kind: .relocation, ranges: [0..<3, 26..<29], title: "Moved", detail: "", isAutomatic: false)
    let canvas = Canvas(frame: .zero)
    for isSplit in [false, true] {
        let layout = Layout(
            diff, metrics: metrics(isSplit: isSplit), revealed: [], groups: [group], threads: [:],
            threadHeight: { _ in 0 })
        let titles = digests(layout)
        #expect(titles.map(\.place) == [0, 26])
        for (title, changes) in zip(titles, [(3, 0), (0, 3)]) {
            #expect(diff.changes(in: canvas.titled(by: title, layout.groups(of: title), diff)) == changes)
        }
    }
}

@Test @MainActor func movedCodeIsNamedAtBothEnds() async throws {
    let (canvas, scroll, block) = try await open(moved, height: 200)
    defer { withExtendedLifetime(scroll) {} }
    let ends = digests(block.layout(canvas.metrics))
    #expect(ends.count == 2 && ends.allSatisfy(\.isOpen))
    #expect(ends.map(\.place) == [0, 23])
    canvas.follow(ends[0], in: block)
    #expect(canvas.reviewLocation?.first == 23 && canvas.reviewLocation?.last == 25)
    canvas.follow(ends[1], in: block)
    #expect(canvas.reviewLocation?.first == 0 && canvas.reviewLocation?.last == 2)
    canvas.present(nil)
}

@Test @MainActor func aRowOpensInPlaceAndTheSameClickFoldsItAgain() async throws {
    for isSplit in [false, true] {
        let (canvas, scroll, block) = try await open(mixed, style: Style(isSplit: isSplit), height: 300)
        defer { withExtendedLifetime(scroll) {} }
        let digest = try #require(digests(block.layout(canvas.metrics)).first)
        let rows = try #require(block.layout(canvas.metrics)).rows
        canvas.scroll(toY: try top(of: digest, in: canvas, block) - 120)
        let place = try top(of: digest, in: canvas, block) - canvas.visible.minY
        canvas.toggle(digest, in: block)
        let title = try #require(digests(block.layout(canvas.metrics)).first)
        #expect(title.isOpen && title.groups == digest.groups)
        #expect(abs(try top(of: title, in: canvas, block) - canvas.visible.minY - place) < 0.5)
        canvas.toggle(title, in: block)
        #expect(block.layout(canvas.metrics)?.rows == rows)
        #expect(abs(try top(of: digest, in: canvas, block) - canvas.visible.minY - place) < 0.5)
        canvas.present(nil)
    }
}

@Test @MainActor func changingARuleTakesBackWhatWasOpenedByHand() async throws {
    let (canvas, scroll, block) = try await open(mixed)
    defer { withExtendedLifetime(scroll) {} }
    let rows = try #require(block.layout(canvas.metrics)).rows
    canvas.toggle(try #require(digests(block.layout(canvas.metrics)).first), in: block)
    #expect(block.layout(canvas.metrics)?.rows != rows)
    canvas.apply(Style(rules: off()), sieve: Sieve())
    #expect(digests(block.layout(canvas.metrics)).isEmpty)
    canvas.apply(Style(), sieve: Sieve())
    #expect(block.layout(canvas.metrics)?.rows == rows)
    canvas.present(nil)
}

@Test @MainActor func unchangedLinesComeOutWithoutTheFoldedOnes() async throws {
    let (canvas, scroll, block) = try await open(mixed)
    defer { withExtendedLifetime(scroll) {} }
    canvas.follow(try #require(digests(block.layout(canvas.metrics)).first), in: block)
    let digest = try #require(digests(block.layout(canvas.metrics)).first)
    #expect(digest.folded == [13..<15] && digest.unchanged.isEmpty)
    canvas.present(nil)
}

@Test @MainActor func steppingStopsAtRealChangesOnly() async throws {
    let source = patch(
        context("a", 30) + ["-const b = 1;", "+const b = 2;"] + context("x", 30) + ["-const c=1;", "+const c = 1;"]
            + context("y", 30) + ["-const d = 1;", "+const d = 2;"] + context("z", 30))
    let (canvas, scroll, block) = try await open(source, height: 300)
    defer { withExtendedLifetime(scroll) {} }
    block.toggleContext()
    canvas.relayout(keeping: .init())
    let layout = try #require(block.layout(canvas.metrics))
    func stop(_ line: Int) throws -> CGFloat {
        canvas.tops[1] + layout.top(of: try #require(layout.row(of: line))) - 88
    }
    canvas.scroll(toY: 0)
    canvas.step(.edit, 1)
    #expect(canvas.visible.minY == (try stop(30)))
    canvas.step(.edit, 1)
    #expect(canvas.visible.minY == (try stop(94)))
    canvas.step(.edit, -1)
    #expect(canvas.visible.minY == (try stop(30)))
    canvas.present(nil)
}

@Test @MainActor func findingLooksInsideFoldedLines() async throws {
    let (canvas, scroll, block) = try await open(mixed)
    defer { withExtendedLifetime(scroll) {} }
    #expect(digests(block.layout(canvas.metrics)).first?.isOpen == false)
    canvas.find("const c=1")
    try await reach { digests(block.layout(canvas.metrics)).first?.isOpen == true }
    #expect(try #require(block.layout(canvas.metrics)).rows.contains(.line(13)))
    canvas.present(nil)
}

@MainActor private func openTwo() async throws -> (canvas: Canvas, scroll: NSScrollView, page: Page) {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 300))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(900)
    var backend = Fixture(compare: { _ in .fixture([.fixture("a.ts"), .fixture("b.ts")]) })
    backend.patch = { _ in mixed }
    let book = try await book([.commit(1)], backend)
    canvas.present(book)
    try await reach { canvas.blocks.count == 3 && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())
    return (canvas, scroll, try #require(book.page))
}

@MainActor private func replace(_ block: Block, with patch: String, on page: Page, isAlone: Bool = false) {
    block.show(.ready(Diff(patch: patch, path: block.path)))
    page.onUpdate?(isAlone ? .block(block) : .blocks)
}

@Test @MainActor func aNewVersionOfAFileLetsGoOfPlacesInTheOldOne() async throws {
    for isAlone in [false, true] {
        let (canvas, scroll, page) = try await openTwo()
        defer { withExtendedLifetime(scroll) {} }
        let (a, b) = (canvas.blocks[1], canvas.blocks[2])
        let caret = Selection.Caret(line: 20, offset: 0)..<Selection.Caret(line: 20, offset: 4)
        func mark(_ block: Block) throws {
            let diff = try #require(block.diff)
            let digest = try #require(digests(block.layout(canvas.metrics)).first)
            canvas.selection = Selection(block: block.id, side: nil, anchor: caret, head: caret)
            canvas.selectionDrag = .init(block: block, diff: diff, clicks: 1, scroll: DragScroll(.zero))
            canvas.hover(Canvas.Hover(block: block.id, digest: digest, isLink: false))
            canvas.hoveredGap = (block.id, 7..<13)
            canvas.unveiling = Canvas.Unveiling(block: block.id, lines: [13..<15])
            canvas.reviewLocation = ReviewLocation(diff: diff.id, first: 13, last: 14, side: .right, ranges: [:])
        }
        try mark(b)
        replace(a, with: patch(["-x();", "+y();"]), on: page, isAlone: isAlone)
        #expect(canvas.selection?.block == b.id && canvas.hoveredDigest?.block == b.id && canvas.toolTip != nil)
        #expect(canvas.hoveredGap?.block == b.id && canvas.reviewLocation != nil)
        try mark(b)
        replace(b, with: patch(["-x();", "+y();"]), on: page, isAlone: isAlone)
        #expect(canvas.selection == nil && canvas.selectionDrag == nil && canvas.reviewLocation == nil)
        #expect(canvas.hoveredDigest == nil && canvas.toolTip == nil && canvas.hoveredGap == nil)
        #expect(canvas.unveiling == nil)
        canvas.present(nil)
    }
}

@Test @MainActor func aFileThatChangedWhileItWasHiddenComesBackWithoutItsSelection() async throws {
    let (canvas, scroll, page) = try await openTwo()
    defer { withExtendedLifetime(scroll) {} }
    let b = canvas.blocks[2]
    let sieve = Sieve(folders: [page.subject.repo.path: ["folder"]])
    let caret = Selection.Caret(line: 20, offset: 0)..<Selection.Caret(line: 20, offset: 4)
    canvas.selection = Selection(block: b.id, side: nil, anchor: caret, head: caret)
    canvas.apply(Style(), sieve: sieve)
    #expect(canvas.selection != nil)
    b.show(.ready(Diff(patch: patch(["-x();", "+y();"]), path: b.path)))
    canvas.apply(Style(), sieve: Sieve())
    #expect(canvas.selection == nil)
    canvas.present(nil)
}

@Test @MainActor func theCurrentMatchStaysWithItsFileWhileOthersChange() async throws {
    let (canvas, scroll, page) = try await openTwo()
    defer { withExtendedLifetime(scroll) {} }
    let (a, b) = (canvas.blocks[1], canvas.blocks[2])
    canvas.find("start()")
    try await reach { canvas.search.results.count == 2 && canvas.search.current == 0 }
    canvas.step(.match, 1)
    #expect(canvas.match?.block == b.id)

    replace(a, with: patch(["-start();", "+start(); start();"]), on: page)
    await canvas.searchTask?.value
    #expect(canvas.search.results.count == 4 && canvas.search.current == 3)
    #expect(canvas.match?.block == b.id && canvas.match?.diff == b.revision)

    // Without a match left in its file, the nearest one takes over.
    replace(b, with: patch(["-x();", "+y();"]), on: page)
    await canvas.searchTask?.value
    #expect(canvas.match?.block == a.id && canvas.search.results.allSatisfy { $0.diff == a.revision })
    replace(a, with: patch(["-x();", "+y();"]), on: page)
    await canvas.searchTask?.value
    #expect(canvas.search.results.isEmpty && canvas.search.current == nil)
    canvas.present(nil)
}

// Real changes with a change of layout alone among them, long enough to scroll past either end of it.
private func long(_ before: Int = 20) -> String {
    func edits(_ name: String, _ count: Int) -> [String] {
        (0..<count).flatMap { ["-const \(name)\($0) = 1;", "+const \(name)\($0) = 2;", " const k\(name)\($0) = 0;"] }
    }
    return patch(edits("a", before) + ["-const c=1;", "+const c = 1;", " const m = 0;"] + edits("b", 30))
}

// How far below the top of the view the current match is, as a line that can be read.
@MainActor private func heightOfMatch(in canvas: Canvas) throws -> CGFloat {
    let match = try #require(canvas.match)
    let index = try #require(canvas.blocks.firstIndex { $0.id == match.block })
    let layout = try #require(canvas.blocks[index].layout(canvas.metrics))
    let row = try #require(layout.row(of: match.line))
    #expect(layout.line(in: row) != nil)
    return canvas.tops[index] + Metrics.header + layout.top(of: row) - canvas.visible.minY
}

@Test @MainActor func theCurrentMatchStaysWhereItIsWhenTheRulesChange() async throws {
    for isSplit in [false, true] {
        let (canvas, scroll, _) = try await open(long(), style: Style(isSplit: isSplit, rules: off()), height: 300)
        defer { withExtendedLifetime(scroll) {} }
        canvas.find("const c=1")
        try await reach { canvas.match != nil }
        let height = try heightOfMatch(in: canvas)
        #expect(canvas.visible.minY > 0 && height > 0 && height < 300)
        for rules in [Rules(), all(), off(), Rules()] {
            canvas.apply(Style(isSplit: isSplit, rules: rules), sieve: Sieve())
            #expect(abs(try heightOfMatch(in: canvas) - height) < 0.5)
        }
        canvas.present(nil)
    }
}

@Test @MainActor func aMatchOutOfViewOpensWithoutPullingTheReaderBack() async throws {
    let (canvas, scroll, _) = try await open(long(), style: Style(rules: off()), height: 300)
    defer { withExtendedLifetime(scroll) {} }
    canvas.find("const c=1")
    try await reach { canvas.match != nil }
    for y in [0, canvas.visible.minY + 900] {
        canvas.scroll(toY: y)
        let place = canvas.position()
        for rules in [Rules(), all(), off()] {
            canvas.apply(Style(rules: rules), sieve: Sieve())
            let height = try heightOfMatch(in: canvas)
            #expect(height < 0 || height > 300)
            #expect(canvas.position().line == place.line && abs(canvas.position().offset - place.offset) < 0.5)
        }
    }
    canvas.present(nil)
}

@Test @MainActor func aNewVersionOfItsFileOpensTheCurrentMatchAgain() async throws {
    for isAlone in [false, true] {
        let (canvas, scroll, block) = try await open(long(), height: 300)
        defer { withExtendedLifetime(scroll) {} }
        let page = try #require(canvas.book?.page)
        func refresh(_ before: Int) async throws {
            replace(block, with: long(before), on: page, isAlone: isAlone)
            try await reach { canvas.match?.diff == block.revision }
        }
        canvas.find("const c=1")
        try await reach { canvas.match != nil }
        let height = try heightOfMatch(in: canvas)
        #expect(canvas.visible.minY > 0)
        // In view, it stays at its height, whatever was added or taken away above it.
        for before in [26, 18] {
            try await refresh(before)
            #expect(abs(try heightOfMatch(in: canvas) - height) < 0.5)
        }
        // Out of view, the reader stays.
        canvas.scroll(toY: 0)
        try await refresh(20)
        #expect(canvas.visible.minY == 0)
        #expect(try heightOfMatch(in: canvas) > 300)
        canvas.present(nil)
    }
}

@Test @MainActor func whatElseIsLoadedLeavesTheCurrentMatchAlone() async throws {
    for isAlone in [false, true] {
        let (canvas, scroll, page) = try await openTwo()
        defer { withExtendedLifetime(scroll) {} }
        let (a, b) = (canvas.blocks[1], canvas.blocks[2])
        canvas.find("const c=1")
        try await reach { canvas.search.results.count == 2 && canvas.match?.block == a.id }
        canvas.toggle(try #require(digests(a.layout(canvas.metrics)).first), in: a)
        #expect(digests(a.layout(canvas.metrics)).first?.isOpen == false)
        canvas.scroll(toY: 40)
        replace(b, with: patch(["-x();", "+y();"]), on: page, isAlone: isAlone)
        try await reach { canvas.search.results.count == 1 }
        #expect(canvas.match?.block == a.id && digests(a.layout(canvas.metrics)).first?.isOpen == false)
        #expect(canvas.visible.minY == 40)
        canvas.present(nil)
    }
}

@Test @MainActor func aNewVersionOfADocumentOpensTheCurrentMatchAgain() async throws {
    let (canvas, scroll, block) = try await open(mixed, path: "guide.md", height: 300)
    defer { withExtendedLifetime(scroll) {} }
    let page = try #require(canvas.book?.page)
    func show(_ last: String) async {
        let same = (0..<30).map { "Paragraph \($0)." }
        let source = patch(same.flatMap { [" \($0)", " "] } + ["-Before.", "+\(last)"])
        let preview = await Preview.markdown(
            old: (same + ["Before."]).joined(separator: "\n\n"), new: (same + [last]).joined(separator: "\n\n"),
            path: "guide.md", oldPath: nil
        ) { _, _ in nil }
        block.show(.ready(Diff(patch: source, path: "guide.md")), preview)
        page.onUpdate?(.blocks)
        await canvas.searchTask?.value
    }
    func isShown(_ entry: Int) throws -> Bool {
        let sheet = try #require(block.sheet(canvas.metrics))
        return !sheet.rows.contains { if case .gap(let range) = $0 { range.contains(entry) } else { false } }
    }
    await show("After.")
    #expect(try !isShown(12))
    canvas.find("Paragraph 12")
    try await reach { canvas.match != nil }
    #expect(canvas.match?.line == 12)
    #expect(try isShown(12))
    await show("Later.")
    #expect(canvas.match?.diff == block.revision)
    #expect(try isShown(12))
    #expect(try !isShown(2))
    canvas.present(nil)
}

@Test @MainActor func aMenuLeftOpenDoesNotReachIntoANewerVersion() async throws {
    let (canvas, scroll, page) = try await openTwo()
    defer { withExtendedLifetime(scroll) {} }
    let block = canvas.blocks[1]
    func menu() throws -> NSMenu {
        let menu = NSMenu()
        canvas.append(try #require(digests(block.layout(canvas.metrics)).first), in: block, to: menu)
        return menu
    }
    func choose(_ item: NSMenuItem) { _ = (item.target as? NSObject)?.perform(item.action) }
    let old = try menu()
    replace(block, with: mixed.replacingOccurrences(of: "const b = 2", with: "const b = 3"), on: page)
    choose(try #require(old.items.first))
    #expect(digests(block.layout(canvas.metrics)).first?.isOpen == false)
    choose(try #require(try menu().items.first))
    #expect(digests(block.layout(canvas.metrics)).first?.isOpen == true)
    canvas.present(nil)
}

@Test @MainActor func aSelectionAcrossFoldedLinesCopiesAllOfThem() throws {
    let block = block(mixed)
    let diff = try #require(block.diff)
    let start = Selection.Caret(line: 2, offset: 0)
    let end = Selection.Caret(line: 26, offset: diff.lines[26].text.utf16.count)
    let selection = Selection(block: block.id, side: nil, anchor: start..<start, head: end..<end)
    #expect(selection.text(in: diff) == diff.lines[2...26].map(\.text).joined(separator: "\n"))
}

@Test @MainActor func whatIsDiscussedStaysOpenUntilItIsFoldedByHand() throws {
    let block = block(mixed)
    block.attach([.fixture("thread", "app.ts", line: 13)])
    let layout = try #require(block.layout(metrics()))
    #expect(digests(layout).first?.isOpen == true)
    #expect(layout.rows.contains(.thread(0)))
    #expect(block.tally(Rules()).folded == 0)
    block.fold([13], true)
    let folded = try #require(block.layout(metrics()))
    let row = try #require(folded.row(of: 14))
    #expect(digests(folded).first?.isOpen == false && folded.rows[row + 1] == .thread(0))
}

@Test @MainActor func whatIsLeftToReadIsCounted() async throws {
    let tally = block(mixed).tally(Rules())
    #expect(tally.changed == 6 && tally.folded == 2 && tally.remaining == 4 && tally.verdict == nil)
    #expect(block(mixed).tally(off()).remaining == 6)
    let layoutOnly = block(patch(["-const c=1;", "+const c = 1;"])).tally(Rules())
    #expect(layoutOnly.isSpared && layoutOnly.verdict == "Formatting only")
    #expect(block(imports).tally(Rules()).verdict == nil)

    let changes = [Change.fixture("a.ts"), .fixture("b.ts")]
    var backend = Fixture(compare: { _ in .fixture(changes) })
    backend.patch = { $0.path == "a.ts" ? mixed : patch(["-const c=1;", "+const c = 1;"]) }
    let book = try await book([.commit(1)], backend)
    book.resume { _ in }
    try await reach { book.files(Sieve()).allSatisfy { !$0.isPending } }
    book.reckon(Rules(), counting: Sieve())
    #expect(book.tally.changed == 8 && book.tally.remaining == 4 && book.tally.spared == 1)
    #expect(book.tally.shares[.formatting] == .init(lines: 4, folded: 4, places: 2))
    book.suspend()
}

@Test @MainActor func filesWithNothingToReadAreMarkedTogether() async throws {
    try await withStore { store in
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
        let canvas = Canvas(frame: scroll.bounds)
        scroll.documentView = canvas
        canvas.fit(900)
        let viewed = Viewed(store: store)
        canvas.viewed = viewed
        var backend = Fixture(compare: { _ in .fixture([.fixture("a.ts"), .fixture("b.ts")]) })
        backend.patch = { $0.path == "a.ts" ? mixed : patch(["-const c=1;", "+const c = 1;"]) }
        canvas.present(try await book([.commit(1)], backend))
        try await reach { canvas.blocks.count == 3 && canvas.blocks.allSatisfy { !$0.isPending } }
        #expect(canvas.spared.map(\.path) == ["b.ts"])
        canvas.markSpared()
        #expect(canvas.spared.isEmpty && viewed.contains(canvas.blocks[2]) && !viewed.contains(canvas.blocks[1]))
        #expect(canvas.blocks[2].isCollapsed && !canvas.blocks[1].isCollapsed)
        canvas.present(nil)
    }
}

@Test @MainActor func importsOfAWholeFileFold() throws {
    let source = "import a from 'a';\nimport b from 'b';\nimport c from 'c';\n\nrun(a, b, c);"
    let file = Block(path: "app.ts", owner: "owner", content: .ready(Diff(file: source, path: "app.ts")))
    let digest = try #require(digests(file.layout(metrics())).first)
    #expect(digest.folded == [0..<3])
    #expect(file.tally(Rules()).changed == 0)
}

@Test @MainActor func rulesAreRemembered() async throws {
    try await withStore { store in
        let preferences = Preferences(store: store)
        #expect(preferences.rules == Rules())
        preferences.rules[.relocation] = .all
        preferences.rules[.blankLines] = .show
        preferences.rules.isOn = false
        let next = Preferences(store: store).rules
        #expect(next == preferences.rules && next[.relocation] == .all && next[.blankLines] == .show && !next.isOn)
        #expect(next[.imports] == .safe && Preferences(store: store).style.rules == next)
    }
}

@Test @MainActor func whatIsSaidOfFoldedLinesGoesWithSmartReading() async throws {
    let (canvas, scroll, block) = try await open(mixed)
    defer { withExtendedLifetime(scroll) {} }
    let digest = try #require(digests(block.layout(canvas.metrics)).first)
    canvas.hover(Canvas.Hover(block: block.id, digest: digest, isLink: false))
    #expect(canvas.toolTip?.isEmpty == false)
    var rules = Rules()
    rules.isOn = false
    canvas.apply(Style(rules: rules), sieve: Sieve())
    #expect(canvas.hoveredDigest == nil && canvas.toolTip == nil)
    canvas.present(nil)
}
