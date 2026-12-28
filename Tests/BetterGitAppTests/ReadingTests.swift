import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@MainActor private func page(_ kind: Subject.Kind, _ backend: Fixture) async throws -> Page {
    try await Page.open(Subject(repo: .fixture("one"), kind: kind), backend: backend)
}

@Test @MainActor func filesOfOneFolderStayTogether() async throws {
    let paths = ["app/a.swift", "app/tests/b.swift", "app/z.swift", "readme.md", "app/new.swift"]
    let page = try await page(
        .commit(Commit(sha: "c", subject: "", author: "", body: "", date: .now)),
        Fixture(compare: { _ in .fixture(paths.map { .fixture($0) }) }))
    #expect(
        page.blocks.map(\.path) == ["app/a.swift", "app/new.swift", "app/z.swift", "app/tests/b.swift", "readme.md"])
}

@Test @MainActor func productionLinesLeaveOutTheChosenCategories() async throws {
    let changes: [Change] = [
        .fixture("app/a.swift", 10, 4), .fixture("app/tests/a.swift", 100, 50), .fixture("pnpm-lock.yaml", 900, 800),
        .fixture("docs/guide.md", 7, 0),
    ]
    let page = try await page(
        .commit(Commit(sha: "c", subject: "", author: "", body: "", date: .now)),
        Fixture(compare: { _ in .fixture(changes) }))
    let book = Book(Reading([page.subject]), chapters: [page], shelf: Shelf())
    try await withStore { store in
        let preferences = Preferences(store: store)
        #expect(book.stats(preferences.production).additions == 10)
        #expect(book.stats(preferences.production).net == 6)
        preferences.toggle(.docs)
        #expect(book.stats(preferences.production).additions == 17)
        #expect(book.stats(Sieve()).deletions == 854)
        #expect(preferences.hidden.isEmpty)
        preferences.hidesExcluded = true
        #expect(preferences.hidden == [.tests, .migrations, .generated, .lockfiles])
        #expect(Preferences(store: store).excluded == preferences.excluded)
    }
}

@Test @MainActor func threadsAreAnchoredToTheSideTheyWereWrittenOn() async throws {
    let threads: [ReviewThread] = [
        .fixture("new", "a.swift", .right, line: 2), .fixture("old", "a.swift", .left, line: 2),
        .fixture("file", "a.swift"),
        .fixture("outdated", "a.swift", line: 2, outdated: true), .fixture("lost", "a.swift", originalLine: 9),
    ]
    let talk = Discussion(comments: [], threads: threads, lastReviewSHA: nil, head: "head-1", incomplete: false)
    let backend = Fixture(compare: { _ in .fixture([.fixture("a.swift")]) }, talk: talk)
    let whole = try #require(try await page(.pull(.fixture(1), .all), backend).blocks.first)
    let removed = try #require(whole.diff?.lines.firstIndex { $0.kind == .removed })
    let added = try #require(whole.diff?.lines.firstIndex { $0.kind == .added })
    #expect(whole.anchors == [added: [0], removed: [1], -1: [2]])
    let partial = try #require(try await page(.pull(.fixture(1), .since("earlier")), backend).blocks.first)
    #expect(partial.threads.map(\.id) == ["new", "file", "outdated", "lost"])
}

@Test @MainActor func refreshUpdatesFilesInPlace() async throws {
    actor Disk {
        var changes: [Change] = [.fixture("a.swift"), .fixture("b.swift")]
        func write(_ changes: [Change]) { self.changes = changes }
    }
    let disk = Disk()
    let page = try await page(.branch("topic", base: "main"), Fixture(compare: { _ in .fixture(await disk.changes) }))
    let first = page.blocks[0]
    page.resume()
    defer { page.suspend() }
    await disk.write([.fixture("a.swift", 5, 1), .fixture("c.swift")])
    page.invalidate()
    try await reach { page.blocks.map(\.path) == ["a.swift", "c.swift"] }
    #expect(page.blocks[0] === first)
    #expect(first.change?.additions == 5)
    try await reach { page.blocks.allSatisfy { !$0.isPending } }
}

@Test func foldersWithASingleChildShareARow() {
    let tree = Tree(["app/src/a.swift", "app/src/b.swift", "lib/c.swift", "lib/deep/d.swift", "readme.md"])
    #expect(tree.rows(expanded: []).map(\.node.name) == ["app/src", "lib", "readme.md"])
    #expect(
        tree.rows(expanded: ["app/src", "lib"]).map { "\($0.depth) \($0.node.name)" } == [
            "0 app/src", "1 a.swift", "1 b.swift", "0 lib", "1 deep", "1 c.swift", "0 readme.md",
        ])
}

@Test func fileNamesRankAboveFoldersAndScatteredLetters() {
    let paths = ["r/u/n/t.swift", "runtime/config.swift", "app/my-runtime.swift", "app/runtime.swift", "other.swift"]
    #expect(
        Matcher("runt").rank(paths, limit: 9) { Matcher("runt").score($0) } == [
            "app/runtime.swift", "app/my-runtime.swift", "runtime/config.swift", "r/u/n/t.swift",
        ])
    #expect(Matcher("app runtime").score("app/runtime.swift") != nil)
    #expect(Matcher("app missing").score("app/runtime.swift") == nil)
}

@Test @MainActor func commentOpensWithItsFirstProse() {
    let finding = """
        **<sub><sub>![P2 Badge](https://img.shields.io/badge/P2-yellow?style=flat)</sub></sub>  Keep the separators**

        When a selection includes a table, the cells run together.
        """
    #expect(Markdown(finding).opening == "P2 Badge Keep the separators")
    let notice = """
        <!-- generated -->

        > [!WARNING]
        > ## Review limit reached
        >
        > Resubscribe to continue.
        """
    #expect(Markdown(notice).opening == "Review limit reached")
    let deployment = """
        ## Deploying with &nbsp;<a href="https://pages.dev"><img alt="Pages" src="https://example.com/a.png"></a> &nbsp;Pages

        <table><tr><td>Latest commit</td></tr></table>
        """
    #expect(Markdown(deployment).opening == "Deploying with Pages")
    #expect(Markdown("Looks good to me.\nOne `nit` below.").opening == "Looks good to me.")
    #expect(Markdown("- First point\n- Second point").opening == "First point")
    #expect(Markdown("---\n\n```swift\nlet value = 1\nlet other = 2\n```").opening == "let value = 1")
    #expect(Markdown("<!-- only a marker -->").opening.isEmpty)
}

@Test @MainActor func reviewBotMarkupBecomesReadable() throws {
    let source = """
        <!-- hidden -->
        > [!WARNING]
        > Mind the gap

        <details>
        <summary>More</summary>

        - [x] Done
        - [ ] Open

        </details>
        """
    let nodes = Markdown(source).nodes
    #expect(nodes.count == 2)
    guard case .quote(let quoted, let title)? = nodes.first, case .text(let text)? = quoted.first else {
        throw Fixture.Failure()
    }
    #expect(title == "Warning")
    #expect(String(text.characters) == "Mind the gap")
    guard case .details(let summary, let content)? = nodes.last, case .list(let items)? = content.first else {
        throw Fixture.Failure()
    }
    #expect(summary == "More")
    #expect(items.map(\.marker) == ["☑", "☐"])
}
