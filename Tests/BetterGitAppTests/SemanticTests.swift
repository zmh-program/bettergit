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

private func api(_ references: [SemanticLocation]) -> SemanticReport {
    SemanticReport(
        .api,
        items: [
            SemanticItem(
                "load", group: "Functions", action: .changed, level: .attention, before: "load(id: string): User",
                after: "load(id: string, fresh: boolean): User", location: SemanticLocation("api.ts", .right, 2),
                related: references)
        ])
}

private final class Count: Sendable {
    private let number = Mutex(0)
    var value: Int { number.withLock { $0 } }
    func add() { number.withLock { $0 += 1 } }
}

// Holds up an answer until the test lets it through.
private final class Gate: Sendable {
    private let isOpen = Mutex(false)
    func open() { isOpen.withLock { $0 = true } }
    func pass() async throws { while !isOpen.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) } }
}

// What a refresh finds, which changes while a page is open.
private actor Desk {
    private(set) var changes: [Change]
    private(set) var patch = scenarios
    private(set) var head = "head"
    private var answer: @Sendable () async throws -> SemanticReport?

    init(_ changes: [Change] = [.fixture(cart)], _ answer: @escaping @Sendable () async throws -> SemanticReport?) {
        (self.changes, self.answer) = (changes, answer)
    }

    func write(
        _ changes: [Change], _ patch: String = scenarios, head: String = "head",
        _ answer: @escaping @Sendable () async throws -> SemanticReport?
    ) {
        (self.changes, self.patch, self.head, self.answer) = (changes, patch, head, answer)
    }

    func ask() async throws -> SemanticReport? { try await answer() }

    nonisolated var backend: Fixture {
        Fixture(
            compare: { _ in .fixture(await self.changes, head: await self.head) },
            patch: { _ in await self.patch }, meaning: { _ in try await self.ask() })
    }
}

private let edited = scenarios.replacingOccurrences(of: "adds two items", with: "adds a few items")
private let later = SemanticReport(.tests, items: [tests.items[1]])

private func document(_ word: String) -> Document {
    let text = (1...60).map { "\(word) \($0)" }.joined(separator: "\n")
    return Document(text: text, binary: false, truncated: false)
}

private func change(_ path: String, _ kind: ChangeKind, from oldPath: String? = nil) -> Change {
    Change(path: path, oldPath: oldPath, kind: kind, additions: 1, deletions: 1, binary: false)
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
    let block = try #require(try await present([.fixture(path)], backend, on: canvas).first)
    try await reach { block.report != nil }
    canvas.relayout(keeping: .init())
    return block
}

// A branch that is read again whenever the desk changes.
@MainActor private func open(_ desk: Desk, on canvas: Canvas) async throws -> (book: Book, block: Block) {
    let book = try await book([Subject(repo: .fixture("one"), kind: .branch("topic", base: "main"))], desk.backend)
    canvas.present(book)
    let block = try #require(canvas.blocks.first { $0.isFile })
    return (book, block)
}

@MainActor private func brief(
    _ report: SemanticReport, width: CGFloat = 900, openings: Brief.Openings = Brief.Openings(),
    isFollowed: Bool = false
) -> Brief {
    Brief(
        Brief.Source(report), lines: [], metrics: Metrics(style: Style(), width: width), openings: openings,
        isFollowed: isFollowed)
}

@MainActor private func summary(of report: SemanticReport) -> String { brief(report).words(.summary) }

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

