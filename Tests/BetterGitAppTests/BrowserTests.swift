import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let one = Repository.fixture("one")
private let two = Repository.fixture("two")

private func subject(_ pr: PullRequest, in repo: Repository = one) -> Subject {
    Subject(repo: repo, kind: .pull(pr, .all))
}

@MainActor private func pagesShown(in browser: Browser, while isWatching: () -> Bool) async throws -> [Int?] {
    var shown: [Int?] = []
    let deadline = ContinuousClock.now + .seconds(3)
    while isWatching(), ContinuousClock.now < deadline {
        let number = browser.page?.subject.pull?.number
        if shown.isEmpty || shown.last != number { shown.append(number) }
        try await Task.sleep(for: .milliseconds(1))
    }
    return shown
}

@Test(arguments: [0, 10]) @MainActor func quickAnswerReplacesThePageWithoutAPlaceholder(delay: Int) async throws {
    try await withStore { store in
        let browser = browser(answering { _ in .milliseconds(delay) }, store)
        browser.open(subject(.fixture(1)))
        try await reach { browser.page != nil }
        browser.open(subject(.fixture(2)))
        let shown = try await pagesShown(in: browser) { browser.page?.subject.pull?.number != 2 }
        #expect(shown.allSatisfy { $0 == 1 })
        #expect(browser.page?.subject.pull?.number == 2)
        #expect(!browser.reader.isLoading)
    }
}

@Test @MainActor func slowAnswerShowsAPlaceholderOnlyAfterAMoment() async throws {
    try await withStore { store in
        let browser = browser(answering { $0 == 1 ? .zero : .milliseconds(600) }, store)
        browser.open(subject(.fixture(1)))
        try await reach { browser.page != nil }
        let start = ContinuousClock.now
        browser.open(subject(.fixture(2)))
        #expect(browser.selection?.pull?.number == 2)
        #expect(browser.page?.subject.pull?.number == 1)
        try await reach { browser.page == nil }
        #expect(start.duration(to: .now) >= .milliseconds(180))
        #expect(browser.reader.result?.key.pull?.number == 2)
        #expect(browser.reader.result?.failure == nil)
        #expect(browser.reader.isLoading)
        try await reach { browser.page?.subject.pull?.number == 2 }
    }
}

@Test @MainActor func rapidSwitchingShowsOnlyTheLastItem() async throws {
    try await withStore { store in
        let browser = browser(answering { $0 == 1 ? .zero : .milliseconds(90) }, store)
        browser.open(subject(.fixture(1)))
        try await reach { browser.page != nil }
        for number in 2...9 {
            browser.open(subject(.fixture(number)))
            try await Task.sleep(for: .milliseconds(12))
        }
        let shown = try await pagesShown(in: browser) { browser.page?.subject.pull?.number != 9 }
        #expect(shown.allSatisfy { $0 == 1 || $0 == nil })
        try await Task.sleep(for: .milliseconds(260))
        #expect(browser.page?.subject.pull?.number == 9)
    }
}

@Test @MainActor func savedRowsStayWhileFreshOnesLoad() async throws {
    try await withStore { store in
        let backend = Fixture(
            saved: { _ in [.fixture(1)] },
            fetch: { _ in
                try await Task.sleep(for: .milliseconds(900))
                throw Fixture.Failure()
            })
        let browser = browser(backend, store)
        browser.go(.project(one))
        // A busy test run can hold up the first look, so the order of what was shown is checked, not the time it took.
        var shown: [Browser.Status] = []
        try await reach {
            shown.append(browser.status)
            return !browser.entries.isEmpty
        }
        #expect(!shown.contains(.loading))
        #expect(browser.status == .ready)
        #expect(browser.pulls.isLoading)
        try await Task.sleep(for: .milliseconds(250))
        #expect(browser.entries.count == 1)
        try await reach { !browser.pulls.isLoading }
        #expect(browser.entries.count == 1)
        #expect(browser.status == .stale("Not available"))
    }
}

@Test @MainActor func newerRevisionReplacesTheOpenOneWithoutAGap() async throws {
    try await withStore { store in
        let backend = Fixture(compare: { comparison in
            if case .pull(let pr, _) = comparison, pr.head == "newer" { try await Task.sleep(for: .milliseconds(450)) }
            return .fixture([.fixture("example.swift")])
        })
        let browser = browser(backend, store)
        browser.open(subject(.fixture(1)))
        try await reach { browser.page != nil }
        browser.reconcile([subject(.fixture(1, head: "newer"))])
        let shown = try await pagesShown(in: browser) { browser.page?.subject.pull?.head != "newer" }
        #expect(shown == [1])
        #expect(browser.page?.subject.pull?.head == "newer")
    }
}

@Test @MainActor func returningToAProjectShowsItsPageAtOnce() async throws {
    try await withStore { store in
        let browser = browser(Fixture(saved: { [.fixture(1, in: $0.slug!)] }), store)
        browser.go(.project(one))
        browser.open(subject(.fixture(1)))
        try await reach { browser.page != nil }
        let page = browser.page
        browser.go(.project(two))
        #expect(browser.selection == nil)
        #expect(browser.page == nil)
        #expect(browser.entries.allSatisfy { $0.repo == two })
        browser.go(.project(one))
        #expect(browser.page === page)
        #expect(browser.selection?.pull?.number == 1)
    }
}

