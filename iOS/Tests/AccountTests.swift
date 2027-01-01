import Foundation
import Testing

@testable import PocketCore

// Written by the version before accounts, projects and read state had a store of their own.
private enum Earlier {
    static let login = #"{"name":"reader","token":"ghp_a","scope":"one"}"#
    static let pull =
        #"{"additions":3,"author":"dev","avatar":"https://avatars.githubusercontent.com/u/1?v=4","base":"base","baseBranch":"main","body":"Body","commentCount":1,"deletions":1,"fileCount":1,"head":"head","headBranch":"topic","id":{"number":7,"project":{"slug":"sample/project"}},"state":"open","title":"Change","updated":800000000}"#
    static let edition =
        #"{"changes":{"items":[{"additions":1,"deletions":0,"patch":"@@ -0,0 +1 @@\n+let id = 7","path":"App.swift","sha":"abc","status":"modified"}],"warnings":[]},"comments":{"items":[{"author":"dev","body":"Line one","date":800000100,"id":"inline-4","isLeft":false,"line":1,"outdated":false,"path":"App.swift"}],"warnings":[]},"fetchedAt":800000200,"pull":"#
        + pull + "}"
    static let positions =
        #"{"sample/project#7":{"revision":"base...head","file":"App.swift","line":1,"saved":800000300}}"#
}

@Suite @MainActor struct UpgradeTests {
    @Test func earlierPayloadsDecode() throws {
        let decoder = JSONDecoder()
        let pull = try decoder.decode(Pull.self, from: Data(Earlier.pull.utf8))
        #expect(pull.id == PullID(project: repo, number: 7) && pull.additions == 3)
        #expect(pull.checks == nil && pull.decision == nil)
        // That version left the reviews out of its number, which must not pass for the whole.
        #expect(pull.commentCount == nil)
        let counted = example(7, comments: 4)
        #expect(try decoder.decode(Pull.self, from: JSONEncoder().encode(counted)) == counted)
        let edition = try decoder.decode(Edition.self, from: Data(Earlier.edition.utf8))
        #expect(edition.pull == pull && edition.comments.items.first?.verdict == nil)
        let review = try edition.render()
        #expect(review.files.first?.comments[1]?.first?.body == "Line one")
        let login = try decoder.decode(Login.self, from: Data(Earlier.login.utf8))
        #expect(login == Login(name: "reader", token: "ghp_a", scope: "one"))
        #expect(Account(login).kind == .classic)
    }

    @Test func anUpgradeKeepsTheTokenProjectsReviewsAndPositions() async throws {
        try await exercise(Earlier.login) { phone in
            phone.defaults.set(["b/zebra", "sample/project", "a/apple"], forKey: "library.one")
            phone.defaults.set(Data(Earlier.positions.utf8), forKey: "positions.one")
            let edition = try JSONDecoder().decode(Edition.self, from: Data(Earlier.edition.utf8))
            try await DiskStore(root: phone.root).saveReview(edition, scope: "one")
            await phone.api.configure(fail: true)

            let pocket = phone.launch()
            #expect(await pocket.ready())
            #expect(pocket.account?.name == "reader")
            #expect(pocket.pinned.map(\.slug) == ["a/apple", "sample/project", "b/zebra"])
            #expect(phone.defaults.stringArray(forKey: "library.one") == ["b/zebra", "sample/project", "a/apple"])
            // It was read after its last change, so it does not come back as unread.
            #expect(!pocket.isUnread(edition.pull))
            #expect(pocket.isUnread(example(7, updated: 2_000_000_000)))
            try await until { pocket.recentPulls.count == 1 }

            let reader = ReviewModel(edition.pull.id, in: pocket)
            try await reader.settle()
            #expect(reader.review?.pull == edition.pull)
            #expect(reader.focusPath == "App.swift" && reader.focusLine == 1)

            // The old list is only read once.
            for project in pocket.pinned { pocket.unpin(project) }
            let relaunched = phone.launch()
            #expect(await relaunched.ready())
            #expect(relaunched.pinned.isEmpty)
        }
    }
}

@Suite @MainActor struct AccountTests {
    @Test func aNewTokenForTheSamePersonKeepsWhatIsSaved() async throws {
        try await exercise(Earlier.login) { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            pocket.pin(repo)
            try await ReviewModel(example(1).id, in: pocket).settle()
            await phone.api.reject()
            await InboxModel(pocket).refresh()
            #expect(pocket.isRejected)
            await phone.api.reject(false)
            await phone.api.rename("Reader")

            let session = pocket.session
            try await pocket.signIn(token: "  github_pat_b\n")
            #expect(pocket.session == session && pocket.renewals == 1 && !pocket.isRejected)
            #expect(pocket.reading.scope == "one" && pocket.account?.kind == .fineGrained)
            #expect(pocket.pinned == [repo] && pocket.ledger.isRead(example(1)) == true)
            #expect(await pocket.reading.cached(example(1).id) != nil)

            let relaunched = phone.launch()
            #expect(await relaunched.ready())
            #expect(relaunched.reading.scope == "one" && relaunched.account?.kind == .fineGrained)
        }
    }