@Test @MainActor func referencesSayWhichVersionTheyAreIn() {
    let places = [
        SemanticLocation("page.ts", .left, 4), SemanticLocation("page.ts", .right, 6),
        SemanticLocation("page.ts", .left, 9), SemanticLocation("page.ts", .left, 4),
    ]
    let source = Brief.Source(api(places), touched: [Brief.Version(path: "page.ts", side: .right)])
    let brief = Brief(source, lines: [], metrics: Metrics(style: Style(), width: 900), isFollowed: true)
    #expect(brief.words(.place(item: 0, file: 0)) == "page.ts, lines 4, 9 in the old version")
    #expect(brief.words(.place(item: 0, file: 1)) == "page.ts, line 6, also changed")
    #expect(brief.deed(.place(item: 0, file: 0), link: 1) == .place(places[2]))
    let texts = brief.settings.flatMap { $0.pieces.map(\.text) }
    #expect(texts.contains("3 possible references") && texts.contains("Old version"))

    let gone = SemanticItem("save", group: "Functions", action: .removed, related: [SemanticLocation("b.ts", .left, 1)])
    let several = SemanticReport(.api, items: api(places).items + [gone])
    #expect(summary(of: several) == "2 signatures 1 removed 1 changed 4 possible references in 2 files")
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

@Test @MainActor func referencesLeadToTheirLines() async throws {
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
    try await reach { block.report != nil }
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

@Test @MainActor func manyReferencesWaitUntilTheyAreAskedFor() async throws {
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

@Test @MainActor func aReferenceOutsideTheChangeIsReadInItsOwnVersion() async throws {
    try await withStore { store in
        let backend = Fixture(text: { _, ref in document(ref) })
        let browser = browser(backend, store)
        let canvas = canvas()
        defer { canvas.present(nil) }
        browser.canvas = canvas
        for (side, ref) in [(Side.right, "head"), (.left, "base")] {
            browser.jump(to: .commit(1))
            try await reach { browser.page?.subject == Subject.commit(1) }
            canvas.present(browser.book)
            let block = try #require(canvas.blocks.first { $0.isFile })
            browser.open(SemanticLocation("lib/other.ts", side, 40), from: block)
            // The comparison was read at these two, whatever the subject stands for by now.
            try await reach { browser.page?.subject.kind == .file("lib/other.ts", ref: ref) }
            canvas.present(browser.book)
            #expect(browser.page?.blocks.first?.diff?.lines.first?.text == "\(ref) 1")
            #expect(canvas.reviewLocation?.first == 39 && canvas.pendingPlace == nil)
            #expect(canvas.visible.minY > 0 || canvas.isGliding)
        }
    }
}

@Test @MainActor func aDeletedFileThatIsHiddenIsReadBeforeTheChange() async throws {
    try await withStore { store in
        let changes = [Change.fixture("api.ts"), change("page.test.ts", .deleted)]
        let report = api([SemanticLocation("page.test.ts", .left, 40)])
        let backend = Fixture(
            compare: { _ in .fixture(changes) },
            text: { _, ref in
                guard ref == "base" else { throw Fixture.Failure() }
                return document(ref)
            }, meaning: { $0.path == "api.ts" ? report : nil })
        let browser = browser(backend, store)
        let canvas = canvas()
        defer { canvas.present(nil) }
        browser.canvas = canvas
        canvas.onPlace = { browser.open($0, from: $1) }
        canvas.apply(style(), sieve: Sieve(categories: [.tests]))
        browser.jump(to: .commit(1))
        try await reach { browser.book != nil }
        canvas.present(browser.book)
        let files = canvas.blocks.filter(\.isFile)
        let block = try #require(files.first)
        #expect(files.count == 1 && block.path == "api.ts")
        try await reach { block.report != nil }
        canvas.press(Canvas.Fact(block: block.id, row: .place(item: 0, file: 0)), in: block)
        try await reach { browser.page?.subject.kind == .file("page.test.ts", ref: "base") }
        canvas.present(browser.book)
        #expect(canvas.reviewLocation?.first == 39)
    }
}

@Test @MainActor func whatIsSavedInAWorktreeIsNotReadFromItsHead() async throws {
    try await withStore { store in
        let changes = [
            Change.fixture("api.ts"), .fixture("lib/edited.ts"), change("lib/new.ts", .untracked),
            change("lib/gone.ts", .deleted), change("lib/moved.ts", .renamed, from: "lib/old.ts"),
        ]
        let backend = Fixture(
            compare: { _ in .working(changes) }, text: { _, ref in document(ref) },
            version: { _, side in
                guard side == .right else { throw Fixture.Failure() }
                return document("saved")
            })
        let tree = Worktree(path: "/fixture/tree", branch: "topic", sha: "c1")
        let subject = Subject(repo: .fixture("one"), kind: .worktree(tree, base: nil))
        let browser = browser(backend, store)
        let canvas = canvas()
        defer { canvas.present(nil) }
        browser.canvas = canvas

        @MainActor func returnToChanges() async throws -> Block {
            browser.jump(to: subject)
            try await reach { browser.page?.subject == subject }
            canvas.present(browser.book)
            return try #require(canvas.blocks.first { $0.isFile })
        }
        // What did not change is the same in both.
        for (path, first) in [("lib/edited.ts", "saved 1"), ("lib/new.ts", "saved 1"), ("lib/other.ts", "base 1")] {
            let block = try await returnToChanges()
            browser.open(SemanticLocation(path, .right, 40), from: block)
            try await reach { browser.page?.subject.kind == .saved(path, in: tree) }
            canvas.present(browser.book)
            #expect(browser.section == .worktrees && browser.selection?.item == subject.item && !browser.hasFiles)
            #expect(browser.page?.blocks.first?.diff?.lines.first?.text == first)
            #expect(canvas.reviewLocation?.first == 39)
        }
        let block = try await returnToChanges()
        browser.follow("/lib/other.md", from: block)
        #expect(browser.selection?.kind == .saved("lib/other.md", in: tree))
        browser.open(SemanticLocation("lib/gone.ts", .left, 40), from: try await returnToChanges())
        try await reach { browser.page?.subject.kind == .file("lib/gone.ts", ref: "base") }

        for path in ["lib/gone.ts", "lib/old.ts"] {
            let gone = Subject(repo: subject.repo, kind: .saved(path, in: tree))
            await #expect(throws: (any Error).self) { try await Page.open(gone, backend: backend) }
        }
    }
}

@Test @MainActor func aSavedFileFollowsWhatHappensToIt() async throws {
    let path = "lib/other.ts"
    let desk = Desk([]) { nil }
    let backend = Fixture(
        compare: { _ in .working(await desk.changes) }, text: { _, ref in document(ref) },
        version: { _, _ in document("saved") })
    let tree = Worktree(path: "/fixture/tree", branch: "topic", sha: "c1")
    let page = try await Page.open(Subject(repo: .fixture("one"), kind: .saved(path, in: tree)), backend: backend)
    let block = try #require(page.blocks.first)
    #expect(block.diff?.lines.first?.text == "base 1")
    await desk.write([.fixture(path)]) { nil }
    page.invalidate()
    try await reach { block.diff?.lines.first?.text == "saved 1" }
    await desk.write([change(path, .deleted)]) { nil }
    page.invalidate()
    try await reach { block.diff == nil }
    #expect(block.notice?.isEmpty == false)
}

@Test @MainActor func linesThatTheHunksLeaveOutAreReadInTheirFile() async throws {
    let hunk = "@@ -10,2 +10,2 @@\n same\n-old\n+new\n"
    let places = [
        SemanticLocation("page.ts", .right, 40), SemanticLocation("page.ts", .right, 4, endLine: 11),
        SemanticLocation("page.ts", .right, 11), SemanticLocation("view.ts", .left, 11),
        SemanticLocation("view.ts", .right, 11),
    ]
    let report = api(places)
    let backend = Fixture(
        patch: { $0.path == "api.ts" ? "@@ -1,2 +1,2 @@\n same\n-old\n+new\n" : hunk },
        meaning: { $0.path == "api.ts" ? report : nil })
    let canvas = canvas()
    defer { canvas.present(nil) }
    let changes = [Change.fixture("api.ts"), .fixture("page.ts"), change("scene.ts", .renamed, from: "view.ts")]
    let blocks = try await present(changes, backend, on: canvas)
    let block = try #require(blocks.first { $0.path == "api.ts" })
    let scene = try #require(blocks.first { $0.path == "scene.ts" })
    try await reach { block.report != nil }
    var asked: [SemanticLocation] = []
    canvas.onPlace = { place, _ in asked.append(place) }
    for (link, place) in [(0, places[0]), (1, places[1])] {
        canvas.press(Canvas.Fact(block: block.id, row: .place(item: 0, file: 0), link: link), in: block)
        #expect(asked.last == place && canvas.reviewLocation == nil)
    }
    canvas.press(Canvas.Fact(block: block.id, row: .place(item: 0, file: 0), link: 2), in: block)
    #expect(asked.count == 2 && canvas.reviewLocation?.first == 2)
    // A file that was renamed holds the old lines of its old name, and nothing that goes by that name now.
    canvas.press(Canvas.Fact(block: block.id, row: .place(item: 0, file: 1)), in: block)
    #expect(asked.count == 2 && canvas.reviewLocation?.diff == scene.diff?.id && canvas.reviewLocation?.first == 1)
    canvas.press(Canvas.Fact(block: block.id, row: .place(item: 0, file: 2)), in: block)
    #expect(asked.last == places[4])
}

@Test @MainActor func aPlaceInAFileThatIsStillReadIsGoneToOnceItIsKnownWhere() async throws {
    let gate = Gate()
    let backend = Fixture(
        compare: { _ in .fixture([.fixture("api.ts", 2_000), .fixture("page.ts")]) },
        patch: { change in
            if change.path == "page.ts" { try? await gate.pass() }
            return "@@ -10,2 +10,2 @@\n same\n-old\n+new\n"
        })
    let canvas = canvas()
    defer { canvas.present(nil) }
    canvas.present(try await book([.commit(1)], backend))
    let files = canvas.blocks.filter(\.isFile)
    let (block, page) = (try #require(files.first), try #require(files.last))
    #expect(page.isPending)
    var asked: SemanticLocation?
    canvas.onPlace = { place, _ in asked = place }
    let place = SemanticLocation("page.ts", .right, 40)
    canvas.go(to: place, from: block)
    #expect(asked == nil && canvas.pendingPlace != nil)
    gate.open()
    try await reach { !page.isPending }
    canvas.resolvePlace()
    try await reach { asked == place }
    #expect(canvas.pendingPlace == nil)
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
        let asked = Count()
        let backend = Fixture(
            patch: { _ in scenarios },
            meaning: { _ in
                asked.add()
                return report
            })
        let block = try #require(try await present([.fixture(cart)], backend, on: canvas).first)
        try await reach { asked.value == 1 }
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
    #expect(block.seen == nil)
    let area = canvas.visible
    let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: area))
    canvas.cacheDisplay(in: area, to: bitmap)
    #expect(block.seen != nil)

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
    try await reach { lock.report != nil }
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

@Test @MainActor func aLockfileInSightStaysFoldedWhenItsMeaningComesLate() async throws {
    let gate = Gate()
    let changes = [Change.fixture("app.ts"), .fixture("pnpm-lock.yaml")]
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(meaning: { change in
        guard change.path == "pnpm-lock.yaml" else { return nil }
        try await gate.pass()
        return packages
    })
    let lock = try #require(try await present(changes, backend, on: canvas).last)
    #expect(lock.isCollapsed && lock.sight == .opening)
    lock.seen = 0
    gate.open()
    try await reach { lock.report != nil }
    #expect(lock.isCollapsed && !lock.isBrief)
    canvas.perform(.toggle, on: lock)
    #expect(!lock.isCollapsed && lock.isBare)
}

@Test @MainActor func linesDoNotWaitForWhatTheyMean() async throws {
    let backend = Fixture(
        patch: { _ in scenarios },
        meaning: { _ in
            try await Task.sleep(for: .seconds(60))
            return tests
        })
    var quickest = Duration.seconds(60)
    for number in 1...5 {
        let start = ContinuousClock.now
        let page = try await Page.open(.commit(number), backend: backend)
        quickest = min(quickest, start.duration(to: .now))
        let block = try #require(page.blocks.first)
        #expect(block.diff != nil && block.report == nil)
        page.suspend()
    }
    // A busy test run can hold up some of them.
    #expect(quickest < .milliseconds(100))
}

@Test @MainActor func onlyLinesThatWereReadHoldBackWhatTheyMean() {
    func block(_ sight: Block.Sight, seen: TimeInterval?) -> Block {
        let block = Block(.fixture(cart), owner: "one")
        block.show(.ready(Diff(patch: scenarios, path: cart)))
        _ = block.come(into: sight)
        block.seen = seen
        block.receive(tests)
        return block
    }
    let justNow = ProcessInfo.processInfo.systemUptime + 60
    for fresh in [block(.opening, seen: nil), block(.opening, seen: justNow), block(.none, seen: 0)] {
        #expect(fresh.isBare)
    }
    let inside = block(.lines, seen: 0)
    #expect(inside.isBrief && !inside.isBare)
    let beginning = block(.opening, seen: 0)
    #expect(!beginning.isBrief && beginning.hasFaces)
    beginning.turn()
    #expect(beginning.isBare)
}

@Test @MainActor func whatComesLateLeavesTheLinesThatAreBeingRead() async throws {
    let gate = Gate()
    let canvas = canvas()
    defer { canvas.present(nil) }
    let backend = Fixture(
        patch: { _ in scenarios },
        meaning: { _ in
            try await gate.pass()
            return tests
        })
    let block = try #require(try await present([.fixture(cart)], backend, on: canvas).first)
    let (shown, tops) = (rows(of: block, on: canvas), canvas.tops)
    #expect(block.report == nil && !shown.isEmpty && block.sight == .opening)
    block.seen = 0
    gate.open()
    try await reach { block.report != nil }
    canvas.relayout(keeping: canvas.position())
    #expect(!block.isBrief && rows(of: block, on: canvas) == shown && canvas.tops == tops)
    // One press away, it comes up as it does elsewhere.
    #expect(block.hasFaces)
    canvas.turn(block)
    #expect(block.isBare && rows(of: block, on: canvas) == facts(0..<5))
}

@Test(arguments: [true, false])
@MainActor func whatComesLateJoinsTheLinesOutOfSight(_ isInside: Bool) async throws {
    let gate = Gate()
    let place = SemanticLocation(cart, .right, 2, endLine: 5)
    let report = SemanticReport(
        .tests, items: [SemanticItem("works", group: "cart", action: .added, location: place)])
    let long = "@@ -0,0 +1,300 @@\n" + (1...300).map { "+line \($0)\n" }.joined()
    let backend = Fixture(
        patch: { _ in long },
        meaning: { _ in
            try await gate.pass()
            return report
        })
    let canvas = canvas()
    defer { canvas.present(nil) }
    let block = try #require(try await present([change(cart, .added)], backend, on: canvas).first)
    block.seen = 0
    let before: Canvas.Position
    if isInside {
        // It comes while the middle of the file is read.
        canvas.scroll(toY: 2_000)
        canvas.arrange()
        #expect(block.sight == .lines)
        before = canvas.position()
        gate.open()
        try await reach { block.report != nil }
        canvas.book?.page?.onUpdate?(.blocks)
    } else {
        // It comes while the beginning is read, which is left later.
        gate.open()
        try await reach { block.report != nil }
        #expect(!block.isBrief)
        canvas.scroll(toY: 2_000)
        before = canvas.position()
        canvas.arrange()
    }
    // Nothing is taken away, and the line under the eye is still where it was.
    #expect(block.isBrief && !block.isBare && rows(of: block, on: canvas).contains(.line(299)))
    let after = canvas.position()
    #expect(before.line != nil && after.line == before.line && abs(after.offset - before.offset) < 1)
    let settings = block.layout(canvas.metrics)?.brief?.settings ?? []
    let height = settings.reduce(0) { $0 + $1.height }
    #expect(height > 0 && abs(canvas.visible.minY - 2_000 - height) < 1)
}

@Test @MainActor func refreshingKeepsWhatIsKnownAndWhatIsOpen() async throws {
    let gate = Gate()
    let desk = Desk { tests }
    let canvas = canvas()
    defer { canvas.present(nil) }
    let (book, block) = try await open(desk, on: canvas)
    try await reach { block.report == tests }
    canvas.relayout(keeping: .init())
    canvas.press(Canvas.Fact(block: block.id, row: .item(1)), in: block)
    let diff = block.diff?.id

    await desk.write([.fixture(cart, 5, 1)]) {
        try await gate.pass()
        return later
    }
    book.refresh()
    try await reach { block.change?.additions == 5 }
    // The lines are the same, so what was said about them stands until it is known anew.
    #expect(block.report == tests && block.diff?.id == diff)
    #expect(block.layout(canvas.metrics)?.brief?.opened == [1])
    gate.open()
    try await reach { block.report == later }
    #expect(block.layout(canvas.metrics)?.brief?.opened == [0])
}

@Test(arguments: [true, false])
@MainActor func newLinesAreNeverSaidToMeanWhatTheOldOnesDid(_ isSlow: Bool) async throws {
    let desk = Desk { tests }
    let canvas = canvas()
    defer { canvas.present(nil) }
    let (book, block) = try await open(desk, on: canvas)
    try await reach { block.report == tests }
    canvas.relayout(keeping: .init())
    #expect(block.isTelling)
    await desk.write([.fixture(cart, 5, 1)], edited) {
        try await Task.sleep(for: .milliseconds(isSlow ? 700 : 10))
        return later
    }
    book.refresh()
    var states: [String] = []
    try await reach {
        let lines = block.diff?.source(.right) == Diff(patch: scenarios, path: cart).source(.right) ? "old" : "new"
        let state = lines + (block.report == nil ? "" : block.report == tests ? " earlier" : " later")
        if states.last != state { states.append(state) }
        // The way back to it stays, so the header does not flicker.
        return !block.hasFaces || block.report == later
    }
    #expect(states == (isSlow ? ["old earlier", "new", "new later"] : ["old earlier", "new later"]))
    #expect(block.isBare)
}

@Test(arguments: [ChangeKind.conflicted, .typeChanged])
@MainActor func whatCanNoLongerBeToldIsNotLeftBehind(_ kind: ChangeKind) async throws {
    let desk = Desk { tests }
    let canvas = canvas()
    defer { canvas.present(nil) }
    let (book, block) = try await open(desk, on: canvas)
    try await reach { block.report == tests }
    await desk.write([change(cart, kind)]) { tests }
    book.refresh()
    try await reach { block.change?.kind == kind }
    #expect(block.report == nil && !block.isBrief && !block.hasFaces && block.diff != nil)
}

@Test(arguments: [scenarios, edited])
@MainActor func aFailedAnswerTakesTheLastOneWithIt(_ patch: String) async throws {
    let desk = Desk { tests }
    let canvas = canvas()
    defer { canvas.present(nil) }
    let (book, block) = try await open(desk, on: canvas)
    try await reach { block.report == tests }
    await desk.write([.fixture(cart, 5, 1)], patch) { throw Fixture.Failure() }
    book.refresh()
    try await reach { block.change?.additions == 5 && block.report == nil && !block.hasFaces }
    #expect(block.diff?.source(.right) == Diff(patch: patch, path: cart).source(.right))
    // The next refresh asks again, although nothing else changed.
    await desk.write([.fixture(cart, 5, 1)], patch) { later }
    book.refresh()
    try await reach { block.report == later }
}

@Test @MainActor func aSlowReadDoesNotReplaceWhatIsNewer() async throws {
    let (reads, finished, gate) = (Count(), Count(), Gate())
    let desk = Desk([.fixture("a.ts", 2_000), .fixture("b.ts")]) { nil }
    var backend = desk.backend
    backend.patch = { change in
        guard change.path == "b.ts" else { return scenarios }
        reads.add()
        guard reads.value == 1 else { return edited }
        try? await gate.pass()
        finished.add()
        return scenarios
    }
    let subject = Subject(repo: .fixture("one"), kind: .branch("topic", base: "main"))
    let page = try await Page.open(subject, backend: backend)
    defer { page.suspend() }
    page.resume()
    try await reach { reads.value == 1 }
    await desk.write([.fixture("a.ts", 2_000), .fixture("b.ts")], head: "later") { nil }
    page.invalidate()
    let block = try #require(page.blocks.last)
    try await reach { block.diff != nil }
    gate.open()
    try await reach { finished.value == 1 }
    try await Task.sleep(for: .milliseconds(30))
    #expect(block.diff?.source(.right).contains("adds a few items") == true)
}

// Stands for a file of a worktree that is saved while it is read.
private struct Shelter {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var file: URL { folder.appendingPathComponent(cart) }
    var subject: Subject {
        let tree = Worktree(path: folder.path, branch: "main", sha: "c1")
        return Subject(repo: .fixture("one"), kind: .worktree(tree, base: nil))
    }

    func save(_ text: String, at time: Double) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: time)], ofItemAtPath: file.path)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test @MainActor func anEditWhileAFileIsReadIsNotMissed() async throws {
    let (shelter, reads) = (Shelter(), Count())
    defer { shelter.remove() }
    try shelter.save(scenarios, at: 1_000_000)
    let backend = Fixture(
        compare: { _ in .working([.fixture(cart)], in: shelter.folder.path) },
        patch: { _ in
            let text = try? String(contentsOf: shelter.file, encoding: .utf8)
            reads.add()
            // Saved right after it was read, with as many lines as before.
            if reads.value == 1 { try? shelter.save(edited, at: 1_000_060) }
            return text ?? ""
        })
    let page = try await Page.open(shelter.subject, backend: backend)
    defer { page.suspend() }
    let block = try #require(page.blocks.first)
    #expect(block.diff?.source(.right).contains("adds two items") == true)
    page.resume()
    try await reach { block.diff?.source(.right).contains("adds a few items") == true }
}

@Test @MainActor func anAnswerAboutAFileThatWasSavedAgainIsNotTaken() async throws {
    let (shelter, answers, gate) = (Shelter(), Count(), Gate())
    defer { shelter.remove() }
    try shelter.save(scenarios, at: 1_000_000)
    let backend = Fixture(
        compare: { _ in .working([.fixture(cart)], in: shelter.folder.path) }, patch: { _ in scenarios },
        meaning: { _ in
            try await gate.pass()
            answers.add()
            return tests
        })
    let page = try await Page.open(shelter.subject, backend: backend)
    defer { page.suspend() }
    let block = try #require(page.blocks.first)
    try shelter.save(edited, at: 1_000_060)
    gate.open()
    try await reach { answers.value == 1 }
    try await Task.sleep(for: .milliseconds(30))
    #expect(block.diff != nil && block.report == nil)
    page.resume()
    try await reach { block.report == tests }
    #expect(answers.value >= 2)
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
    #expect(page.blocks.count == 2 && page.blocks.allSatisfy { $0.diff != nil })
    page.resume()
    try await reach { begun.value == 2 }
    page.suspend()
    try await reach { stopped.value == 2 }
    page.resume()
    try await reach { begun.value == 4 }
    page.suspend()
}

@Test @MainActor func quickSwitchesOnlyFinishWhatIsReadInTheEnd() async throws {
    let stopped = Count()
    let backend = Fixture(
        compare: { comparison in
            guard case .commit(let sha) = comparison else { throw Fixture.Failure() }
            return .fixture([.fixture("\(sha).test.ts")])
        }, patch: { _ in scenarios },
        meaning: { change in
            guard change.path != "c3.test.ts" else { return tests }
            do { try await Task.sleep(for: .seconds(60)) } catch {
                stopped.add()
                throw error
            }
            return tests
        })
    let canvas = canvas()
    defer { canvas.present(nil) }
    var files: [Block] = []
    for number in 1...3 {
        canvas.present(try await book([.commit(number)], backend))
        files.append(try #require(canvas.blocks.first { $0.isFile }))
    }
    let last = files.removeLast()
    #expect(last.diff != nil)
    try await reach { last.report == tests && stopped.value == 2 }
    #expect(last.isBare && files.allSatisfy { $0.report == nil && $0.diff != nil && $0.sight == .none })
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
