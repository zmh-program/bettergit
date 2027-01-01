import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let pull = Subject.pull(1)
private let request = PullRequest.fixture(1)
private let history = (1...3).map(Commit.fixture)

private func tracing(commit delay: Duration = .zero) -> Fixture {
    Fixture(
        compare: { comparison in
            if case .commit = comparison { try await Task.sleep(for: delay) }
            return .fixture([.fixture("example.swift")])
        }, log: { ref in ref == "base..head-1" ? history.reversed() : [] })
}

@MainActor private func reading(_ backend: Fixture, _ store: UserDefaults) async throws -> Browser {
    let browser = browser(backend, store)
    browser.open(pull)
    try await reach { browser.book != nil && browser.history(of: pull) == history }
    return browser
}

@Test @MainActor func exactCommitIsReadInsideItsPullRequest() async throws {
    try await withStore { store in
        let browser = try await reading(tracing(), store)
        browser.pick(history[1], .one)
        #expect(browser.picks == [pull] && browser.selection == pull)
        #expect(browser.reading?.single?.kind == .pull(request, .commit(history[1])))
        #expect(browser.reading?.single?.comparison == .commit("c2"))
        #expect(browser.reading?.pull == request)
        try await reach { browser.page?.subject.commits == [history[1]] }
        #expect(browser.book?.speaker === browser.page)

        browser.stepCommit(1)
        browser.stepCommit(1)
        #expect(browser.lens == .commits([history[2]]))
        browser.stepCommit(-1)
        browser.stepCommit(-1)
        #expect(browser.lens == .commits([history[0]]))
        browser.stepCommit(-1)
        #expect(browser.lens == .all && browser.reading?.single == pull)
        browser.stepCommit(1)
        #expect(browser.lens == .commits([history[0]]))
    }
}

@Test @MainActor func chosenCommitsOfAPullRequestCombineOrFollowEachOther() async throws {
    try await withStore { store in
        let browser = try await reading(tracing(), store)
        browser.pick(history[0], .one)
        browser.pick(history[2], .extend)
        #expect(browser.lens == .commits(history))
        #expect(browser.reading?.single?.kind == .pull(request, .span(history)))
        #expect(browser.reading?.single?.comparison == .revisions(base: "c1^", head: "c3", mergeBase: false))

        browser.setCombined(false)
        #expect(browser.reading?.subjects.map(\.kind) == history.map { .pull(request, .commit($0)) })
        #expect(browser.reading?.pull == request)
        try await reach { browser.book?.chapters.count == 3 }
        #expect(browser.book?.speaker === browser.book?.chapters.first)

        browser.setCombined(true)
        browser.pick(history[1], .toggle)
        #expect(browser.lens == .commits([history[0], history[2]]))
        #expect(browser.canArrange && !browser.canCombine)
        #expect(browser.reading?.subjects.count == 2)

        browser.walk()
        #expect(browser.lens == .commits(history) && !browser.preferences.combines)
        #expect(browser.reading?.subjects.count == 3)
        browser.pick(history[1], .toggle)
        browser.pick(history[0], .toggle)
        browser.pick(history[2], .toggle)
        #expect(browser.lens == .all)
    }
}

@Test @MainActor func changingTheScopeKeepsThePageUntilTheNewOneArrives() async throws {
    try await withStore { store in
        let browser = try await reading(tracing(commit: .milliseconds(450)), store)
        let whole = browser.page
        browser.pick(history[1], .one)
        #expect(browser.reader.isLoading && browser.page === whole)
        var wasEmpty = false
        try await reach {
            wasEmpty = wasEmpty || browser.book == nil
            return browser.page?.subject.commits == [history[1]]
        }
        #expect(!wasEmpty)
        browser.setLens(.all)
        #expect(browser.page === whole && !browser.reader.isLoading)
    }
}

@Test @MainActor func newHeadKeepsTheReviewAndForgetsChosenCommits() async throws {
    try await withStore { store in
        let browser = try await reading(tracing(), store)
        #expect(browser.reviewBase == nil)
        browser.markReviewed()
        #expect(browser.library.isReviewed(request) && browser.reviewBase == nil)
        #expect(browser.library.remarks[request] == .reviewed)
        browser.pick(history[1], .one)
        let newer = Subject(repo: pull.repo, kind: .pull(.fixture(1, head: "newer"), .all))
        browser.reconcile([newer])
        #expect(browser.lens == .all && browser.reading?.single == newer)
        #expect(browser.reviewBase == "head-1")
        #expect(browser.library.isReviewed(.fixture(1, head: "newer")))
        browser.library.mark(request, as: .later)
        #expect(!browser.library.isReviewed(request) && browser.reviewBase == "head-1")
        browser.setLens(.since("head-1"))
        browser.reconcile([Subject(repo: pull.repo, kind: .pull(.fixture(1, head: "newest"), .all))])
        #expect(browser.lens == .since("head-1"))
        #expect(browser.reading?.single?.comparison == .pull(.fixture(1, head: "newest"), since: "head-1"))
    }
}