    // Everything that can still be on its way when the account changes, each held until it did.
    @Test func nothingOnItsWayReachesTheNextAccount() async throws {
        try await exercise(Earlier.login) { phone in
            let edition = try JSONDecoder().decode(Edition.self, from: Data(Earlier.edition.utf8))
            try await DiskStore(root: phone.root).saveReview(edition, scope: "one")
            let service = HeldService()
            let pocket = phone.launch(service)
            #expect(await pocket.ready())
            let saved = ReviewModel(edition.pull.id, in: pocket)
            saved.start()
            try await until { saved.review != nil }
            let file = try #require(saved.review?.files.first?.file)

            let inbox = InboxModel(pocket)
            let library = RepositoriesModel(pocket)
            let list = ProjectModel(repo, in: pocket)
            let search = SearchModel(.everything, in: pocket, library: library, delay: .zero)
            let reader = ReviewModel(example(31).id, in: pocket)
            inbox.start()
            library.start()
            list.start()
            reader.start()
            search.text = "change"
            let source = Task { try await saved.source(file) }
            // One request each, two for the search, one for the source and one for the saved review.
            while await service.count < 8 { try await Task.sleep(for: .milliseconds(5)) }

            try await pocket.signOut()
            await service.release()
            await #expect(throws: (any Error).self) { try await source.value }
            try await until {
                !inbox.isLoading && !library.isLoading && !list.isLoading && !search.isSearching && !reader.isLoading
                    && !saved.isLoading
            }
            saved.remember(file: "App.swift", line: 9)
            list.start(.past)
            await inbox.refresh()

            #expect(pocket.knownPulls.isEmpty && pocket.recentPulls.isEmpty && pocket.ledger.records.isEmpty)
            #expect(pocket.list(Reading.listKey(repo)) == nil && pocket.visited.isEmpty)
            #expect(!pocket.isPrivate(repo) && pocket.position(in: edition.pull.id) == nil)
            #expect(phone.settings(of: Pocket.guest).isEmpty && phone.settings(of: "one").isEmpty)
            #expect(await pocket.disk.usage(scope: Pocket.guest) == 0)
            #expect(await pocket.disk.usage(scope: "one") == 0)
            #expect(reader.review == nil && inbox.feed == nil && library.repositories.isEmpty)
        }
    }

    @Test func aRefusalOfTheOldTokenSaysNothingAboutTheNewOne() async throws {
        try await exercise(Earlier.login) { phone in
            await phone.api.answer(Feed(requested: [example(1)], authored: []))
            let old = HeldService()
            let pocket = phone.launch { [api = phone.api] login -> any Service in
                if login?.token == "ghp_a" { old } else { api }
            }
            let inbox = InboxModel(pocket)
            inbox.start()
            while await old.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
            try await pocket.signIn(token: "ghp_b")
            await old.release(.rejected)
            try await until { !inbox.isLoading }
            #expect(!pocket.isRejected && inbox.error == nil)
            #expect(inbox.sections.count == 1)
        }
    }

    @Test func aLockedKeychainIsNotReplaced() async throws {
        try await exercise(Earlier.login) { phone in
            phone.keyring.setLocked(true)
            let pocket = phone.launch()
            await #expect(throws: ReaderError.message("Locked")) { try await pocket.signIn(token: "ghp_b") }
            phone.keyring.setLocked(false)
            let saved = try phone.keyring.read()
            #expect(saved == Earlier.login)
            #expect(await pocket.ready())
            #expect(pocket.account?.name == "reader")
        }
    }

    @Test func aGuestTakesProjectsAndReadStateAlong() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            pocket.pin(repo)
            try await ReviewModel(example(1).id, in: pocket).settle()
            let session = pocket.session
            try await pocket.signIn(token: "ghp_a")
            #expect(pocket.session != session && pocket.reading.scope != Pocket.guest)
            #expect(pocket.pinned == [repo] && pocket.ledger.isRead(example(1)) == true)
            // What was saved is still there without asking for it again.
            #expect(await pocket.reading.cached(example(1).id) != nil)
            try await until { pocket.recentPulls.count == 1 }

