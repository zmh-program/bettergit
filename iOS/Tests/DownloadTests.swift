import Foundation
import Testing

@testable import PocketCore

// Notes what is asked for and how much of it at once.
private actor Shelf: Service {
    private(set) var asked: [Int] = []
    private(set) var peak = 0
    private var running = 0
    private var isPaired = false
    private var isShut = false
    private var updated: TimeInterval = 1_000_000
    private var feed = Feed(requested: [], authored: [])
    private var isOffline = false

    func fill(_ count: Int) { feed = Feed(requested: (1...count).map { example($0) }, authored: []) }
    // Nothing arrives until it is opened. The first of a pair waits for another. Both hold on a busy Mac as well.
    func shut() { isShut = true }
    func open() { isShut = false }
    func pair() { isPaired = true }
    func disconnect() { isOffline = true }
    func change(_ number: Int) {
        updated = 2_000_000
        feed.requested = feed.requested?.map { $0.id.number == number ? example(number, updated: updated) : $0 }
    }

    func viewer() async throws -> String { "reader" }
    func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed { feed }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] { [] }
    func pull(_ id: PullID) async throws -> Pull {
        asked.append(id.number)
        if isOffline { throw ReaderError.offline }
        return example(id.number, in: id.project, updated: updated)
    }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> {
        running += 1
        peak = max(peak, running)
        defer { running -= 1 }
        let limit = ContinuousClock.now + patience
        while isShut || isPaired && peak < 2 && .now < limit { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(4))
        let file = ChangedFile(
            path: "App.swift", previousPath: nil, sha: "a", status: .modified, additions: 1, deletions: 0,
            patch: "@@ -0,0 +1 @@\n+let id = \(id.number)")
        return Batch(items: [file], warnings: [], head: "a")
    }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> {
        Batch(items: [note("c")], warnings: [], head: "a")
    }
    func blob(_ project: Project, sha: String) async throws -> Data { Data() }
}

@Suite @MainActor struct DownloadTests {
    private static let login = #"{"name":"reader","token":"ghp_a","scope":"one"}"#

    private func saved(_ pocket: Pocket, _ numbers: ClosedRange<Int>) async -> [Int] {
        var found: [Int] = []
        for number in numbers where await pocket.reading.cached(example(number).id) != nil { found.append(number) }
        return found
    }