@Test @MainActor func narrowWindowTurnsPanesIntoDrawers() async throws {
    try await withStore { store in
        let browser = browser(Fixture(), store)
        browser.toggleSidebar()
        #expect(!browser.panes.sidebar)
        browser.toggleSidebar()
        #expect(browser.panes.sidebar && browser.drawer == nil)

        browser.room = Browser.Room(sidebar: false, files: false)
        #expect(!browser.isShowing(.sidebar) && !browser.isShowing(.files))
        browser.toggleSidebar()
        #expect(browser.drawer == .sidebar && browser.panes.sidebar)
        // Nothing is read yet, so there are no files to outline.
        browser.toggleFiles()
        #expect(browser.drawer == .sidebar && !browser.isShowing(.files))
        browser.open(subject(.fixture(1)))
        browser.toggleFiles()
        #expect(browser.drawer == .files && browser.panes.files && browser.isShowing(.files))
        browser.go(.project(one))
        #expect(browser.drawer == nil)

        browser.toggleSidebar()
        browser.room = Browser.Room()
        #expect(browser.drawer == nil && browser.isShowing(.sidebar))
    }
}

@Test @MainActor func mutedProjectsLeaveTheInbox() async throws {
    try await withStore { store in
        let backend = Fixture(repositories: [one, two], fetch: { [.fixture(1, in: $0.slug!)] })
        let library = Library(backend: backend, store: store, folders: [])
        library.choose([one, two])
        await library.start()
        try await reach { !library.isRefreshing }
        #expect(Set(library.inbox.map(\.repo)) == [one, two])
        library.toggleMuted(one)
        #expect(library.inbox.map(\.repo) == [two])
        #expect(Library(backend: backend, store: store, folders: []).isMuted(one))
        library.toggleMuted(one)
        #expect(library.inbox.count == 2)
    }
}

@Test @MainActor func workersStayWithinTheirLimit() async throws {
    var running = 0
    var most = 0
    var done: Set<Int> = []
    await Array(0..<20).forEach(atOnce: 3) { number in
        running += 1
        most = max(most, running)
        try? await Task.sleep(for: .milliseconds(3))
        running -= 1
        done.insert(number)
    }
    #expect(most == 3)
    #expect(done.count == 20)

    var started = 0
    let task = Task {
        await Array(0..<20).forEach(atOnce: 2) { _ in
            started += 1
            try? await Task.sleep(for: .seconds(5))
        }
    }
    try await reach { started == 2 }
    task.cancel()
    await task.value
    #expect(started <= 3)
}

@Test @MainActor func sidebarComesAtOnceFromFocusWhereTheListsLeaveNoRoom() async throws {
    try await withStore { store in
        let browser = browser(Fixture(), store)
        browser.open(subject(.fixture(1)))
        browser.space = Browser.Space(width: 900)
        browser.toggleFocus()
        browser.room = try #require(browser.space?.room(for: browser.panes))
        #expect(browser.room == Browser.Room(sidebar: false, files: true))
        browser.toggleSidebar()
        #expect(browser.panes.list && browser.isShowing(.sidebar))
        // The lists are back, which leaves still less room. The drawer stays.
        browser.room = try #require(browser.space?.room(for: browser.panes))
        #expect(browser.room == Browser.Room(sidebar: false, files: false) && browser.drawer == .sidebar)
        browser.toggleSidebar()
        #expect(!browser.isShowing(.sidebar))

        // Without the outline a sidebar fits beside the code alone, and no longer once the lists are back.
        browser.panes.files = false
        browser.toggleFocus()
        browser.room = try #require(browser.space?.room(for: browser.panes))
        #expect(browser.room.sidebar)
        browser.toggleSidebar()
        browser.room = try #require(browser.space?.room(for: browser.panes))
        #expect(browser.drawer == .sidebar && !browser.room.sidebar)

        // In a window that has grown, the pane takes the place of its drawer.
        browser.panes.sidebar = false
        browser.space = Browser.Space(width: 1400)
        browser.room = try #require(browser.space?.room(for: browser.panes))
        #expect(browser.drawer == nil && browser.panes.sidebar && browser.isShowing(.sidebar))
    }
}

@Test @MainActor func loneFileHasNoOutlineToOpen() async throws {
    try await withStore { store in
        let browser = browser(Fixture(), store)
        browser.room = Browser.Room(sidebar: false, files: false)
        browser.open(subject(.fixture(1)))
        browser.toggleFiles()
        #expect(browser.drawer == .files)
        // The drawer has nothing left to show, and would only take the next click.
        browser.open(Subject(repo: one, kind: .file("readme.swift", ref: "HEAD")))
        #expect(browser.drawer == nil && !browser.hasFiles)
        browser.toggleFiles()
        #expect(browser.drawer == nil && !browser.isShowing(.files))
        browser.room = Browser.Room()
        let panes = browser.panes
        browser.toggleFiles()
        #expect(browser.panes == panes && !browser.isShowing(.files))
    }
}