            pocket.pin(secondRepo)
            try await pocket.signOut()
            #expect(pocket.account == nil && pocket.pinned == [repo])
            #expect(await pocket.reading.cached(example(1).id) != nil)
        }
    }

    @Test func signingOutLeavesNothingOfTheAccount() async throws {
        try await exercise(Earlier.login) { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            pocket.pin(secondRepo)
            pocket.learn([Repository(project: secondRepo, isPrivate: true)])
            // An earlier version kept a filter for each project.
            phone.defaults.set([secondRepo.id: "open"], forKey: "filters.one")
            pocket.place = Data("here".utf8)
            try await ReviewModel(example(1).id, in: pocket).settle()
            #expect(await pocket.savedBytes() > 0)
            let relaunched = phone.launch()
            #expect(await relaunched.ready())
            #expect(relaunched.place == Data("here".utf8))

            try await pocket.signOut()
            let saved = try phone.keyring.read()
            #expect(saved == nil)
            #expect(await pocket.disk.usage(scope: "one") == 0)
            #expect(phone.settings(of: "one").isEmpty)
            #expect(pocket.pinned.isEmpty && pocket.ledger.records.isEmpty && pocket.recentPulls.isEmpty)
            #expect(pocket.place == nil)
        }
    }

    @Test func anotherPersonStartsAnew() async throws {
        try await exercise(Earlier.login) { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            pocket.pin(secondRepo)
            await phone.api.rename("someone")
            try await pocket.signIn(token: "ghp_c")
            #expect(pocket.account?.name == "someone" && pocket.reading.scope != "one")
            #expect(pocket.pinned.isEmpty)
            #expect(await pocket.disk.usage(scope: "one") == 0)
        }
    }

    @Test func anotherPersonOnlyReplacesWhatIsSavedWhenThatIsWanted() async throws {
        try await exercise(Earlier.login) { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            pocket.pin(repo)
            await phone.api.rename("someone")
            var asked: [String] = []
            await #expect(throws: CancellationError.self) {
                try await pocket.signIn(token: "ghp_c") { profile in
                    asked.append(profile.login)
                    return false
                }
            }
            #expect(asked == ["someone"] && pocket.account?.name == "reader" && pocket.pinned == [repo])
            let saved = try phone.keyring.read()
            #expect(saved == Earlier.login)
        }
    }

    @Test func whatIsNoTokenIsNotSentToGitHub() async throws {
        try await exercise { phone in
            let pocket = phone.launch(HeldService())
            for text in ["", "https://github.com/a/b", "two words", "pass-word!"] {
                await #expect(throws: ReaderError.self) { try await pocket.signIn(token: text) }
            }
        }
    }

    @Test func anEarlierAccountIsCompletedOnce() async throws {
        try await exercise(Earlier.login) { phone in
            let picture = URL(string: "https://example.org/a.png")
            await phone.api.picture(picture)
            let pocket = phone.launch()
            #expect(await pocket.ready())
            #expect(pocket.account?.picture == URL(string: "https://github.com/reader.png"))
            let session = pocket.session
            await pocket.completeAccount()
            #expect(pocket.account?.avatar == picture && pocket.session == session && pocket.renewals == 0)
            let relaunched = phone.launch()
            #expect(await relaunched.ready())
            #expect(relaunched.account?.avatar == picture && relaunched.reading.scope == "one")
        }
    }

    @Test func aTokenThatIsTurnedDownChangesNothing() async throws {
        try await exercise(Earlier.login) { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            await phone.api.reject()
            await #expect(throws: ReaderError.rejected) { try await pocket.signIn(token: "ghp_bad") }
            #expect(pocket.account?.name == "reader" && pocket.reading.scope == "one")
            let saved = try phone.keyring.read()
            #expect(saved == Earlier.login)
        }
    }

    @Test func clearingSavedDataKeepsProjectsReadStateAndPositions() async throws {
        try await exercise(Earlier.login) { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            pocket.pin(repo)
            let reader = ReviewModel(example(1).id, in: pocket)
            try await reader.settle()
            reader.remember(file: "App.swift", line: 1)
            try await pocket.clearSaved()
            #expect(await pocket.savedBytes() == 0)
            #expect(pocket.pinned == [repo] && pocket.ledger.isRead(example(1)) == true)
            #expect(pocket.position(in: example(1).id)?.line == 1)
        }
    }

    @Test func aTokenTellsAWeekAheadThatItEnds() {
        func account(_ days: Double, refresh: String? = nil) -> Account {
            Account(
                Login(
                    name: "a", token: "ghu_a", scope: "s", expires: Date(timeIntervalSinceNow: days * 86_400),
                    refresh: refresh, refreshExpires: refresh.map { _ in Date(timeIntervalSinceNow: 90 * 86_400) }))
        }
        #expect(!account(8).expiresSoon() && account(6).expiresSoon())
        #expect(account(6).kind == .app)
        // One that renews itself lasts as long as what renews it.
        #expect(!account(0.3, refresh: "ghr_a").expiresSoon())
    }
}
