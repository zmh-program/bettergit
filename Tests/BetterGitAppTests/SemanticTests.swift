import AppKit
import Foundation
import Synchronization
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let cart = "cart.test.ts"
private let scenarios = """
    @@ -1,8 +1,9 @@
     describe('cart', () => {
    -  it('adds an item', () => {
    -    add()
    -  })
    +  it('adds two items', () => {
    +    add()
    +    add()
    +  })
       it('keeps totals', () => {
         total()
       })
     })

    """

private let tests = SemanticReport(
    .tests,
    items: [
        SemanticItem(
            "adds an item", group: "cart", action: .removed, location: SemanticLocation(cart, .left, 2, endLine: 4)),
        SemanticItem(
            "adds two items", group: "cart", action: .added, location: SemanticLocation(cart, .right, 2, endLine: 5)),
    ])

private let packages = SemanticReport(
    .dependencies,
    items: [
        SemanticItem("react", group: "Direct", action: .upgraded, before: "18.2.0", after: "19.0.0"),
        SemanticItem("left-pad", group: "Direct", action: .removed, before: "1.3.0"),
        SemanticItem("scheduler", group: "Transitive", action: .upgraded, before: "0.23.0", after: "0.25.0"),
        SemanticItem("zod", group: "Direct", action: .downgraded, before: "4.1.0", after: "3.9.0"),
    ])

private func api(_ callers: [SemanticLocation]) -> SemanticReport {
    SemanticReport(
        .api,
        items: [
            SemanticItem(
                "load", group: "Functions", action: .changed, level: .attention, before: "load(id: string): User",
                after: "load(id: string, fresh: boolean): User", location: SemanticLocation("api.ts", .right, 2),
                related: callers)
        ])
}

private final class Count: Sendable {
    private let number = Mutex(0)
    var value: Int { number.withLock { $0 } }
    func add() { number.withLock { $0 += 1 } }
}

private nonisolated(unsafe) var scrollKey = 0

// Shown line by line, so that only what is tested decides which rows there are.
private func style(readsMeaning: Bool = true) -> Style {
    var style = Style(readsMeaning: readsMeaning)
    style.rules.isOn = false
    return style
}

@MainActor private func canvas(_ width: CGFloat = 900) -> Canvas {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 600))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    objc_setAssociatedObject(canvas, &scrollKey, scroll, .OBJC_ASSOCIATION_RETAIN)
    canvas.apply(style(), sieve: Sieve())
    canvas.fit(width)
    return canvas
}

@MainActor private func present(_ changes: [Change], _ backend: Fixture, on canvas: Canvas) async throws -> [Block] {
    var backend = backend
    backend.compare = { _ in .fixture(changes) }
    canvas.present(try await book([.commit(1)], backend))
    try await reach { !canvas.blocks.isEmpty && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())
    return canvas.blocks.filter(\.isFile)
}

@MainActor private func open(_ report: SemanticReport, _ path: String, _ patch: String? = nil, on canvas: Canvas)
    async throws -> Block
{
    var backend = Fixture(meaning: { _ in report })
    if let patch { backend.patch = { _ in patch } }
    return try #require(try await present([.fixture(path)], backend, on: canvas).first)
}

@MainActor private func brief(
    _ report: SemanticReport, width: CGFloat = 900, openings: Brief.Openings = Brief.Openings(),
    isFollowed: Bool = false
) -> Brief {
    Brief(
        Brief.Source(report), lines: [], metrics: Metrics(style: Style(), width: width), openings: openings,
        isFollowed: isFollowed)
}

@MainActor private func rows(of block: Block, on canvas: Canvas) -> [Layout.Row] {
    block.layout(canvas.metrics)?.rows ?? []
}

@MainActor private func words(of block: Block, on canvas: Canvas) -> [String] {
    guard let brief = block.layout(canvas.metrics)?.brief else { return [] }
    return brief.rows.map(brief.words).filter { !$0.isEmpty }
}

