import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let one = Repository.fixture("one")
private let two = Repository.fixture("two")

@Test @MainActor func requestedPullRequestsOpenWithoutJoiningTheChosenProjects() async throws {
    try await withStore { store in
        let browser = browser(Fixture(), store)
        browser.library.choose([two])
        browser.showsProjects = true
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .pulls([.fixture(2), .fixture(1)])))
        #expect(browser.place == .project(one) && browser.section == .pulls && !browser.showsProjects)
        #expect(browser.reading?.subjects.map { $0.pull?.number } == [2, 1])
        #expect(browser.book?.chapters.first?.phase == .ready)
        #expect(browser.library.repositories == [two] && browser.library.visitors == [one])
        #expect(Library(backend: Fixture(), store: store, folders: []).repositories == [two])
    }
}

@Test @MainActor func everyRequestOpensWhatItNames() async throws {
    try await withStore { store in
        let browser = browser(Fixture(), store)
        let commits = [Commit.fixture(2), .fixture(1)]
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .pullCommit(.fixture(1), commits[0])))
        #expect(browser.section == .pulls && browser.lens == .commits([commits[0]]))
        #expect(browser.page?.subject.kind == .pull(.fixture(1), .commit(commits[0])))

        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .commits(commits)))
        #expect(browser.section == .commits)
        #expect(browser.book?.chapters.map(\.subject.title) == ["Commit 2", "Commit 1"])

        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .commits([commits[1]])))
        #expect(browser.page?.subject.kind == .commit(commits[1]))

        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .file(path: "a.swift", ref: "c1")))
        #expect(browser.section == .files && browser.page?.blocks.first?.path == "a.swift")
        #expect(browser.page?.blocks.first?.diff?.lines.first?.text == "a.swift at c1")

        let tree = Worktree(path: "/fixture/one", branch: "main", sha: "c1")
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .worktree(tree)))
        #expect(browser.section == .worktrees && browser.page?.subject.kind == .worktree(tree, base: nil))

        try await browser.openFromCLI(ReaderLaunch(repo: two, target: .project))
        #expect(browser.place == .project(two) && browser.reading == nil)
        #expect(browser.library.visitors == [one, two])
    }
}

@Test @MainActor func failedRequestSaysWhy() async throws {
    try await withStore { store in
        let backend = Fixture(compare: { comparison in
            if case .pull(let pr, _) = comparison, pr.number == 1 { throw Fixture.Failure() }
            return .fixture([.fixture("example.swift")])
        })
        let browser = browser(backend, store)
        for pulls in [[PullRequest.fixture(1)], [.fixture(1), .fixture(2)]] {
            let failure = await #expect(throws: Browser.LaunchFailure.self) {
                try await browser.openFromCLI(ReaderLaunch(repo: one, target: .pulls(pulls)))
            }
            #expect(failure?.localizedDescription == "Not available")
        }
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .pulls([.fixture(2)])))
    }
}

@Test @MainActor func requestedNeighboursOpenAsOneChange() async throws {
    actor Record {
        var comparisons: [Comparison] = []
        func add(_ comparison: Comparison) { comparisons.append(comparison) }
    }
    let record = Record()
    try await withStore { store in
        let backend = Fixture(
            compare: { comparison in
                await record.add(comparison)
                return .fixture([.fixture("example.swift")])
            },
            log: { _ in
                try await Task.sleep(for: .milliseconds(40))
                return (1...5).reversed().map(Commit.fixture)
            })
        let browser = browser(backend, store)
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .commits([.fixture(4), .fixture(3)])))
        #expect(browser.page?.subject.title == "2 commits" && browser.isCombined)
        #expect(await record.comparisons == [.revisions(base: "c3^", head: "c4", mergeBase: false)])
    }
}

