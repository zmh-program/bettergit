import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let one = Repository.fixture("one")

private func listing(_ count: Int) -> Fixture {
    Fixture(saved: { repo in (1...count).map { .fixture($0, in: repo.slug ?? "") } })
}

@MainActor private func numbers(_ subjects: [Subject]?) -> [Int?] { (subjects ?? []).map { $0.pull?.number } }

@Test @MainActor func chosenPullRequestsAreReadOneAfterAnother() async throws {
    try await withStore { store in
        let browser = browser(listing(5), store)
        browser.go(.project(one))
        try await reach { browser.entries.count == 5 }
        browser.open(browser.entries[3])
        browser.toggle(browser.entries[1])
        #expect(numbers(browser.picks) == [2, 4])
        #expect(browser.selection?.pull?.number == 2)
        #expect(numbers(browser.reading?.subjects) == [2, 4])
        try await reach { browser.book?.chapters.count == 2 }
        #expect(browser.page == nil)
        browser.toggle(browser.entries[3])
        #expect(browser.reading?.single?.pull?.number == 2)
        browser.toggle(browser.entries[1])
        #expect(numbers(browser.picks) == [2])
    }
}

@Test @MainActor func rangeGrowsFromWhereItStarted() async throws {
    try await withStore { store in
        let browser = browser(listing(5), store)
        browser.go(.project(one))
        try await reach { browser.entries.count == 5 }
        browser.open(browser.entries[1])
        browser.extend(to: browser.entries[3])
        #expect(numbers(browser.picks) == [2, 3, 4])
        browser.extend(to: browser.entries[0])
        #expect(numbers(browser.picks) == [1, 2])
        #expect(browser.selection?.pull?.number == 1)
        browser.move(1, extending: true)
        #expect(numbers(browser.picks) == [2])
        browser.move(1)
        #expect(numbers(browser.picks) == [3])
    }
}

@Test(arguments: [0, 10]) @MainActor func quickStackArrivesWithoutAPlaceholder(delay: Int) async throws {
    try await withStore { store in
        let browser = browser(answering { _ in .milliseconds(delay) }, store)
        browser.open(.pull(1))
        try await reach { browser.book != nil }
        browser.jump(to: [.pull(2), .pull(3)])
        var wasEmpty = false
        try await reach {
            wasEmpty = wasEmpty || browser.book == nil
            return browser.book?.chapters.count == 2
        }
        #expect(!wasEmpty)
        #expect(!browser.reader.isLoading)
        #expect(browser.book?.chapters.first?.phase == .ready)
    }
}

@Test @MainActor func slowStackShowsAPlaceholderOnlyAfterAMoment() async throws {
    try await withStore { store in
        let browser = browser(answering { $0 == 2 ? .milliseconds(600) : .zero }, store)
        browser.open(.pull(1))
        try await reach { browser.book != nil }
        let start = ContinuousClock.now
        browser.jump(to: [.pull(2), .pull(3)])
        #expect(browser.book?.reading.pull?.number == 1)
        try await reach { browser.book == nil }
        #expect(start.duration(to: .now) >= .milliseconds(180))
        #expect(browser.reader.result?.key.subjects.count == 2)
        #expect(browser.reader.result?.failure == nil)
        try await reach { browser.book?.chapters.count == 2 }
    }
}

@Test @MainActor func rapidChoicesShowOnlyTheLastStack() async throws {
    try await withStore { store in
        let browser = browser(answering { $0 == 1 ? .zero : .milliseconds(90) }, store)
        browser.open(.pull(1))
        try await reach { browser.book != nil }
        var shown: Set<Int?> = []
        for number in 2...8 {
            browser.jump(to: [.pull(number), .pull(number + 1)])
            try await Task.sleep(for: .milliseconds(12))
            shown.insert(browser.book?.chapters.first?.subject.pull?.number)
        }
        try await reach {
            shown.insert(browser.book?.chapters.first?.subject.pull?.number)
            return browser.book?.chapters.first?.subject.pull?.number == 8
        }
        #expect(shown.isSubset(of: [1, nil, 8]))
        #expect(numbers(browser.book?.reading.subjects) == [8, 9])
    }
}

@Test @MainActor func neighbouringCommitsCombineAndOthersFollowEachOther() async throws {
    try await withStore { store in
        let browser = browser(Fixture(log: { _ in (1...5).reversed().map(Commit.fixture) }), store)
        browser.go(.project(one))
        browser.show(.commits)
        try await reach { browser.entries.count == 5 }
        browser.open(browser.entries[2])
        browser.extend(to: browser.entries[4])
        #expect(browser.picks.map(\.title) == ["Commit 1", "Commit 2", "Commit 3"])
        #expect(browser.canArrange && browser.canCombine)
        let span = try #require(browser.reading?.single)
        #expect(span.comparison == .revisions(base: "c1^", head: "c3", mergeBase: false))
        try await reach { browser.page?.subject == span }

        browser.setCombined(false)
        #expect(browser.reading?.subjects.map(\.title) == ["Commit 1", "Commit 2", "Commit 3"])
        #expect(!Preferences(store: store).combines)
        try await reach { browser.book?.chapters.count == 3 }

        browser.setCombined(true)
        #expect(browser.reading?.single == span)
        browser.open(browser.entries[0])
        browser.toggle(browser.entries[3])
        #expect(browser.canArrange && !browser.canCombine)
        #expect(browser.reading?.subjects.map(\.title) == ["Commit 2", "Commit 5"])
    }
}

@Test @MainActor func searchResultsAreNotNeighboursInTheHistory() async throws {
    try await withStore { store in
        let browser = browser(Fixture(log: { _ in (1...5).reversed().map(Commit.fixture) }), store)
        browser.go(.project(one))
        browser.show(.commits)
        browser.filter = "commit"
        try await reach { browser.commits.result?.key.search == "commit" && browser.entries.count == 5 }
        browser.open(browser.entries[1])
        browser.extend(to: browser.entries[2])
        #expect(browser.canArrange && !browser.canCombine)
        #expect(browser.reading?.subjects.map(\.title) == ["Commit 3", "Commit 4"])
    }
}

@Test @MainActor func returningToAListRestoresWhatWasChosen() async throws {
    try await withStore { store in
        let browser = browser(listing(4), store)
        browser.go(.project(one))
        try await reach { browser.entries.count == 4 }
        browser.open(browser.entries[0])
        browser.extend(to: browser.entries[2])
        try await reach { browser.book?.chapters.count == 3 }
        let stack = browser.book
        browser.go(.inbox)
        #expect(browser.picks.isEmpty && browser.book == nil)
        browser.go(.project(one))
        #expect(numbers(browser.picks) == [1, 2, 3])
        #expect(browser.book === stack)
    }
}

@Test @MainActor func commitsChosenBeforeTheirHistoryCombineOnceItArrives() async throws {
    try await withStore { store in
        let backend = Fixture(log: { _ in
            try await Task.sleep(for: .milliseconds(60))
            return (1...5).reversed().map(Commit.fixture)
        })
        let browser = browser(backend, store)
        browser.jump(to: [.commit(3), .commit(2)])
        #expect(browser.reading?.subjects.map(\.title) == ["Commit 3", "Commit 2"])
        #expect(!browser.isCombined)
        try await reach { browser.reading?.single?.comparison == .revisions(base: "c2^", head: "c3", mergeBase: false) }
        #expect(browser.isCombined && browser.canCombine)

        browser.setRef("other", for: .fixture("one"))
        #expect(browser.isCombined)
        browser.setCombined(false)
        #expect(browser.reading?.subjects.count == 2 && !browser.isCombined)
    }
}