private func facts(_ range: Range<Int>) -> [Layout.Row] { range.map(Layout.Row.fact) }
private func lines(_ range: Range<Int>) -> [Layout.Row] { range.map(Layout.Row.line) }
private func all(_ parts: [Layout.Row]...) -> [Layout.Row] { parts.flatMap { $0 } }

// MARK: What is said

@Test @MainActor func dependenciesSayWhatTheProjectAsksForBeforeWhatComesAlong() {
    let folded = brief(packages)
    #expect(folded.rows == [.summary, .group(0), .item(0), .item(1), .item(3), .group(1), .edge])
    #expect(folded.words(.summary) == "3 dependencies 1 removed 1 downgraded 1 upgraded 1 transitive")
    #expect(folded.words(.item(0)) == "Upgraded, react, 18.2.0 to 19.0.0")
    #expect(folded.words(.item(1)) == "Removed, left-pad, 1.3.0")
    #expect(folded.words(.group(1)) == "Transitive 1")
    #expect(folded.deed(.group(0)) == nil && folded.deed(.group(1)) == .group(1) && folded.isFolded(1))

    let opened = brief(packages, openings: Brief.Openings(groups: ["Transitive"]))
    #expect(opened.rows == [.summary, .group(0), .item(0), .item(1), .item(3), .group(1), .item(2), .edge])
}

@Test @MainActor func versionsStandInOneColumn() {
    let brief = brief(packages)
    let versions = [Brief.Row.item(0), .item(1), .item(3)].compactMap { row in
        brief.rows.firstIndex(of: row).flatMap { brief.settings[$0].pieces[safe: 1]?.x }
    }
    #expect(versions.count == 3 && Set(versions).count == 1)
}

@Test @MainActor func dependenciesThatOnlyComeAlongAreNotFoldedAway() {
    let items = packages.items.filter { $0.group == "Transitive" }
    #expect(brief(SemanticReport(.dependencies, items: items)).rows == [.summary, .group(0), .item(0), .edge])
}

@Test @MainActor func missingTranslationsAreGroupedByTheirCopy() {
    let report = SemanticReport(
        .translations,
        items: [
            SemanticItem("en", group: "cart.empty", action: .changed, before: "No items", after: "Your cart is empty"),
            SemanticItem("de", group: "cart.empty", action: .missing, level: .attention),
        ], partial: true)
    let brief = brief(report)
    #expect(brief.rows == [.summary, .group(0), .item(0), .item(1), .remark, .edge])
    #expect(brief.words(.summary) == "2 translations 1 missing 1 changed")
    let missing = brief.settings[3]
    #expect(missing.sign?.tone == .warning && missing.pieces.map(\.text) == ["de", "Missing"])
    #expect(!brief.words(.remark).isEmpty)
}

@Test @MainActor func whatDoesNotFitGoesOnBelow() throws {
    let long = String(repeating: "one word after another ", count: 12)
    let report = SemanticReport(
        .translations, items: [SemanticItem("en", group: "help", action: .changed, before: long, after: long + "ends")])
    for width in [420.0, 900.0] {
        let brief = brief(report, width: width)
        let setting = try #require(brief.rows.firstIndex(of: .item(0)).map { brief.settings[$0] })
        #expect(setting.bands.map(\.kind) == [.removed, .added])
        #expect(setting.pieces.allSatisfy { $0.x + $0.width <= brief.right + 1 })
        let last = try #require(setting.pieces.map(\.line).max())
        #expect(setting.height >= CGFloat(last + 1) * brief.fonts.line)
    }
}

@Test @MainActor func longListsShowTheirBeginning() {
    let items = (1...100).map { SemanticItem("package-\($0)", group: "Direct", action: .added, after: "1.0.0") }
    let report = SemanticReport(.dependencies, items: items)
    let short = brief(report)
    #expect(short.rows.count == 44 && short.rows.contains(.more(.items(0), 60)))
    #expect(short.deed(.more(.items(0), 60)) == .list(.items(0)))
    let whole = brief(report, openings: Brief.Openings(lists: [short.source.name(of: .items(0))]))
    #expect(whole.rows.count == 103)
}

