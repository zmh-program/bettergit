import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let paths = [
    "app/pnpm-lock.yaml", "db/migrations/001_discount.sql", "docs/discounts.md", "package.json", "src/checkout.ts",
    "src/generated/client.ts", "src/rates.spec.ts", "src/rates.ts", "src/tests/checkout.ts",
    "tests/fixtures/sample.generated.ts", "yarn.lock",
]

private let ordered = [
    "src/checkout.ts", "src/rates.ts", "package.json", "src/rates.spec.ts", "src/tests/checkout.ts",
    "db/migrations/001_discount.sql", "docs/discounts.md", "src/generated/client.ts",
    "tests/fixtures/sample.generated.ts", "app/pnpm-lock.yaml", "yarn.lock",
]

private func thread(_ id: String, _ path: String, resolved: Bool = false) -> ReviewThread {
    ReviewThread(
        id: id, path: path, side: .right, line: 2, startLine: nil, originalLine: 2, outdated: false,
        resolved: resolved, hunk: "", comments: [])
}

private func backend(_ threads: [ReviewThread] = []) -> Fixture {
    Fixture(
        compare: { _ in .fixture(paths.map { .fixture($0) }) },
        talk: Discussion(comments: [], threads: threads, lastReviewSHA: nil, head: "head", incomplete: false))
}

// The scroll view goes with the canvas, which does not keep it.
@MainActor private func reading(
    _ backend: Fixture, height: CGFloat = 500
) async throws -> (canvas: Canvas, scroll: NSScrollView) {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: height))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(700)
    canvas.present(try await book([.pull(1)], backend))
    try await reach { canvas.blocks.contains(where: \.isFile) && canvas.blocks.allSatisfy { !$0.isPending } }
    canvas.relayout(keeping: .init())
    return (canvas, scroll)
}

@MainActor private func names(_ blocks: [Block]) -> [String] {
    blocks.map { $0.isCover ? "cover" : $0.band?.title ?? $0.path }
}

// What asks for the most attention is read first: the code, then what goes with it, and last what a tool wrote.
@Test @MainActor func filesAreReadInOrderOfAttention() async throws {
    let page = try await Page.open(.pull(1), backend: backend())
    #expect(page.blocks.map(\.path) == ordered)
    #expect(
        page.blocks.map(\.part) == [.code, .code, .code, .tests, .tests, .migrations, .docs]
            + [.generated, .generated, .lockfiles, .lockfiles])
    // A file of two kinds belongs with the one that asks for less.
    #expect(Part([.tests, .generated]) == .generated && Part([.docs, .lockfiles]) == .lockfiles && Part([]) == .code)
}

@Test @MainActor func everyPartAfterTheCodeOpensWithItsTitle() async throws {
    let book = try await book([.pull(1)], backend())
    #expect(
        names(book.flow(Sieve())) == [
            "cover", "src/checkout.ts", "src/rates.ts", "package.json", "Tests", "src/rates.spec.ts",
            "src/tests/checkout.ts", "Migrations", "db/migrations/001_discount.sql", "Docs", "docs/discounts.md",
            "Generated", "src/generated/client.ts", "tests/fixtures/sample.generated.ts", "Lockfiles",
            "app/pnpm-lock.yaml", "yarn.lock",
        ])
    #expect(names(book.files(Sieve())) == ordered)

    // A part that is left out leaves no title behind, and a title stays the same one however often it is asked for.
    let hidden = book.flow(Sieve(categories: [.tests, .lockfiles]))
    #expect(!names(hidden).contains("Tests") && !names(hidden).contains("Lockfiles"))
    #expect(names(hidden).contains("Generated") && !names(hidden).contains("src/rates.spec.ts"))
    let first = book.flow(Sieve()).filter { $0.band != nil }
    let second = book.flow(Sieve()).filter { $0.band != nil }
    #expect(first.count == 5 && zip(first, second).allSatisfy { $0 === $1 })
    #expect(Set(first.map(\.id)).count == 5 && first.allSatisfy { !$0.isFile && !$0.isCover })
}

@Test @MainActor func changeOfCodeAloneHasNoTitles() async throws {
    let code = Fixture(compare: { _ in .fixture([.fixture("src/a.ts"), .fixture("src/b.ts")]) })
    let plain = try await book([.pull(1)], code)
    #expect(names(plain.flow(Sieve())) == ["cover", "src/a.ts", "src/b.ts"])
    // What a change is made of is said even when it holds no code at all.
    let lock = Fixture(compare: { _ in .fixture([.fixture("yarn.lock")]) })
    let locked = try await book([.pull(1)], lock)
    #expect(names(locked.flow(Sieve())) == ["cover", "Lockfiles", "yarn.lock"])
}

