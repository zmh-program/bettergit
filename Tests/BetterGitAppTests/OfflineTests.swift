import Foundation
import Synchronization
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let one = Repository.fixture("one")
private let denial = "Check your access to this repository."
private let talk = Discussion(comments: [], threads: [], lastReviewSHA: nil, head: "head-1", incomplete: false)

private struct Refusal: LocalizedError {
    let errorDescription: String?
}

private final class Line: Sendable {
    enum State { case down, denied, up }

    private let state = Mutex((now: State.down, asked: 0))
    var asked: Int { state.withLock { $0.asked } }
    // What was saved on this Mac: one pull request before there was a connection, two once GitHub answered.
    var saved: [PullRequest] { state.withLock { $0.now } == .up ? [.fixture(1), .fixture(2)] : [.fixture(1)] }
    func turn(_ now: State) { state.withLock { $0.now = now } }
    func ask() throws {
        let now = state.withLock {
            $0.asked += 1
            return $0.now
        }
        switch now {
        case .down: throw Refusal(errorDescription: "Offline")
        case .denied: throw Refusal(errorDescription: denial)
        case .up: return
        }
    }
}

private func backend(_ line: Line, comments: Discussion? = talk) -> Fixture {
    var backend = Fixture(
        repositories: [one],
        saved: { _ in line.saved },
        fetch: { _ in
            try line.ask()
            return [.fixture(1), .fixture(2)]
        })
    backend.talk = comments
    backend.converse = { _ in
        try line.ask()
        return talk
    }
    return backend
}

// A pull request that was read before is open in a project of the sidebar while nothing gets through to GitHub.
@MainActor private func reading(_ backend: Fixture, _ store: UserDefaults, pause: Duration = .seconds(30)) async throws
    -> (Browser, Page)
{
    let browser = browser(backend, store)
    browser.library.reach.pause = pause
    browser.library.choose([one])
    await browser.library.start()
    browser.jump(to: .pull(1))
    try await reach { browser.book != nil }
    browser.book?.resume { _ in }
    let page = try #require(browser.page)
    try await reach {
        browser.library.failure == "Offline" && browser.status == .stale("Offline")
            && page.discussionFailure == "Offline"
    }
    return (browser, page)
}

@Test func offlineReadsAsAStateAndOtherTroubleSaysWhatItIs() {
    let offline = Trouble("Offline")
    #expect(offline.isOffline && offline.symbol == "wifi.slash")
    #expect(offline.title(or: "Could not load pull requests") == "Not loaded yet")
    #expect(offline.detail == "Connect to the internet to load this.")

    let other = Trouble("GitHub rate limit reached. Try again later.")
    #expect(!other.isOffline && other.symbol == "exclamationmark.triangle")
    #expect(other.title(or: "Could not load pull requests") == "Could not load pull requests")
    #expect(other.detail == other.failure)
}

@Test @MainActor func offlineListKeepsItsRowsAndFillsInOnceThereIsAConnection() async throws {
    try await withStore { store in
        let line = Line()
        let backend = Fixture(
            saved: { _ in line.saved },
            fetch: { _ in
                try line.ask()
                return [.fixture(1), .fixture(2)]
            })
        let browser = browser(backend, store)
        browser.library.reach.pause = .seconds(30)
        browser.go(.project(one))
        try await reach { browser.status == .stale("Offline") }
        #expect(browser.entries.count == 1 && browser.trouble == Trouble("Offline"))

        browser.recover()
        try await reach { line.asked == 2 && !browser.pulls.isLoading }
        #expect(browser.entries.count == 1 && browser.status == .stale("Offline"))

        line.turn(.up)
        browser.recover()
        try await reach { browser.status == .ready && browser.entries.count == 2 }
        #expect(browser.trouble == nil)

        let asked = line.asked
        browser.recover()
        try await Task.sleep(for: .milliseconds(40))
        #expect(line.asked == asked)
    }
}

