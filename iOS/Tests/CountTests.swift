import Foundation
import Testing

@testable import PocketCore

private let id = PullID(project: repo, number: 2154)

private func remark(_ id: String, _ body: String = "Hm", verdict: Verdict? = nil) -> ReviewComment {
    ReviewComment(
        id: id, author: "dev", avatar: nil, date: .distantPast, body: body, path: nil, line: nil, startLine: nil,
        isLeft: false, replyTo: nil, outdated: false, url: nil, verdict: verdict)
}

// Every list that can show a pull request.
@MainActor private struct Lists {
    let pocket: Pocket
    let inbox: InboxModel
    let project: ProjectModel
    let search: SearchModel
    let searchInside: SearchModel

    init(_ pocket: Pocket) async {
        _ = await pocket.ready()
        pocket.pin(repo)
        self.pocket = pocket
        (inbox, project) = (InboxModel(pocket), ProjectModel(repo, in: pocket))
        let library = RepositoriesModel(pocket)
        search = SearchModel(.everything, in: pocket, library: library, delay: .zero)
        searchInside = SearchModel(.project(repo), in: pocket, library: library, delay: .zero)
    }

    func refresh() async throws {
        await inbox.refresh()
        await project.refresh()
        for search in [search, searchInside] {
            search.text = ""
            search.text = "change"
            try await until { !search.isSearching }
        }
    }

    // The one that is read, in each list that has it.
    var rows: [Pull] {
        [inbox.sections.flatMap(\.pulls), project.pulls, search.pulls, searchInside.pulls, pocket.recentPulls]
            .compactMap { pulls in pulls.first { $0.id == id } }
    }
    var counts: [Int?] { rows.map(\.commentCount) }
    var news: [Int] { rows.map(pocket.ledger.news) }
}

@Suite @MainActor struct CountTests {
    private static let login = #"{"name":"reader","token":"ghp_a","scope":"one"}"#

    private func read(_ pocket: Pocket) async throws -> ReviewModel {
        let reader = ReviewModel(id, in: pocket)
        try await reader.settle()
        reader.stop()
        return reader
    }

    // One comment on a line and no conversation, which each answer that a guest gets counts in its own way.
    @Test func whatAGuestHasReadIsNotNew() async throws {
        try await exercise { phone in
            let forge = Forge(isGuest: true)
            await forge.put(example(2154), [note("inline-1")])
            let lists = await Lists(phone.launch(forge))
            try await lists.refresh()
            #expect(lists.counts == [nil, nil, nil, nil] && lists.news == [0, 0, 0, 0])

            for _ in 1...2 {
                _ = try await read(lists.pocket)
                #expect(lists.counts == [1, 1, 1, 1, 1] && lists.news == [0, 0, 0, 0, 0])
                try await lists.refresh()
                #expect(lists.counts == [1, 1, 1, 1, 1] && lists.news == [0, 0, 0, 0, 0])
                #expect(lists.rows.allSatisfy { $0.additions == 1 && $0 == lists.rows[0] })
            }

            await forge.disconnect()
            for _ in 1...2 {
                let saved = await Lists(phone.launch(forge))
                for _ in 1...2 {
                    try await saved.refresh()
                    #expect(saved.pocket.offline)
                    #expect(saved.counts == [1, 1, 1, 1, 1] && saved.news == [0, 0, 0, 0, 0])
                    _ = try await read(saved.pocket)
                    #expect(saved.counts == [1, 1, 1, 1, 1] && saved.news == [0, 0, 0, 0, 0])
                }
            }

            await forge.disconnect(false)
            let again = await Lists(phone.launch(forge))
            try await again.refresh()
            #expect(again.counts == [1, 1, 1, 1, 1] && again.news == [0, 0, 0, 0, 0])
        }
    }

    @Test func aReviewWithTextCountsInEveryListAndOnThePage() async throws {
        try await exercise(Self.login) { phone in
            let forge = Forge()
            var said = [
                note("inline-1"), note("inline-2", " \n"), remark("discussion-3"),
                remark("review-4", verdict: .approved), remark("review-5", "", verdict: .approved),
            ]
            await forge.put(example(2154), said, isRequested: true)
            let lists = await Lists(phone.launch(forge))
            try await lists.refresh()
            #expect(lists.counts == [3, 3, 3, 3] && lists.news == [0, 0, 0, 0])

            let review = try #require(try await read(lists.pocket).review)
            let page = review.files.flatMap { $0.comments.values.flatMap(\.self) } + review.discussion
            #expect(page.count == 5 && page.total == 3)
            #expect(lists.counts == [3, 3, 3, 3, 3] && lists.news == [0, 0, 0, 0, 0])
            try await lists.refresh()
            #expect(lists.counts == [3, 3, 3, 3, 3] && lists.news == [0, 0, 0, 0, 0])

            said.append(remark("review-6"))
            await forge.put(example(2154, updated: 2_000_000), said, isRequested: true)
            try await lists.refresh()
            #expect(lists.counts == [4, 4, 4, 4, 4] && lists.news == [1, 1, 1, 1, 1])
            _ = try await read(lists.pocket)
            #expect(lists.counts == [4, 4, 4, 4, 4] && lists.news == [0, 0, 0, 0, 0])

            // What is deleted does not hide the next one.
            await forge.put(example(2154, updated: 3_000_000), Array(said.dropFirst()), isRequested: true)
            _ = try await read(lists.pocket)
            await forge.put(example(2154, updated: 4_000_000), said, isRequested: true)
            try await lists.refresh()
            #expect(lists.counts == [4, 4, 4, 4, 4] && lists.news == [1, 1, 1, 1, 1])
        }
    }

