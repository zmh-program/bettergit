import Foundation
import Testing

@testable import PocketCore

@Suite @MainActor struct FeedTests {
    private let shared = example(1, in: repo, updated: 300)

    @Test func everyPullRequestAppearsOnceInTheFirstSectionItFits() {
        let feed = Feed(
            requested: [shared], authored: [shared, example(2, updated: 100), example(3, updated: 200)],
            projects: [example(2), shared, example(4)], closedAuthored: [example(5, state: .merged)],
            closedProjects: [example(5, state: .merged), example(6, state: .closed)])
        let sections = feed.sections(pinned: [repo])
        #expect(sections.map(\.kind) == [.requested, .authored, .projects, .closed])
        #expect(sections.map { $0.pulls.map(\.id.number) } == [[1], [3, 2], [4], [5, 6]])
    }

    @Test func emptySectionsAndUnpinnedProjectsAreLeftOut() {
        let feed = Feed(
            requested: [], authored: [example(2, in: secondRepo)], projects: [example(4), example(7, in: secondRepo)],
            closedAuthored: [example(8, state: .closed)], closedProjects: [example(6, state: .closed)])
        let sections = feed.sections(pinned: [secondRepo])
        #expect(sections.map(\.kind) == [.authored, .projects, .closed])
        #expect(sections.map { $0.pulls.map(\.id.number) } == [[2], [7], [8]])
    }

    @Test func aPartThatDidNotArriveStaysAsItWas() {
        let old = Feed(requested: [shared], authored: [example(2)], projects: [example(3)])
        let new = Feed(requested: nil, authored: [], projects: [example(4)]).recovering(old)
        #expect(new.requested == [shared])
        #expect(new.authored == [])
        #expect(new.projects?.map(\.id.number) == [4])
    }
}

@Suite @MainActor struct LedgerTests {
    private func make(_ run: (UserDefaults, Ledger) throws -> Void) rethrows {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try run(defaults, Ledger(defaults, key: "ledger.test"))
    }

    @Test func somethingIsReadOnceItWasOpenedAndUntilItChanges() {
        make { _, ledger in
            let pull = example(1, updated: 100, comments: 5)
            #expect(ledger.isRead(pull) == nil && ledger.news(pull) == 0)
            ledger.see(pull, comments: 5, asOf: Date(timeIntervalSince1970: 110))
            #expect(ledger.isRead(pull) == true)
            let later = example(1, updated: 200, comments: 7)
            #expect(ledger.isRead(later) == false && ledger.news(later) == 2)
            // A list that is behind what was read does not make it unread again.
            ledger.see(later, comments: 7)
            #expect(ledger.isRead(pull) == true && ledger.news(pull) == 0)
        }
    }

    @Test func onlyTwoNumbersOfEverythingMakeNews() {
        make { _, ledger in
            ledger.see(example(1, updated: 100), comments: 5)
            #expect(ledger.news(example(1, updated: 200)) == 0)
            // Nobody knows how many there were to read, so the next number says nothing.
            ledger.markRead([example(1, updated: 200)])
            #expect(ledger.news(example(1, updated: 200, comments: 7)) == 0)
            ledger.markRead([example(1, updated: 200, comments: 7)])
            ledger.markRead([example(1, updated: 200)])
            #expect(ledger.news(example(1, updated: 300, comments: 8)) == 1)
            // Something was deleted.
            #expect(ledger.news(example(1, updated: 300, comments: 6)) == 0)
        }
    }

    // The page tells what is new while the visit is still to be noted.
    @Test func whatIsNewIsKnownBeforeItWasNoted() {
        make { _, ledger in
            let pull = example(1)
            #expect(ledger[pull.id] == nil)
            ledger.see(pull, asOf: Date(timeIntervalSince1970: 110))
            @MainActor func before(_ head: String) -> String? { ledger[pull.id]?.before(head)?.head }
            #expect(before("a") == nil && before("b") == "a" && ledger[pull.id]?.before == nil)
            ledger.see(example(1, rev: "b"))
            #expect(before("b") == "a" && before("c") == "a")
            // A source that does not name the commit changes nothing, and a branch can go back to where it was.
            #expect(before("") == "a" && before("a") == nil)
            #expect(ledger[pull.id]?.before("c")?.date == Date(timeIntervalSince1970: 110))
        }
    }