@Test @MainActor func offlineInboxAsksAgainOnceThereIsAConnection() async throws {
    try await withStore { store in
        let line = Line()
        let browser = browser(backend(line), store)
        browser.library.reach.pause = .seconds(30)
        browser.library.choose([one])
        await browser.library.start()
        try await reach { browser.library.failure == "Offline" }
        #expect(browser.status == .stale("Offline") && browser.library.inbox.count == 1)

        line.turn(.up)
        browser.recover()
        try await reach { browser.library.failure == nil && browser.library.inbox.count == 2 }
        #expect(browser.status == .ready)
    }
}

@Test @MainActor func offlineIsSaidOnceInTheFirstPaneInView() async throws {
    try await withStore { store in
        let (browser, page) = try await reading(backend(Line()), store)
        #expect(browser.library.reach.isOffline)

        // What was saved is all there, and nothing beside the one word says that it could not be brought up to date.
        #expect(browser.entries.count == 1 && page.phase == .ready && page.discussion != nil)
        #expect(browser.seat == .sidebar && browser.footnote == nil && browser.remark(on: page) == nil)

        browser.panes.sidebar = false
        #expect(browser.seat == .list)
        browser.panes.list = false
        #expect(browser.seat == .reader)
    }
}

@Test @MainActor func commentsThatWereNeverLoadedSayWhenTheyWillShow() async throws {
    try await withStore { store in
        let (browser, page) = try await reading(backend(Line(), comments: nil), store)
        #expect(page.discussion == nil && browser.seat == .sidebar)
        #expect(browser.remark(on: page) == "Comments show once there is a connection.")
    }
}

@Test @MainActor func oneAnswerFromGitHubEndsOfflineForTheWholeWindow() async throws {
    try await withStore { store in
        let line = Line()
        let (browser, page) = try await reading(backend(line), store)

        // Refreshing a project asks for its list and for what is read. The inbox is not asked, and follows anyway.
        line.turn(.up)
        browser.refresh()
        try await reach { !browser.library.reach.isOffline }
        #expect(browser.seat == nil)
        try await reach {
            browser.library.failure == nil && browser.status == .ready && page.discussionFailure == nil
        }
        #expect(browser.library.inbox.count == 2 && browser.entries.count == 2)

        let asked = line.asked
        try await Task.sleep(for: .milliseconds(40))
        #expect(line.asked == asked)
    }
}

@Test @MainActor func offlineAsksAgainByItselfUntilGitHubAnswers() async throws {
    try await withStore { store in
        let line = Line()
        let (browser, page) = try await reading(backend(line), store, pause: .milliseconds(5))
        let asked = line.asked
        try await reach { line.asked > asked + 2 }
        #expect(browser.library.reach.isOffline && browser.entries.count == 1)

        line.turn(.up)
        try await reach {
            !browser.library.reach.isOffline && browser.library.failure == nil && browser.status == .ready
                && page.discussionFailure == nil
        }
        #expect(browser.entries.count == 2)

        let settled = line.asked
        try await Task.sleep(for: .milliseconds(60))
        #expect(line.asked == settled)
    }
}

@Test @MainActor func aRefusalIsNotOfflineAndIsToldOnce() async throws {
    try await withStore { store in
        let line = Line()
        let (browser, page) = try await reading(backend(line), store)

        line.turn(.denied)
        browser.refresh()
        try await reach {
            browser.status == .stale(denial) && page.discussionFailure == denial && browser.library.failure == denial
        }
        #expect(!browser.library.reach.isOffline && browser.seat == nil)

        // The list says it with a way to try again, so the pull request beside it does not say it once more.
        #expect(browser.footnote == Trouble(denial) && browser.remark(on: page) == nil)
        browser.panes.list = false
        #expect(browser.remark(on: page) == denial)

        let asked = line.asked
        try await Task.sleep(for: .milliseconds(40))
        #expect(line.asked == asked)

        // Trying again asks for everything that failed, the inbox behind the sidebar included.
        browser.panes.list = true
        line.turn(.up)
        browser.refresh()
        try await reach {
            browser.library.failure == nil && browser.status == .ready && page.discussionFailure == nil
        }
        #expect(browser.footnote == nil && browser.library.inbox.count == 2)
    }
}