@Test @MainActor func partFoldsAndOpensAsOne() async throws {
    let (canvas, scroll) = try await reading(backend())
    defer { withExtendedLifetime(scroll) {} }
    let index = try #require(canvas.blocks.firstIndex { $0.band == .tests })
    let tests = canvas.blocks.filter { $0.isFile && $0.part == .tests }
    let code = canvas.blocks.filter { $0.isFile && $0.part == .code }
    #expect(tests.count == 2 && tests.allSatisfy { $0.isCollapsed })
    let point = NSPoint(x: 120, y: canvas.tops[index] + 20)
    guard case .band(let band) = canvas.hit(point) else {
        Issue.record("The title of a part takes the press")
        return
    }
    #expect(band === canvas.blocks[index])
    let press = try #require(
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))

    canvas.mouseDown(with: press)
    #expect(tests.allSatisfy { !$0.isCollapsed } && code.allSatisfy { !$0.isCollapsed })
    canvas.mouseDown(with: press)
    #expect(tests.allSatisfy { $0.isCollapsed })

    // With some of its files open, a press folds them all.
    tests[0].isCollapsed = false
    canvas.toggle(part: band)
    #expect(tests.allSatisfy { $0.isCollapsed })
    canvas.present(nil)
}

// What goes with the code is told apart where it is read, not only in the list beside it: the tests wait folded
// behind the code, and every file that is not code says what it is.
@Test @MainActor func testsWaitFoldedBehindTheCodeAndSayWhatTheyAre() async throws {
    let (canvas, scroll) = try await reading(backend())
    defer { withExtendedLifetime(scroll) {} }
    let files = canvas.blocks.filter(\.isFile)
    #expect(
        files.filter(\.isCollapsed).map(\.part) == [.tests, .tests, .generated, .generated, .lockfiles, .lockfiles])
    #expect(
        files.map(\.part.tag) == [nil, nil, nil, "Test", "Test", "Migration", "Docs"]
            + ["Generated", "Generated", "Lockfile", "Lockfile"])

    let test = try #require(files.first { $0.path == "src/rates.spec.ts" })
    canvas.show(block: test.id)
    canvas.arrange()
    let headers = canvas.subviews.compactMap { $0 as? FileHeader }.filter { !$0.isHidden }
    let labels = headers.compactMap { $0.accessibilityLabel() }
    #expect(labels.contains { $0.hasPrefix("src/rates.spec.ts, Test, ") })
    #expect(test.isCollapsed)

    // Picked by its name, a file that waits folded opens.
    canvas.open(block: test.id)
    let index = try #require(canvas.blocks.firstIndex { $0 === test })
    #expect(!test.isCollapsed && canvas.visible.minY == canvas.tops[index])
    canvas.present(nil)

    // With no code before them, the tests are what is read.
    let alone = Fixture(compare: { _ in .fixture([.fixture("src/a.spec.ts"), .fixture("yarn.lock")]) })
    let page = try await Page.open(.pull(1), backend: alone)
    #expect(page.blocks.map(\.isCollapsed) == [false, true])
}

@Test @MainActor func titleOfAPartIsNotAFile() async throws {
    let (canvas, scroll) = try await reading(backend())
    defer { withExtendedLifetime(scroll) {} }
    let index = try #require(canvas.blocks.firstIndex { $0.band == .tests })
    let first = canvas.blocks[index + 1]
    #expect(first.path == "src/rates.spec.ts")

    // Under the title, the file that is being read is the first one of the part.
    canvas.scroll(toY: canvas.tops[index])
    canvas.arrange()
    #expect(canvas.book?.current == first.id)
    let headers = canvas.subviews.compactMap { $0 as? FileHeader }.filter { !$0.isHidden }
    #expect(headers.allSatisfy { $0.frame.minY != canvas.tops[index] })

    // Going on to the next file from the last one of the code brings up the part with its title, and from there
    // the file after its first one.
    canvas.scroll(toY: canvas.tops[index - 1])
    canvas.step(.file, 1)
    #expect(canvas.visible.minY == canvas.tops[index])
    canvas.step(.file, 1)
    #expect(canvas.visible.minY == canvas.tops[index + 2])
    canvas.step(.file, -1)
    #expect(canvas.visible.minY == canvas.tops[index])
    canvas.present(nil)
}