// MARK: In the reader

@Test @MainActor func scenariosStandForTheirLinesUntilTheyAreOpened() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try await open(tests, cart, scenarios, on: canvas)
    #expect(block.isBare && block.hasFaces && block.canExpand && !block.isFullyRevealed)
    #expect(
        words(of: block, on: canvas) == [
            "2 scenarios 1 removed 1 added", "cart", "Removed, adds an item", "Added, adds two items",
        ])
    #expect(rows(of: block, on: canvas) == facts(0..<5))

    let scenario = Canvas.Fact(block: block.id, row: .item(1))
    canvas.press(scenario, in: block)
    #expect(rows(of: block, on: canvas) == all(facts(0..<4), lines(4..<8), facts(4..<5)))
    canvas.press(scenario, in: block)
    #expect(rows(of: block, on: canvas) == facts(0..<5))

    canvas.perform(.expand, on: block)
    #expect(block.isFullyRevealed)
    #expect(
        rows(of: block, on: canvas)
            == all(facts(0..<3), lines(1..<4), facts(3..<4), lines(4..<8), facts(4..<5)))
}

@Test @MainActor func commentsAndNotesStayInSightWhereTheirLinesWait() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try await open(tests, cart, scenarios, on: canvas)
    block.attach([.fixture("inside", cart, line: 3), .fixture("outside", cart, line: 7)])
    canvas.relayout(keeping: .init())
    // What is being discussed is there to be read.
    #expect(
        rows(of: block, on: canvas)
            == all(facts(0..<4), lines(4..<6), [.thread(0)], lines(6..<8), [.thread(1), .fact(4)]))

    canvas.press(Canvas.Fact(block: block.id, row: .item(1)), in: block)
    #expect(rows(of: block, on: canvas) == all(facts(0..<4), [.thread(0), .thread(1), .fact(4)]))

    let note = ReviewSegment(
        side: .right, line: 4, endLine: 4, start: 4, end: 9, quote: "add()", explanation: "Adds it twice.")
    block.annotate(.init(path: cart, tier: 1, comment: "Read this.", segments: [note]))
    #expect(
        rows(of: block, on: canvas) == all(facts(0..<4), [.thread(0), .annotation(0), .thread(1), .fact(4)]))
}

@Test @MainActor func schemaChangesStandAboveTheirCode() async throws {
    let path = "db/migrations/7_users.sql"
    let report = SemanticReport(
        .schema,
        items: [
            SemanticItem(
                "email", group: "users", action: .changed, level: .attention, before: "text", after: "citext",
                location: SemanticLocation(path, .right, 2)),
            SemanticItem(
                "age", group: "users", action: .removed, level: .critical, before: "integer", detail: "Column dropped",
                location: SemanticLocation(path, .left, 2)),
        ])
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try await open(report, path, on: canvas)
    #expect(block.isBrief && !block.isBare)
    #expect(rows(of: block, on: canvas) == all(facts(0..<5), lines(0..<3)))
    let brief = try #require(block.layout(canvas.metrics)?.brief)
    #expect(brief.settings.map(\.isCritical) == [false, false, false, true, false])
    #expect(brief.words(.item(1)) == "Removed, age, integer, Column dropped")

    canvas.press(Canvas.Fact(block: block.id, row: .item(1)), in: block)
    #expect(canvas.reviewLocation?.first == 1 && canvas.reviewLocation?.last == 1)
    #expect(canvas.reviewLocation?.side == .left)
}

