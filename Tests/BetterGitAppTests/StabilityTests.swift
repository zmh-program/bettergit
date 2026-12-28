import AppKit
import SwiftUI
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let one = Repository.fixture("one")

private struct Slow: Error {}

@Test @MainActor func listKeepsItsHeightBeforeTheRowsArrive() async throws {
    try await withStore { store in
        let backend = Fixture(fetch: { _ in
            try await Task.sleep(for: .seconds(5))
            return []
        })
        let browser = browser(backend, store)
        browser.library.choose([one])
        browser.go(.project(one))
        #expect(browser.status == .waiting)
        let pane = NSHostingController(
            rootView: ListPane(showsControls: false).environment(browser).environment(browser.library))
        #expect(pane.sizeThatFits(in: NSSize(width: 320, height: 600)).height == 600)
    }
}

@Test @MainActor func longDescriptionIsMeasuredOnce() async throws {
    try await withStore { store in
        let browser = browser(Fixture(), store)
        let text = (1...40).map { "Paragraph \($0) of a long description." }.joined(separator: "\n\n")
        let pull = PullRequest(
            slug: "test/one", number: 1, title: "Pull 1", author: "reader", state: "OPEN", body: text, draft: false,
            updated: .now, base: "base", head: "head", baseBranch: "main", headBranch: "topic", additions: 1,
            deletions: 1, changedFiles: 1, commentCount: 0)
        let cover = Preface(subject: Subject(repo: one, kind: .pull(pull, .all)))
            .environment(browser).environment(browser.preferences)
        var reported: [CGFloat] = []
        let host = Host(AnyView(cover)) { reported.append($0) }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered,
            defer: true)
        window.contentView?.addSubview(host.view)
        host.measure(700)
        let first = host.height
        host.view.frame = NSRect(x: 0, y: 0, width: 700, height: first)
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        host.view.layoutSubtreeIfNeeded()
        host.measure(700)
        #expect(first > 200 && first < 420)
        #expect(host.height == first)
        #expect(reported.allSatisfy { $0 == first })
    }
}

@Test @MainActor func otherListsOfTheProjectAreReadyBeforeTheirTabOpens() async throws {
    try await withStore { store in
        let backend = Fixture(log: { _ in [.fixture(2), .fixture(1)] })
        let browser = browser(backend, store)
        browser.library.choose([one])
        browser.go(.project(one))
        try await reach { browser.commits.cached(.init(repo: one, ref: "HEAD", search: "")) != nil }
        try await reach { browser.branches.cached(one) != nil && browser.worktrees.cached(one) != nil }
        browser.show(.commits)
        #expect(browser.status == .ready)
        #expect(browser.entries.map(\.title) == ["Commit 2", "Commit 1"])
    }
}

@Test @MainActor func worktreeStatisticsArriveTogether() async throws {
    try await withStore { store in
        let backend = Fixture(compare: { comparison in
            guard case .workingTree(let path) = comparison else { throw Slow() }
            try await Task.sleep(for: .milliseconds(path.hasSuffix("1") ? 5 : 40))
            return .fixture([.fixture("example.swift", 3, 1)])
        })
        let browser = browser(backend, store)
        browser.library.choose([one])
        browser.go(.project(one))
        let trees = (1...6).map { Worktree(path: "/fixture/one/tree\($0)", branch: "topic-\($0)", sha: "c\($0)") }
        var sizes = [0]
        browser.loadStats(for: trees)
        while browser.worktreeStats.count < 6 {
            try await Task.sleep(for: .milliseconds(1))
            if sizes.last != browser.worktreeStats.count { sizes.append(browser.worktreeStats.count) }
        }
        #expect(sizes == [0, 6])
        #expect(browser.worktreeStats["/fixture/one/tree3"] == Stats([.fixture("example.swift", 3, 1)]))
    }
}

@Test @MainActor func firstVisitToAProjectShowsItsRowsAtOnce() async throws {
    try await withStore { store in
        let other = Repository.fixture("two")
        let backend = Fixture(
            saved: { repo in [.fixture(repo == one ? 1 : 2, in: repo.slug ?? "")] },
            fetch: { _ in
                try await Task.sleep(for: .seconds(2))
                return []
            })
        let browser = browser(backend, store)
        browser.library.choose([one, other])
        browser.warm()
        try await reach { browser.pulls.cached(.init(repo: other, openOnly: true)) != nil }
        #expect(browser.place == .inbox && browser.pulls.result == nil)

        browser.go(.project(other))
        #expect(browser.status == .ready)
        #expect(browser.entries.map(\.title) == ["Pull 2"])
        browser.go(.project(one))
        browser.go(.project(other))
        browser.go(.project(one))
        #expect(browser.status == .ready)
        #expect(browser.entries.map(\.title) == ["Pull 1"])
    }
}

