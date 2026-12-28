import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@Test @MainActor func laterChaptersArriveWhileTheFirstIsRead() async throws {
    let backend = answering { $0 == 1 ? .zero : .milliseconds(60) }
    let stack = try await book([.pull(1), .pull(2), .pull(3)], backend)
    #expect(stack.chapters.map(\.phase) == [.ready, .waiting, .waiting])
    #expect(stack.isStack && stack.page == nil)
    #expect(stack.flow(Sieve()).map(\.isCover) == [true, false, true, true])

    var updates = 0
    stack.resume { _ in updates += 1 }
    defer { stack.suspend() }
    try await reach { stack.chapters.allSatisfy { $0.phase == .ready } }
    #expect(updates >= 2)
    let flow = stack.flow(Sieve())
    #expect(flow.map(\.path) == ["", "example.swift", "", "example.swift", "", "example.swift"])
    #expect(Set(flow.map(\.id)).count == 6)
    #expect(flow.compactMap(stack.index(owning:)) == [0, 0, 1, 1, 2, 2])
    #expect(stack.stats(Sieve()).files == 3)
}

@Test @MainActor func failedChapterLeavesTheOthersReadable() async throws {
    actor Gate {
        var isOpen = false
        func open() { isOpen = true }
    }
    let gate = Gate()
    let backend = Fixture(compare: { comparison in
        if case .pull(let pr, _) = comparison, pr.number == 1, await !gate.isOpen { throw Fixture.Failure() }
        return .fixture([.fixture("example.swift")])
    })
    await #expect(throws: Fixture.Failure.self) { try await book([.pull(1)], backend) }
    let stack = try await book([.pull(1), .pull(2)], backend)
    #expect(stack.chapters[0].phase == .failed("Not available"))
    stack.resume { _ in }
    defer { stack.suspend() }
    try await reach { stack.chapters[1].phase == .ready }
    #expect(stack.chapters[0].phase == .failed("Not available"))
    await gate.open()
    stack.refresh()
    try await reach { stack.chapters[0].phase == .ready }
    #expect(stack.files(Sieve()).count == 2)
}

@Test @MainActor func pagesAreSharedBetweenReadings() async throws {
    let shelf = Shelf()
    let single = try await Book.open(Reading([.pull(1)]), backend: Fixture(), shelf: shelf)
    let stack = try await Book.open(Reading([.pull(2), .pull(1)]), backend: Fixture(), shelf: shelf)
    stack.resume { _ in }
    defer { stack.suspend() }
    #expect(stack.chapters[1] === single.page)
    #expect(stack.chapters[1].phase == .ready)
}

@Test @MainActor func chaptersAreLaidOutBehindTheirCovers() async throws {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(700)
    let stack = try await book([.commit(1), .commit(2)])
    canvas.present(stack)
    try await reach { canvas.blocks.count == 4 && canvas.blocks.allSatisfy { !$0.isPending } }
    #expect(canvas.blocks.map(\.isCover) == [true, false, true, false])
    #expect(zip(canvas.tops, canvas.tops.dropFirst()).allSatisfy { $0 < $1 })
    canvas.arrange()
    #expect(stack.chapter == 0)

    let second = canvas.blocks[2].id
    canvas.show(block: second)
    canvas.arrange()
    #expect(stack.chapter == 1 && stack.current == second)
    #expect(canvas.position().block == second)
    canvas.step(.chapter, -1)
    canvas.arrange()
    #expect(stack.chapter == 0)
    canvas.step(.file, 1)
    #expect(canvas.position().block == canvas.blocks[1].id)

    canvas.find("new")
    try await reach { canvas.search.results.count == 2 }
    #expect(Set(canvas.search.results.map(\.block)) == [canvas.blocks[1].id, canvas.blocks[3].id])
    canvas.present(nil)
    #expect(canvas.blocks.isEmpty)
}

@Test @MainActor func hiddenFoldersLeaveTheCodeAndTheCount() async throws {
    let changes: [Change] = [
        .fixture("app/a.swift", 10, 4), .fixture("app/legacy/b.swift", 100, 50), .fixture("legacy.swift", 1, 1),
    ]
    let backend = Fixture(compare: { _ in .fixture(changes) })
    let stack = try await book([.commit(1)], backend)
    let elsewhere = try await book([.commit(1, in: .fixture("two"))], backend)
    try await withStore { store in
        let preferences = Preferences(store: store)
        let repo = Repository.fixture("one")
        preferences.conceal("app/legacy", in: repo)
        #expect(stack.flow(preferences.sieve).map(\.path) == ["", "app/a.swift", "legacy.swift"])
        #expect(stack.stats(preferences.production).additions == 11)
        #expect(elsewhere.files(preferences.sieve).count == 3)
        #expect(Preferences(store: store).concealed(in: repo) == ["app/legacy"])

        preferences.conceal("app", in: repo)
        #expect(preferences.concealed(in: repo) == ["app"])
        #expect(stack.files(preferences.sieve).map(\.path) == ["legacy.swift"])
        preferences.reveal("app", in: repo)
        #expect(stack.files(preferences.sieve).count == 3)
        #expect(Preferences(store: store).concealed(in: repo).isEmpty)
    }
}