@Test @MainActor func aReviewKeepsItsOpenComparisonAndAdvancesOnTheNextPush() async throws {
    try await withStore { store in
        let browser = try await reading(tracing(), store)
        browser.markReviewed()
        let second = PullRequest.fixture(1, head: "second")
        browser.reconcile([Subject(repo: pull.repo, kind: .pull(second, .all))])
        browser.setLens(.since(request.head))
        try await reach { browser.book?.reading == browser.reading }
        let page = browser.page
        browser.library.mark(second, as: .reviewed)
        #expect(browser.page === page)
        #expect(browser.reviewBase == request.head)
        let third = PullRequest.fixture(1, head: "third")
        browser.reconcile([Subject(repo: pull.repo, kind: .pull(third, .all))])
        #expect(browser.lens == .since(second.head))
        #expect(browser.reading?.single?.comparison == .pull(third, since: second.head))
        browser.reconcile([Subject(repo: pull.repo, kind: .pull(second, .all))])
        #expect(browser.lens == .all && browser.reviewBase == nil)
    }
}

@Test @MainActor func theReaderCannotMarkARevisionHiddenBehindThePreviousPage() async throws {
    try await withStore { store in
        let browser = try await reading(tracing(), store)
        browser.markReviewed()
        let next = PullRequest.fixture(1, head: "second")
        browser.reconcile([Subject(repo: pull.repo, kind: .pull(next, .all))])
        #expect(browser.book?.reading.pull == request)
        browser.markReviewed()
        #expect(browser.reviewBase == request.head)
        try await reach { browser.book?.reading.pull == next }
        browser.markReviewed()
        #expect(browser.reviewBase == nil)
        browser.open(.pull(2))
        browser.markReviewed()
        #expect(!browser.library.isReviewed(.fixture(2)))
    }
}

@Test @MainActor func theListRestoresOldReviewMarksWithoutOpeningEachPull() async throws {
    try await withStore { store in
        let browser = browser(Fixture(reviewCheckpoint: "head-7"), store)
        browser.reconcile([.pull(7), .pull(8)])
        try await reach { browser.library.isReviewed(.fixture(7)) }
        #expect(!browser.library.isReviewed(.fixture(8)))
        #expect(browser.reading == nil)
    }
}

@Test @MainActor func commentsStayWithTheWholePullRequest() async throws {
    let talk = Discussion(
        comments: [], threads: [.fixture("new", "a.swift", .right, line: 2)], lastReviewSHA: nil, head: "head-1",
        incomplete: false)
    let backend = Fixture(compare: { _ in .fixture([.fixture("a.swift")]) }, talk: talk)
    let whole = try await Page.open(pull, backend: backend)
    let part = try await Page.open(.pull(1, .commit(history[1])), backend: backend)
    #expect(whole.blocks[0].threads.count == 1)
    #expect(part.blocks[0].threads.isEmpty && part.discussion != nil)
    #expect(try await book([.pull(1), .pull(2)], backend).speaker == nil)
}

@Test func commitsSayWhereTheyStand() {
    #expect([history[1]].place(in: history) == "Commit 2 of 3")
    #expect(Array(history[1...]).place(in: history) == "Commits 2–3 of 3")
    #expect([history[0], history[2]].place(in: history) == "2 of 3 commits")
    #expect([history[0]].place(in: []) == "Commit c1")
    #expect(Lens.all.title(in: history) == "All changes")
}

@Test @MainActor func chosenCommitsStayCombinedAfterReadingSomethingElse() async throws {
    try await withStore { store in
        let backend = Fixture(
            saved: { repo in [1, 2].map { .fixture($0, in: repo.slug ?? "") } },
            log: { ref in ref == "base..head-1" ? history.reversed() : [.fixture(9)] })
        let browser = browser(backend, store)
        browser.library.choose([pull.repo])
        browser.go(.project(pull.repo))
        browser.open(pull)
        try await reach { browser.history(of: pull) == history }
        browser.pick(history[0], .one)
        browser.pick(history[2], .extend)
        let span = try #require(browser.reading?.single)
        #expect(span.kind == .pull(request, .span(history)))

        browser.go(.inbox)
        browser.open(.pull(2))
        try await reach { browser.history(of: .pull(2)) == [.fixture(9)] }
        browser.go(.project(pull.repo))
        #expect(browser.reading?.single == span && browser.isCombined)
    }
}