@Test @MainActor func callersLeadToTheirFiles() async throws {
    let report = api([
        SemanticLocation("page.ts", .right, 2), SemanticLocation("page.ts", .right, 1),
        SemanticLocation("lib/other.ts", .right, 40),
    ])
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(meaning: { $0.path == "api.ts" ? report : nil })
    let blocks = try await present([.fixture("api.ts"), .fixture("page.ts")], backend, on: canvas)
    let block = try #require(blocks.first { $0.path == "api.ts" })
    let page = try #require(blocks.first { $0.path == "page.ts" })
    #expect(page.report == nil && !page.hasFaces)
    #expect(
        words(of: block, on: canvas) == [
            "Functions", "Changed, load, load(id: string): User to load(id: string, fresh: boolean): User",
            "page.ts, lines 2, 1, also changed", "lib/other.ts, line 40",
        ])

    var asked: SemanticLocation?
    canvas.onPlace = { place, _ in asked = place }
    canvas.press(Canvas.Fact(block: block.id, row: .place(item: 0, file: 0), link: 0), in: block)
    #expect(asked == nil && canvas.reviewLocation?.diff == page.diff?.id && canvas.reviewLocation?.first == 2)
    canvas.press(Canvas.Fact(block: block.id, row: .place(item: 0, file: 0), link: 1), in: block)
    #expect(asked == nil && canvas.reviewLocation?.first == 0)
    canvas.press(Canvas.Fact(block: block.id, row: .place(item: 0, file: 1)), in: block)
    #expect(asked == report.items[0].related[2])
}

@Test @MainActor func manyCallersWaitUntilTheyAreAskedFor() async throws {
    let report = api((1...10).map { SemanticLocation("lib/\($0).ts", .right, $0) })
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try await open(report, "api.ts", on: canvas)
    let more = Brief.Row.more(.places(0), 6)
    #expect(block.layout(canvas.metrics)?.brief?.rows.contains(more) == true)
    canvas.press(Canvas.Fact(block: block.id, row: more), in: block)
    let brief = try #require(block.layout(canvas.metrics)?.brief)
    #expect(brief.rows.contains(.place(item: 0, file: 9)) && !brief.rows.contains(more))
}

@Test @MainActor func aCallerThatDidNotChangeIsReadInTheProject() async throws {
    try await withStore { store in
        let text = (1...60).map { "line \($0)" }.joined(separator: "\n")
        let backend = Fixture(text: { _, _ in Document(text: text, binary: false, truncated: false) })
        let browser = browser(backend, store)
        let canvas = canvas()
        defer { canvas.present(nil) }
        browser.canvas = canvas
        browser.jump(to: .commit(1))
        try await reach { browser.book != nil }
        canvas.present(browser.book)
        let block = try #require(canvas.blocks.first { $0.isFile })
        browser.open(SemanticLocation("lib/other.ts", .right, 40), from: block)
        try await reach { browser.page?.blocks.first?.path == "lib/other.ts" }
        canvas.present(browser.book)
        #expect(canvas.reviewLocation?.first == 39 && canvas.pendingPlace == nil)
        #expect(canvas.visible.minY > 0)
    }
}

@Test @MainActor func theSourceIsOneTurnAway() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try await open(tests, cart, scenarios, on: canvas)
    let diff = try #require(block.diff)
    let source = Layout.rows(diff, isSplit: false, revealed: [], threads: [:])
    canvas.apply(style(readsMeaning: false), sieve: Sieve())
    #expect(!block.isBrief && block.hasFaces && rows(of: block, on: canvas) == source)
    canvas.apply(style(), sieve: Sieve())
    #expect(block.isBare && rows(of: block, on: canvas) == facts(0..<5))

    canvas.turn(block)
    #expect(!block.isBrief && rows(of: block, on: canvas) == source)
    canvas.turn(block)
    #expect(block.isBare && rows(of: block, on: canvas) == facts(0..<5))
}