    @Test func markingUnreadKeepsTheLastVisit() {
        make { _, ledger in
            let pull = example(1, updated: 100, comments: 5)
            let visit = Date(timeIntervalSince1970: 110)
            ledger.see(pull, comments: 5, asOf: visit)
            ledger.markUnread(pull)
            #expect(ledger.isRead(pull) == false && ledger.news(pull) == 0)
            #expect(ledger[pull.id]?.read == visit)
            ledger.markRead([pull])
            #expect(ledger.isRead(pull) == true)
            ledger.markUnread(pull)
            ledger.see(pull)
            #expect(ledger.isRead(pull) == true)
        }
    }

    @Test func doneLastsUntilTheNextUpdate() {
        make { _, ledger in
            let pull = example(1, updated: 100)
            ledger.setDone(pull, true)
            #expect(ledger.isDone(pull) && ledger.isRead(pull) == nil)
            #expect(!ledger.isDone(example(1, updated: 101)))
            ledger.setDone(pull, false)
            #expect(!ledger.isDone(pull))
        }
    }

    @Test func recordsSurviveARelaunchAndTheOldestMakeRoom() {
        make { defaults, ledger in
            ledger.see(example(1, updated: 100), comments: 3, asOf: Date(timeIntervalSince1970: 120))
            ledger.setDone(example(2, updated: 50), true)
            let relaunched = Ledger(defaults, key: "ledger.test")
            #expect(relaunched.records == ledger.records)
            #expect(relaunched.isDone(example(2, updated: 50)))

            relaunched.markRead((10..<(10 + Ledger.limit)).map { example($0, updated: 1_000 + Double($0)) })
            #expect(relaunched.records.count == Ledger.limit)
            #expect(relaunched[example(1).id] == nil)
            #expect(relaunched[example(10).id] != nil)
        }
    }
}

@Suite @MainActor struct InboxTests {
    private let own = #"{"name":"reader","token":"ghp_a","scope":"one"}"#

    @Test func unreadAndDoneFollowWhatIsReadHere() async throws {
        try await exercise(own) { phone in
            let pocket = phone.launch()
            await phone.api.answer(
                Feed(
                    requested: [example(1)], authored: [example(2)], projects: [], closedAuthored: [],
                    closedProjects: []))
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            #expect(inbox.unread.count == 2 && inbox.sections.count == 2)
            #expect(
                inbox.next(after: example(1).id)?.id.number == 2 && inbox.next(after: example(7).id)?.id.number == 1)

            try await ReviewModel(example(1).id, in: pocket).settle()
            #expect(inbox.unread.map(\.id.number) == [2] && inbox.next(after: example(2).id) == nil)
            pocket.ledger.setDone(example(2), true)
            #expect(inbox.unread.isEmpty)
            #expect(inbox.sections.map(\.kind) == [.requested])
            #expect(inbox.hasDone)
            inbox.showsDone = true
            #expect(inbox.sections.count == 2)
            inbox.showsDone = false

            inbox.showsUnreadOnly = true
            #expect(inbox.sections.isEmpty)
            pocket.ledger.markUnread(example(1))
            #expect(inbox.sections.count == 1)
            // It is read by opening it, and stays in sight until the list is loaded again.
            inbox.opened(example(1).id)
            pocket.ledger.markRead([example(1)])
            #expect(inbox.sections.count == 1)
            await inbox.refresh()
            #expect(inbox.sections.isEmpty)
        }
    }

    @Test func newCommentsAreCountedFromTheLastVisit() async throws {
        try await exercise(own) { phone in
            let pocket = phone.launch()
            let before = Date(timeIntervalSinceNow: -100)
            await phone.api.write([note("inline-1", date: before)], updated: 100)
            let reader = ReviewModel(example(1).id, in: pocket)
            try await reader.settle()
            #expect(reader.lastVisit == nil)
            #expect(!reader.isNew(note("inline-1", date: before)))
            reader.stop()

            let later = Date(timeIntervalSinceNow: 5)
            let list = example(1, updated: 200, comments: 3)
            #expect(pocket.isUnread(list) && pocket.ledger.news(list) == 2)
            await phone.api.write(
                [
                    note("inline-1", date: before), note("inline-2", date: later),
                    note("inline-3", date: later, author: "reader"),
                ], updated: 200)
            let again = ReviewModel(example(1).id, in: pocket)
            try await again.settle()
            #expect(!pocket.isUnread(list) && pocket.ledger.news(list) == 0)
            let comments = try #require(again.review?.files.first?.comments.values.first)
            // What the reader wrote is not news to the reader.
            #expect(comments.filter(again.isNew).map(\.id) == ["inline-2"])
        }
    }

    @Test func aCommentThatIsOnlyCountedIsNotNewForever() async throws {
        try await exercise(own) { phone in
            let pocket = phone.launch()
            let list = example(1, comments: 4)
            await phone.api.answer(Feed(requested: [list]))
            await InboxModel(pocket).refresh()
            try await ReviewModel(list.id, in: pocket).settle()
            #expect(pocket.ledger.news(list) == 0)
            #expect(pocket.ledger.news(example(1, updated: 2_000_000, comments: 5)) == 1)
        }
    }

    @Test func leavingBeforeTheCommentsArriveKeepsThemNew() async throws {
        try await exercise(own) { phone in
            let pocket = phone.launch()
            try await ReviewModel(example(1).id, in: pocket).settle()
            let visit = try #require(pocket.ledger[example(1).id]?.read)
            await phone.api.configure("b")
            await phone.api.hold(.comments)
            let reader = ReviewModel(example(1).id, in: pocket)
            reader.start()
            try await until { reader.review?.pull.head == "b" }
            reader.stop()
            await phone.api.letGo()
            #expect(pocket.ledger[example(1).id]?.read == visit)
            #expect(pocket.ledger[example(1).id]?.head == "b")
        }
    }

    @Test func savedContentStaysWhenGitHubIsAwayOrTurnsTheTokenDown() async throws {
        try await exercise(own) { phone in
            await phone.api.answer(Feed(requested: [example(1)], authored: []))
            await InboxModel(phone.launch()).refresh()

            await phone.api.configure(fail: true)
            let pocket = phone.launch()
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            #expect(inbox.sections.count == 1 && inbox.error == nil && pocket.offline)

            await phone.api.configure()
            await phone.api.reject()
            await inbox.refresh()
            #expect(inbox.sections.count == 1 && pocket.isRejected)

            pocket.reach(false)
            pocket.reach(true)
            #expect(!pocket.offline && pocket.reconnections == 1)
        }
    }

    @Test func aGuestIsOnlyAskedAboutPinnedProjects() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            #expect(inbox.feed != nil && inbox.sections.isEmpty)
            #expect(await phone.api.inboxRequests.isEmpty)
            pocket.pin(repo)
            await phone.api.answer(Feed(requested: [], authored: [], projects: [example(1)]))
            await inbox.refresh()
            #expect(await phone.api.inboxRequests == [[repo]])
            #expect(inbox.sections.map(\.kind) == [.projects])
            pocket.unpin(repo)
            #expect(inbox.sections.isEmpty)
        }
    }

    @Test func aFreshInboxIsNotAskedForAgain() async throws {
        try await exercise(own) { phone in
            let inbox = InboxModel(phone.launch())
            await inbox.refresh()
            inbox.refreshIfStale()
            #expect(!inbox.isLoading)
            inbox.refreshIfStale(now: Date(timeIntervalSinceNow: 61))
            #expect(inbox.isLoading)
            try await until { !inbox.isLoading }
            #expect(await phone.api.inboxRequests.count == 2)
        }
    }
}