@Test @MainActor func listInViewIsReadAheadForTheOtherProjects() async throws {
    try await withStore { store in
        let other = Repository.fixture("two")
        let head = Branch(name: "main", sha: "c2", current: true, remote: false)
        let topic = Branch(name: "topic", sha: "c1", current: false, remote: false)
        let tree = Worktree(path: "/fixture/tree", branch: "topic", sha: "c1")
        let backend = Fixture(log: { _ in [.fixture(2), .fixture(1)] }, heads: [head, topic], trees: [tree])
        let browser = browser(backend, store)
        browser.library.choose([one, other])
        browser.go(.project(one))
        #expect(browser.commits.cached(.init(repo: other, ref: "HEAD", search: "")) == nil)

        browser.show(.commits)
        try await reach { browser.commits.cached(.init(repo: other, ref: "HEAD", search: "")) != nil }
        try await reach { browser.branches.cached(other) != nil }
        browser.go(.project(other))
        #expect(browser.status == .ready)
        #expect(browser.entries.map(\.title) == ["Commit 2", "Commit 1"])

        browser.show(.worktrees)
        try await reach { browser.worktrees.cached(one) != nil }
        browser.go(.project(one))
        #expect(browser.status == .ready && browser.entries.count == 1)

        browser.show(.branches)
        browser.go(.project(other))
        #expect(browser.status == .ready)
        #expect(browser.entries.map(\.title) == ["topic"])

        browser.show(.files)
        try await reach { browser.trees.cached(.init(repo: one, ref: "HEAD")) != nil }
        browser.go(.project(one))
        #expect(browser.status == .ready && browser.trees.value?.paths == ["example.swift"])
    }
}

@Test @MainActor func projectWithoutPullRequestsSaysSoAtOnce() async throws {
    try await withStore { store in
        let quiet = Repository.fixture("two")
        let local = Repository(path: "/fixture/local", slug: nil)
        let backend = Fixture(
            saved: { repo in repo == one ? [.fixture(1)] : [] },
            fetch: { repo in
                try await Task.sleep(for: .milliseconds(40))
                return repo == one ? [.fixture(1)] : []
            })
        let browser = browser(backend, store)
        browser.library.choose([one, quiet, local])
        browser.warm()
        try await reach { browser.pulls.cached(.init(repo: local, openOnly: true)) != nil }
        try await reach { browser.pulls.cached(.init(repo: one, openOnly: true)) != nil }
        #expect(browser.pulls.cached(.init(repo: quiet, openOnly: true)) == nil)

        await browser.library.start()
        try await reach { !browser.library.isRefreshing }
        browser.warm()
        try await reach { browser.pulls.cached(.init(repo: quiet, openOnly: true)) != nil }
        browser.go(.project(quiet))
        #expect(browser.status == .ready && browser.entries.isEmpty)
        browser.go(.project(local))
        #expect(browser.status == .ready && browser.entries.isEmpty)
    }
}

@Test @MainActor func unknownProjectStillWaitsForItsAnswer() async throws {
    try await withStore { store in
        let quiet = Repository.fixture("two")
        let backend = Fixture(fetch: { _ in
            try await Task.sleep(for: .milliseconds(700))
            return []
        })
        let browser = browser(backend, store)
        browser.library.choose([quiet])
        browser.warm()
        try await Task.sleep(for: .milliseconds(30))
        browser.go(.project(quiet))
        // A busy test run can hold up a look, so what was shown is checked, not when.
        var shown = [browser.status]
        try await reach {
            if shown.last != browser.status { shown.append(browser.status) }
            return browser.status == .ready
        }
        #expect(shown == [.waiting, .loading, .ready])
        #expect(browser.entries.isEmpty)
    }
}

@Test @MainActor func whatAListOpensWithIsReadAhead() async throws {
    try await withStore { store in
        let other = Repository.fixture("two")
        let head = Branch(name: "main", sha: "c2", current: true, remote: false)
        let topic = Branch(name: "topic", sha: "c1", current: false, remote: false)
        let tree = Worktree(path: "/fixture/tree", branch: "topic", sha: "c1")
        let backend = Fixture(
            compare: { _ in
                try await Task.sleep(for: .milliseconds(20))
                return .fixture([.fixture("example.swift", 3, 1)])
            }, log: { _ in [.fixture(2), .fixture(1)] }, heads: [head, topic], trees: [tree], snapshot: { _ in 1_000 })
        let browser = browser(backend, store)
        browser.library.choose([one, other])
        browser.go(.project(one))
        func latest(in repo: Repository) -> Reading { Reading([Subject(repo: repo, kind: .commit(.fixture(2)))]) }
        func uncommitted(in repo: Repository) -> Reading {
            Reading([Subject(repo: repo, kind: .worktree(tree, base: nil))])
        }

        try await reach { browser.reader.cached(latest(in: one)) != nil }
        #expect(browser.reader.cached(latest(in: other)) == nil)
        browser.show(.commits)
        browser.adoptFirst(browser.entries)
        #expect(browser.book?.reading == latest(in: one))

        try await reach { browser.reader.cached(latest(in: other)) != nil }
        browser.go(.project(other))
        browser.adoptFirst(browser.entries)
        #expect(browser.book?.reading == latest(in: other))

        try await reach { browser.reader.cached(uncommitted(in: other)) != nil }
        try await reach { browser.worktreeStats[tree.path] != nil }
        browser.show(.worktrees)
        browser.adoptFirst(browser.entries)
        #expect(browser.book?.reading == uncommitted(in: other))
        #expect(browser.worktreeStats[tree.path] == Stats([.fixture("example.swift", 3, 1)]))

        try await reach { browser.library.footprint.size(of: topic) != nil }
        #expect(browser.library.footprint.size(of: topic) == 1_000)
    }
}