@Test @MainActor func aFileThatNothingIsKnownAboutIsReadAsBefore() async throws {
    for report in [nil, SemanticReport(.tests, items: [])] {
        let canvas = canvas()
        defer { canvas.present(nil) }
        let backend = Fixture(patch: { _ in scenarios }, meaning: { _ in report })
        let block = try #require(try await present([.fixture(cart)], backend, on: canvas).first)
        let diff = try #require(block.diff)
        #expect(!block.isBrief && !block.hasFaces)
        #expect(rows(of: block, on: canvas) == Layout.rows(diff, isSplit: false, revealed: [], threads: [:]))
    }
}

@Test @MainActor func findingOpensTheEntryAroundAMatch() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try await open(tests, cart, scenarios, on: canvas)
    canvas.find("adds two items")
    try await reach { rows(of: block, on: canvas).contains(.line(4)) }
    #expect(block.isBare && !rows(of: block, on: canvas).contains(.line(1)))
    // What belongs to no entry is found in the source.
    canvas.find("total()")
    try await reach { rows(of: block, on: canvas).contains(.line(9)) }
    #expect(!block.isBrief && block.hasFaces)
}

@Test @MainActor func rowsAreDrawnAndCanBeHeard() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try await open(tests, cart, scenarios, on: canvas)
    #expect(!block.isSeen)
    let area = canvas.visible
    let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: area))
    canvas.cacheDisplay(in: area, to: bitmap)
    #expect(block.isSeen)

    let elements = (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
    let scenario = try #require(elements.first { $0.accessibilityLabel() == "Added, adds two items" })
    #expect(scenario.accessibilityPerformPress())
    #expect(rows(of: block, on: canvas).contains(.line(4)))
}

// MARK: Over time

@Test @MainActor func lockfilesOpenOnceTheySayWhatChanged() async throws {
    let changes = [Change.fixture("app.ts"), .fixture("pnpm-lock.yaml")]
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(meaning: { $0.path == "pnpm-lock.yaml" ? packages : nil })
    let lock = try #require(try await present(changes, backend, on: canvas).last)
    #expect(lock.path == "pnpm-lock.yaml" && !lock.isCollapsed && lock.isBare)
    canvas.press(Canvas.Fact(block: lock.id, row: .group(1)), in: lock)
    #expect(words(of: lock, on: canvas).contains("Upgraded, scheduler, 0.23.0 to 0.25.0"))
    // Folded by hand, it stays that way.
    canvas.perform(.toggle, on: lock)
    canvas.apply(style(readsMeaning: false), sieve: Sieve())
    canvas.apply(style(), sieve: Sieve())
    #expect(lock.isCollapsed)

    let plain = try #require(try await present(changes, Fixture(), on: canvas).last)
    #expect(plain.path == "pnpm-lock.yaml" && plain.isCollapsed && !plain.isBrief)
}

@Test @MainActor func whatComesLateLeavesTheLinesThatAreBeingRead() async throws {
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(
        patch: { _ in scenarios },
        meaning: { _ in
            try await Task.sleep(for: .milliseconds(600))
            return tests
        })
    let block = try #require(try await present([.fixture(cart)], backend, on: canvas).first)
    #expect(block.report == nil && block.diff != nil)
    block.isSeen = true
    try await reach { block.report != nil }
    #expect(block.isBrief && !block.isBare)
    #expect(rows(of: block, on: canvas).prefix(5) == facts(0..<5)[...])
    #expect(rows(of: block, on: canvas).contains(.line(1)))
    canvas.turn(block)
    canvas.turn(block)
    #expect(block.isBare)
}