    @Test func aListWithoutNumbersNeverSaysNew() async throws {
        for isGuest in [true, false] {
            try await exercise(isGuest ? nil : Self.login) { phone in
                let forge = Forge(isGuest: isGuest)
                await forge.simplify()
                await forge.put(example(2154), [note("inline-1")])
                let pocket = phone.launch(forge)
                #expect(await pocket.ready())
                let list = ProjectModel(repo, in: pocket)
                await list.refresh()
                _ = try await read(pocket)
                #expect(list.pulls.map(\.commentCount) == [1])

                // It changed, and the list does not say how much was said by now.
                await forge.put(example(2154, updated: 2_000_000), [note("inline-1"), note("inline-2")])
                await list.refresh()
                let pull = try #require(list.pulls.first)
                #expect(pocket.isUnread(pull) && pull.commentCount == nil && pocket.ledger.news(pull) == 0)
                // The commits are the same, so what they change is as well.
                #expect(pull.additions == 1)
                _ = try await read(pocket)
                #expect(list.pulls.map(\.commentCount) == [2] && list.pulls.map(pocket.ledger.news) == [0])
            }
        }
    }

    @Test func theNumberOfAnUnfinishedLoadIsNotKept() async throws {
        let whole = Edition(
            pull: example(1, comments: 9), changes: Batch(items: [], warnings: []),
            comments: Batch(items: [note("a"), note("b", "")], warnings: []))
        #expect(whole.listed.commentCount == 1 && whole.pull.commentCount == 9)
        let part = Edition(
            pull: whole.pull, changes: whole.changes, comments: Batch(items: [note("a")], warnings: ["Offline"]))
        #expect(part.listed.commentCount == nil)
    }
}

@Suite @MainActor struct JoiningTests {
    private let plain = {
        var pull = example(1, updated: 100)
        (pull.additions, pull.deletions, pull.fileCount) = (nil, nil, nil)
        return pull
    }()

    private func joined(_ pulls: Pull..., saved: [Pull] = []) async throws -> Pull {
        var result: Pull?
        try await exercise { phone in
            let pocket = phone.launch()
            _ = await pocket.ready()
            for pull in pulls { pocket.meet([pull]) }
            pocket.meet(saved, areSaved: true)
            result = pocket.pull(example(1).id)
        }
        return try #require(result)
    }

    @Test func theSameStateIsCompletedAndANewOneIsNot() async throws {
        var full = example(1, updated: 100, comments: 3)
        (full.checks, full.decision) = (.passing, .approved)
        #expect(try await joined(full, plain) == full)
        #expect(try await joined(plain, full) == full)
        #expect(try await joined(full, example(1, updated: 100, comments: 2)).commentCount == 2)

        let later = example(1, updated: 200)
        #expect(try await joined(full, later).commentCount == nil)
        #expect(try await joined(full, later).checks == .passing)
        // Another commit has checks and lines of its own.
        var pushed = example(1, rev: "b", updated: 200)
        (pushed.additions, pushed.deletions, pushed.fileCount) = (nil, nil, nil)
        let result = try await joined(full, pushed)
        #expect(result.checks == nil && result.additions == nil && result.head == "b")
        // A search can be behind.
        #expect(try await joined(later, full).updated == later.updated)
    }

    // What is on the page is what was read, and a list only fills in what its source leaves out.
    @Test func aPageIsCompletedByTheListItWasOpenedFrom() {
        var listed = example(1, rev: "b", updated: 200, comments: 4)
        (listed.checks, listed.decision, listed.commitCount) = (.failing, .approved, 3)
        listed.reviewers = [Reviewer(name: "mia", avatar: nil, verdict: .approved)]
        let whole = plain.completed(by: listed)
        #expect(whole.head == "a" && whole.updated == plain.updated && whole.title == plain.title)
        #expect(whole.checks == .failing && whole.decision == .approved && whole.reviewers?.map(\.name) == ["mia"])
        #expect([whole.commitCount, whole.commentCount, whole.additions, whole.fileCount] == [3, 4, 1, 1])
        var known = plain
        (known.checks, known.reviewers) = (.passing, [])
        #expect(known.completed(by: listed).checks == .passing && known.completed(by: listed).reviewers == [])
        #expect(plain.completed(by: nil) == plain)
    }

    @Test func aSourceThatKnowsLessReplacesNothing() async throws {
        let found = Pull(
            id: plain.id, title: plain.title, body: "", author: "dev", avatar: nil, state: .open,
            updated: plain.updated, base: "", head: "", baseBranch: "", headBranch: "", additions: nil, deletions: nil,
            fileCount: nil, commentCount: nil)
        #expect(try await joined(plain, found) == plain)
        #expect(try await joined(found, plain) == plain)
    }

    @Test func whatWasSavedIsBehindWhatIsKnown() async throws {
        var (fresh, saved) = (example(1, updated: 100, comments: 3), example(1, updated: 100, comments: 2))
        (fresh.checks, saved.checks) = (.passing, .pending)
        #expect(try await joined(fresh, saved: [saved]) == fresh)
        #expect(try await joined(plain, saved: [saved]) == saved)
        #expect(try await joined(saved: [saved]) == saved)
    }
}