@Test @MainActor func requestedFileBringsItsRevisionToTheFilesTab() async throws {
    try await withStore { store in
        let (checkout, main, loose) = (
            String(repeating: "a", count: 40), String(repeating: "b", count: 40), String(repeating: "c", count: 40)
        )
        let path = "apps/api/scripts/issue.ts"
        var backend = Fixture()
        backend.path = path
        backend.heads = [
            Branch(name: "codex/policies", sha: checkout, current: true, remote: false),
            Branch(name: "origin/main", sha: main, current: false, remote: true),
            Branch(name: "main", sha: main, current: false, remote: false),
        ]
        let browser = browser(backend, store)
        browser.go(.project(one))
        browser.show(.files)
        try await reach { browser.trees.value != nil && browser.branches.value != nil }
        #expect(browser.refTitle(for: one) == "codex/policies" && browser.refChoice(for: one) == "HEAD")

        // The tree and the picker show the revision the file is read at, not the checkout.
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .file(path: path, ref: main)))
        #expect(browser.page?.blocks.first?.diff?.lines.first?.text == "\(path) at \(main)")
        #expect(browser.ref(for: one) == main && browser.trees.key == Browser.TreeKey(repo: one, ref: main))
        #expect(browser.refTitle(for: one) == "main" && browser.refChoice(for: one) == "main")
        #expect(browser.expanded[one]?.isSuperset(of: ["apps", "apps/api", "apps/api/scripts"]) == true)

        // A commit that no branch ends at goes by its short hash.
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .file(path: path, ref: loose)))
        #expect(browser.trees.key?.ref == loose)
        #expect(browser.refTitle(for: one) == "ccccccc" && browser.refChoice(for: one) == loose)

        // Choosing a branch takes the file along.
        browser.setRef("HEAD", for: one)
        #expect(browser.refTitle(for: one) == "codex/policies")
        #expect(browser.reading?.single?.kind == .file(path, ref: "HEAD"))
    }
}

@Test @MainActor func requestedCommitsBringAHistoryThatHoldsThem() async throws {
    try await withStore { store in
        let main = String(repeating: "b", count: 40)
        let checkout = (1...5).reversed().map(Commit.fixture)
        let upstream = (11...13).reversed().map(Commit.fixture)
        let loose = [Commit.fixture(22), .fixture(21)]
        var backend = Fixture(log: { ref in
            switch ref {
            case "HEAD": checkout
            case main: upstream
            case "c22": loose
            case "c21": [loose[1]]
            default: []
            }
        })
        backend.heads = [
            Branch(name: "topic", sha: "c5", current: true, remote: false),
            Branch(name: "origin/main", sha: main, current: false, remote: true),
        ]
        let browser = browser(backend, store)
        @MainActor func listed() -> [String] { browser.entries.map(\.title) }

        // A file read on another branch leaves the list on that branch.
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .file(path: "a.swift", ref: main)))
        #expect(browser.ref(for: one) == main)

        // Commits of the checkout bring its history back, so they are in the list and read as one change.
        let asked = [checkout[0], checkout[1], checkout[2]]
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .commits(asked)))
        #expect(browser.ref(for: one) == "HEAD" && browser.refTitle(for: one) == "topic")
        #expect(listed() == checkout.map(\.subject) && browser.picks.count == 3)
        #expect(browser.page?.subject.title == "3 commits" && browser.isCombined)

        // The same goes for a single commit.
        browser.setRef(main, for: one)
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .commits([checkout[3]])))
        #expect(browser.ref(for: one) == "HEAD" && listed().contains("Commit 2"))
        #expect(browser.selection?.title == "Commit 2")

        // A history in view that holds the commits stays.
        browser.setRef(main, for: one)
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .commits([upstream[1], upstream[2]])))
        #expect(browser.ref(for: one) == main && browser.isCombined)

        // Commits that neither history holds are listed from the newest of them.
        try await browser.openFromCLI(ReaderLaunch(repo: one, target: .commits([loose[1], loose[0]])))
        #expect(browser.ref(for: one) == "c22" && listed() == ["Commit 22", "Commit 21"])
        #expect(browser.page?.subject.title == "2 commits" && browser.isCombined)
    }
}