@Test @MainActor func refreshingKeepsWhatIsKnownAndWhatIsOpen() async throws {
    actor Desk {
        private(set) var changes = [Change.fixture(cart)]
        private var report = tests
        private var delay = Duration.zero
        func write(_ changes: [Change], _ report: SemanticReport) {
            (self.changes, self.report, delay) = (changes, report, .milliseconds(300))
        }
        func answer() async throws -> SemanticReport {
            try await Task.sleep(for: delay)
            return report
        }
    }
    let desk = Desk()
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(
        compare: { _ in .fixture(await desk.changes) }, patch: { _ in scenarios },
        meaning: { _ in try await desk.answer() })
    let subject = Subject(repo: .fixture("one"), kind: .branch("topic", base: "main"))
    let book = try await book([subject], backend)
    canvas.present(book)
    let block = try #require(canvas.blocks.first { $0.isFile })
    try await reach { block.report == tests }
    canvas.relayout(keeping: .init())
    canvas.press(Canvas.Fact(block: block.id, row: .item(1)), in: block)

    let later = SemanticReport(.tests, items: [tests.items[1]])
    await desk.write([.fixture(cart, 5, 1)], later)
    book.refresh()
    try await reach { block.change?.additions == 5 }
    #expect(block.report == tests)
    #expect(block.layout(canvas.metrics)?.brief?.opened == [1])
    try await reach { block.report == later }
    #expect(block.layout(canvas.metrics)?.brief?.opened == [0])
}

@Test @MainActor func leavingStopsTheWorkAndComingBackAsksAgain() async throws {
    let (begun, stopped) = (Count(), Count())
    let backend = Fixture(
        compare: { _ in .fixture([.fixture("a.ts"), .fixture("b.ts")]) },
        meaning: { _ in
            begun.add()
            do { try await Task.sleep(for: .seconds(60)) } catch {
                stopped.add()
                throw error
            }
            return nil
        })
    let page = try await Page.open(.commit(1), backend: backend)
    // The lines do not wait for what takes long.
    #expect(page.blocks.count == 2 && page.blocks.allSatisfy { $0.diff != nil })
    page.resume()
    #expect(begun.value == 2)
    page.suspend()
    try await reach { stopped.value == 2 }
    page.resume()
    try await reach { begun.value == 4 }
    page.suspend()
}

@Test @MainActor func readingTheMeaningIsRemembered() async throws {
    try await withStore { store in
        let preferences = Preferences(store: store)
        #expect(preferences.readsMeaning && preferences.highlightsChanges && preferences.style.readsMeaning)
        (preferences.readsMeaning, preferences.highlightsChanges) = (false, false)
        let later = Preferences(store: store)
        #expect(!later.readsMeaning && !later.highlightsChanges && !later.style.readsMeaning)
    }
}

// MARK: Images

private func picture(_ width: Int, _ height: Int) throws -> PreviewFile {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
    let data = try #require(image.representation(using: .png, properties: [:]))
    return PreviewFile(path: "logo.png", kind: .image, data: data, text: nil, byteCount: data.count)
}

@Test @MainActor func imagesAreHeldAgainstEachOtherAtOneScale() async throws {
    let darkroom = Darkroom()
    let grown = try Exhibit(old: Shot(picture(40, 20)), new: Shot(picture(40, 40)), remark: nil)
    #expect(darkroom.differences(in: grown) == nil)
    let visual = try #require(await darkroom.compare(grown))
    #expect(visual.overlay.width == 40 && visual.overlay.height == 40)
    #expect(abs(visual.changedFraction - 0.5) < 0.05)
    #expect(darkroom.differences(in: grown)?.changedFraction == visual.changedFraction)

    let same = try Exhibit(old: Shot(picture(40, 40)), new: Shot(picture(40, 40)), remark: nil)
    #expect(await darkroom.compare(same)?.changedFraction == 0)
    let added = try Exhibit(old: nil, new: Shot(picture(40, 40)), remark: nil)
    #expect(await darkroom.compare(added) == nil)
}

@Test @MainActor func imagesSayHowMuchOfThemChanged() {
    #expect(ExhibitView.extent(of: 0) == "No visible difference")
    #expect(ExhibitView.extent(of: 0.0002) == "Less than 0.1% changed")
    #expect(ExhibitView.extent(of: 0.5) == "50% changed")
}