@Test @MainActor func foldedFileStillSaysThatItHasAnOpenThread() async throws {
    let threads = [
        thread("open", "app/pnpm-lock.yaml"), thread("done", "yarn.lock", resolved: true),
        thread("test", "src/rates.spec.ts"),
    ]
    let (canvas, scroll) = try await reading(backend(threads))
    defer { withExtendedLifetime(scroll) {} }
    let lock = try #require(canvas.blocks.first { $0.path == "app/pnpm-lock.yaml" })
    let other = try #require(canvas.blocks.first { $0.path == "yarn.lock" })
    #expect(lock.isCollapsed && lock.openThreads == 1 && other.openThreads == 0)

    canvas.show(block: lock.id)
    canvas.arrange()
    let headers = canvas.subviews.compactMap { $0 as? FileHeader }.filter { !$0.isHidden }
    let label = try #require(headers.compactMap { $0.accessibilityLabel() }.first { $0.hasPrefix(lock.path) })
    #expect(label.hasSuffix("1 open thread"))
    let settled = try #require(headers.compactMap { $0.accessibilityLabel() }.first { $0.hasPrefix(other.path) })
    #expect(!settled.contains("open thread"))
    canvas.present(nil)
}

@Test @MainActor func nextCommentOpensAFoldedFileThatHasOne() async throws {
    let threads = [thread("test", "src/rates.spec.ts"), thread("open", "app/pnpm-lock.yaml")]
    let (canvas, scroll) = try await reading(backend(threads), height: 300)
    defer { withExtendedLifetime(scroll) {} }
    let test = try #require(canvas.blocks.first { $0.path == "src/rates.spec.ts" })
    let lock = try #require(canvas.blocks.first { $0.path == "app/pnpm-lock.yaml" })
    #expect(lock.isCollapsed)

    canvas.step(.thread, 1)
    let first = canvas.visible.minY
    #expect(canvas.blocks[canvas.block(at: first + Metrics.header + 90)] === test)

    canvas.step(.thread, 1)
    #expect(!lock.isCollapsed && canvas.visible.minY > first)
    #expect(canvas.blocks[canvas.block(at: canvas.visible.minY + Metrics.header + 90)] === lock)

    // Going back does not stop at files that stay folded because nothing in them is open.
    canvas.step(.thread, -1)
    #expect(canvas.visible.minY == first)
    canvas.present(nil)
}

@Test @MainActor func outlineNamesThePartsAndTheFilesThatAreBeingDiscussed() async throws {
    try await withStore { store in
        let book = try await book([.pull(1)], backend([thread("open", "app/pnpm-lock.yaml")]))
        let rows = Outline.rows(
            of: book, sieve: Sieve(), excluded: Set(BetterGitCore.Category.allCases), filter: "",
            viewed: Viewed(store: store))
        #expect(
            rows.map(\.title.text) == [
                "src", "checkout.ts", "rates.ts", "/", "package.json", "Tests", "src", "rates.spec.ts", "src/tests",
                "checkout.ts", "Migrations", "db/migrations", "001_discount.sql", "Docs", "docs", "discounts.md",
                "Generated", "src/generated", "client.ts", "tests/fixtures", "sample.generated.ts", "Lockfiles", "app",
                "pnpm-lock.yaml", "/", "yarn.lock",
            ])
        let titles = rows.filter { ["Tests", "Migrations", "Docs", "Generated", "Lockfiles"].contains($0.title.text) }
        #expect(titles.count == 5 && titles.allSatisfy { !$0.isSelectable && $0.isCaption })
        #expect(Set(rows.map(\.id)).count == rows.count)

        let lock = try #require(rows.first { $0.title.text == "pnpm-lock.yaml" })
        #expect(lock.trailing.contains { $0.symbol != nil && $0.color == Theme.attention })
        let quiet = try #require(rows.first { $0.title.text == "yarn.lock" })
        #expect(!quiet.trailing.contains { $0.color == Theme.attention })

        // A filter that leaves nothing of a part leaves its title out as well.
        let found = Outline.rows(
            of: book, sieve: Sieve(), excluded: [], filter: "rates.", viewed: Viewed(store: store))
        #expect(found.map(\.title.text) == ["src", "rates.ts", "Tests", "src", "rates.spec.ts"])
    }
}