// A project is followed from the first time it is pinned or opened.
@Suite @MainActor struct FollowingTests {
    private static let own = #"{"name":"reader","token":"ghp_a","scope":"one"}"#

    private func seconds(_ offset: TimeInterval) -> TimeInterval { Date.now.timeIntervalSince1970 + offset }

    @Test func anUpgradeCountsOnlyWhatIsMeantForThePerson() async throws {
        try await exercise(Self.own) { phone in
            phone.defaults.set([repo.slug, secondRepo.slug], forKey: "library.one")
            let forge = Forge()
            for number in 1...40 {
                await forge.put(example(number, updated: seconds(-60)))
                await forge.put(example(number, in: secondRepo, state: .merged, updated: seconds(-60)))
            }
            await forge.put(example(50, updated: seconds(-90_000)), isRequested: true)
            await forge.put(example(51, author: "reader", updated: seconds(-90_000)))
            await forge.put(example(52, in: secondRepo, state: .merged, author: "reader", updated: seconds(-90_000)))
            for _ in 1...2 {
                let pocket = phone.launch(forge)
                #expect(await pocket.ready())
                let inbox = InboxModel(pocket)
                await inbox.refresh()
                #expect(inbox.sections.flatMap(\.pulls).count == 83)
                #expect(inbox.unread.map(\.id.number) == [50, 51, 52])
                // The page of a project says the same, and a dot in front of it tells where they are.
                let list = ProjectModel(repo, in: pocket)
                await list.refresh()
                #expect(list.pulls.count == 42)
                #expect(Set(list.pulls.filter(pocket.isUnread).map(\.id.number)) == [50, 51])
                inbox.showsUnreadOnly = true
                #expect(inbox.sections.flatMap(\.pulls).count == 3)
            }
        }
    }