    @Test func tenUnreadOnesAreSavedTwoAtATime() async throws {
        try await exercise(Self.login) { phone in
            let shelf = Shelf()
            await shelf.fill(14)
            await shelf.pair()
            let pocket = phone.launch(shelf)
            #expect(await pocket.ready())
            pocket.ledger.markRead([example(2)])
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            try await until { pocket.downloads.isIdle }
            #expect(await saved(pocket, 1...14) == [1, 3, 4, 5, 6, 7, 8, 9, 10, 11])
            #expect(await shelf.peak == 2)
            // It was not opened, so nothing says that it was read.
            #expect(inbox.unread.count == 13 && pocket.recentPulls.isEmpty)

            // The next time goes on with the rest and leaves alone what is there.
            await inbox.refresh()
            try await until { pocket.downloads.isIdle }
            #expect(await saved(pocket, 1...14) == [1] + Array(3...14))
            await inbox.refresh()
            try await until { pocket.downloads.isIdle }
            #expect(await shelf.asked.count == 13)

            // A later launch finds them on the disk, and only what changed is loaded again.
            await shelf.change(5)
            let relaunched = phone.launch(shelf)
            await InboxModel(relaunched).refresh()
            try await until { relaunched.downloads.isIdle }
            #expect(await shelf.asked.suffix(from: 13).allSatisfy { $0 == 5 })
            #expect(
                await relaunched.reading.cached(example(5).id)?.pull.updated == example(5, updated: 2_000_000).updated)
        }
    }

    @Test func whatWasClearedIsSavedAgainWithTheNextList() async throws {
        try await exercise(Self.login) { phone in
            let shelf = Shelf()
            await shelf.fill(2)
            let pocket = phone.launch(shelf)
            #expect(await pocket.ready())
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            try await until { pocket.downloads.isIdle }
            try await pocket.clearSaved()
            #expect(await saved(pocket, 1...2).isEmpty)
            await inbox.refresh()
            try await until { pocket.downloads.isIdle }
            #expect(await saved(pocket, 1...2) == [1, 2])
        }
    }

    @Test func aReaderGoesFirst() async throws {
        try await exercise(Self.login) { phone in
            let shelf = Shelf()
            await shelf.fill(4)
            await shelf.shut()
            let pocket = phone.launch(shelf)
            #expect(await pocket.ready())
            await InboxModel(pocket).refresh()
            while await shelf.asked.count < 2 { try await Task.sleep(for: .milliseconds(2)) }

            let reader = ReviewModel(example(9).id, in: pocket)
            reader.start()
            // They would go on as soon as it has ended, which is before anybody could look.
            pocket.downloads.hold()
            await shelf.open()
            try await until { reader.review != nil && !reader.isLoading }
            // What had begun was dropped for it, and nothing else was asked for.
            #expect(Set(await shelf.asked) == [1, 2, 9])
            #expect(await saved(pocket, 1...4).isEmpty)
            pocket.downloads.release()
            try await until { pocket.downloads.isIdle }
            #expect(await saved(pocket, 1...4) == [1, 2, 3, 4])
        }
    }

    @Test func aReaderThatIsLeftLetsThemGoOn() async throws {
        try await exercise(Self.login) { phone in
            let shelf = Shelf()
            await shelf.fill(2)
            await shelf.shut()
            let pocket = phone.launch(shelf)
            #expect(await pocket.ready())
            let readers = [ReviewModel(example(8).id, in: pocket), ReviewModel(example(9).id, in: pocket)]
            for reader in readers { reader.start() }
            await InboxModel(pocket).refresh()
            #expect(!pocket.downloads.isIdle)
            for reader in readers { reader.stop() }
            await shelf.open()
            try await until { pocket.downloads.isIdle }
            #expect(await saved(pocket, 1...2) == [1, 2])
        }
    }

    @Test func nothingIsSavedWhereItIsNotWanted() async throws {
        for prepare in [
            { (pocket: Pocket) in pocket.downloadsInbox = false }, { $0.reach(true, isConstrained: true) },
        ] {
            try await exercise(Self.login) { phone in
                let shelf = Shelf()
                await shelf.fill(3)
                let pocket = phone.launch(shelf)
                #expect(await pocket.ready())
                prepare(pocket)
                let inbox = InboxModel(pocket)
                await inbox.refresh()
                #expect(inbox.unread.count == 3 && pocket.downloads.isIdle)
                #expect(await shelf.asked.isEmpty)
                #expect(phone.launch(shelf).downloadsInbox == pocket.downloadsInbox)
            }
        }
        // A guest gets by with few requests, and they are for what is opened.
        try await exercise { phone in
            let shelf = Shelf()
            await shelf.fill(3)
            let pocket = phone.launch(shelf)
            #expect(await pocket.ready())
            pocket.pin(repo)
            await InboxModel(pocket).refresh()
            #expect(pocket.downloads.isIdle)
            #expect(await shelf.asked.isEmpty)
        }
    }

    @Test func theyEndWithTheConnectionAndTheAccount() async throws {
        try await exercise(Self.login) { phone in
            let shelf = Shelf()
            await shelf.fill(8)
            await shelf.disconnect()
            let pocket = phone.launch(shelf)
            #expect(await pocket.ready())
            let inbox = InboxModel(pocket)
            await inbox.refresh()
            try await until { pocket.downloads.isIdle }
            #expect(await shelf.asked.count <= 2)
        }
        try await exercise(Self.login) { phone in
            let shelf = Shelf()
            await shelf.fill(8)
            await shelf.shut()
            let pocket = phone.launch(shelf)
            #expect(await pocket.ready())
            await InboxModel(pocket).refresh()
            while await shelf.asked.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
            try await pocket.signOut()
            #expect(pocket.downloads.isIdle)
            await shelf.open()
            try await Task.sleep(for: .milliseconds(60))
            #expect(await shelf.asked.count == 2)
            #expect(await pocket.disk.usage(scope: "one") == 0)
            #expect(await pocket.disk.usage(scope: Pocket.guest) == 0)
        }
    }
}