    @Test func whatChangesAfterPinningIsUnread() async throws {
        try await exercise { phone in
            let forge = Forge(isGuest: true)
            await forge.put(example(1, updated: seconds(-60)))
            let pocket = phone.launch(forge)
            #expect(await pocket.ready())
            pocket.pin(repo)
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            #expect(inbox.sections.count == 1 && inbox.unread.isEmpty)

            await forge.put(example(2, updated: seconds(60)))
            await inbox.refresh()
            #expect(inbox.unread.map(\.id.number) == [2])
            let list = ProjectModel(repo, in: pocket)
            await list.refresh()
            #expect(list.pulls.filter(pocket.isUnread).map(\.id.number) == [2])

            // It stays the first time, whatever becomes of the project and the app.
            let since = phone.defaults.dictionary(forKey: "followed.public") as? [String: Date]
            #expect(since?.keys.sorted() == [repo.id])
            pocket.unpin(repo)
            pocket.forget(repo)
            let relaunched = phone.launch(forge)
            #expect(await relaunched.ready())
            relaunched.pin(repo)
            relaunched.visit(repo)
            #expect(phone.defaults.dictionary(forKey: "followed.public") as? [String: Date] == since)
            #expect(relaunched.isUnread(example(2, updated: seconds(60))))

            // And it comes along to an account.
            try await relaunched.signIn(token: "ghp_a")
            let scope = relaunched.reading.scope
            #expect(phone.defaults.dictionary(forKey: "followed.\(scope)") as? [String: Date] == since)
            try await relaunched.signOut()
            #expect(phone.settings(of: scope).isEmpty)
            #expect(phone.defaults.dictionary(forKey: "followed.public") as? [String: Date] == since)
        }
    }

    @Test func aProjectThatIsOnlyOpenedIsFollowedAsWell() async throws {
        try await exercise { phone in
            let forge = Forge(isGuest: true)
            await forge.put(example(1, updated: seconds(-60)))
            let pocket = phone.launch(forge)
            #expect(await pocket.ready())
            // One that was found somewhere and never opened asks for nothing.
            #expect(!pocket.isUnread(example(1, updated: seconds(60))))
            let list = ProjectModel(repo, in: pocket)
            await list.refresh()
            #expect(!list.pulls.contains(where: pocket.isUnread))
            await forge.put(example(1, updated: seconds(60)))
            await list.refresh()
            #expect(list.pulls.allSatisfy(pocket.isUnread))
        }
    }

    @Test func anOldOneCanBeMarkedAsUnread() async throws {
        try await exercise(Self.own) { phone in
            let forge = Forge()
            await forge.put(example(1, updated: seconds(-60)))
            let pocket = phone.launch(forge)
            #expect(await pocket.ready())
            pocket.pin(repo)
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            let pull = try #require(inbox.sections.first?.pulls.first)
            #expect(!pocket.isUnread(pull) && inbox.unread.isEmpty)
            pocket.ledger.markUnread(pull)
            #expect(pocket.isUnread(pull) && inbox.unread == [pull])
            let relaunched = phone.launch(forge)
            #expect(await relaunched.ready())
            #expect(relaunched.isUnread(pull))

            try await ReviewModel(pull.id, in: pocket).settle()
            #expect(!pocket.isUnread(pull) && inbox.unread.isEmpty)
            pocket.ledger.markUnread(pull)
            inbox.markAllRead()
            #expect(!pocket.isUnread(pull))
            // Anything that is done stays done, read or not.
            pocket.ledger.setDone(pull, true)
            pocket.ledger.markUnread(pull)
            #expect(inbox.unread.isEmpty && inbox.sections.isEmpty && inbox.hasDone)
        }
    }

    @Test func whatIsNoLongerAskedForStopsAsking() async throws {
        try await exercise(Self.own) { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            await phone.api.answer(Feed(requested: [example(1)], authored: [], projects: []))
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            #expect(pocket.isUnread(example(1)))
            await phone.api.answer(Feed(requested: [], authored: [], projects: []))
            await inbox.refresh()
            #expect(!pocket.isUnread(example(1)))
            // A part that did not arrive changes nothing.
            await phone.api.answer(Feed(requested: [example(1)], authored: [], projects: []))
            await inbox.refresh()
            await phone.api.answer(Feed(requested: nil, authored: [], projects: []))
            await inbox.refresh()
            #expect(pocket.isUnread(example(1)) && inbox.unread.count == 1)
            try await pocket.signOut()
            #expect(!pocket.isUnread(example(1)))
        }
    }
}
