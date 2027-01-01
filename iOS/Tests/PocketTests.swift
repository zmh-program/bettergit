import Foundation
import Testing

@testable import PocketCore

private let first = PullID(project: repo, number: 1)

@Suite @MainActor struct ReadingTests {
    @Test func reviewAndSourceSurviveOfflineRelaunch() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let list = ProjectModel(repo, in: pocket)
            await list.refresh()
            #expect(list.pulls.count == 2)
            let reader = ReviewModel(first, in: pocket)
            try await reader.settle()
            let file = try #require(reader.review?.files.first)
            #expect(file.comments.values.first?.first?.body == "Line one")
            #expect(try await reader.source(file.file).lines.prefix(2) == ["alpha", "beta"])
            reader.remember(file: file.id, line: 1)

            await phone.api.configure(fail: true)
            let relaunched = phone.launch()
            let restoredList = ProjectModel(repo, in: relaunched)
            await restoredList.refresh()
            #expect(restoredList.pulls.count == 2)
            let restored = ReviewModel(first, in: relaunched)
            try await restored.settle()
            #expect(restored.review != nil)
            #expect(restored.error == nil)
            #expect(restored.focusPath == "App.swift")
            #expect(restored.focusLine == 1)
            #expect(relaunched.offline)
            _ = try await restored.source(file.file)
            #expect(await phone.api.blobRequests == 1)
        }
    }

    @Test func aReaderThatWasLeftTakesNoLateResponse() async throws {
        try await exercise { phone in
            await phone.api.configure(delay: true)
            let pocket = phone.launch()
            let left = ReviewModel(first, in: pocket)
            left.start()
            try await Task.sleep(for: .milliseconds(25))
            left.stop()
            let next = ReviewModel(example(2, in: secondRepo).id, in: pocket)
            try await next.settle()
            try await Task.sleep(for: .milliseconds(420))
            #expect(next.review?.pull.id == example(2, in: secondRepo).id)
            #expect(left.review == nil && !left.isLoading)
        }
    }

    @Test func twoReadersKeepTheirOwnReview() async throws {
        try await exercise { phone in
            await phone.api.configure(delay: true)
            let pocket = phone.launch()
            let one = ReviewModel(first, in: pocket)
            let other = ReviewModel(example(2, in: secondRepo).id, in: pocket)
            one.start()
            other.start()
            try await until { !one.isLoading && !other.isLoading }
            #expect(one.review?.pull.id == first)
            #expect(other.review?.pull.id.project == secondRepo)
        }
    }

    @Test func changesInvalidateProgressAndOldFileHandles() async throws {
        try await exercise { phone in
            let reader = ReviewModel(first, in: phone.launch())
            try await reader.settle()
            let old = try #require(reader.review?.files.first?.file)
            reader.remember(file: old.path, line: 1)
            await phone.api.configure("b")
            await reader.refresh()
            #expect(reader.review?.pull.head == "b")
            #expect(reader.review?.files.first?.file.sha == "b")
            #expect(reader.focusLine == nil)
            await #expect(throws: ReaderError.changed) { _ = try await reader.source(old) }
        }
    }

    @Test func cachedDataStaysDuringRefreshAndDriftNeverPersists() async throws {
        try await exercise { phone in
            let reader = ReviewModel(first, in: phone.launch())
            try await reader.settle()
            await phone.api.configure("changed", delay: true)
            let refresh = Task { await reader.refresh() }
            try await Task.sleep(for: .milliseconds(80))
            #expect(reader.review?.pull.head == "a")
            await refresh.value
            #expect(reader.review?.pull.head == "changed")
            await phone.api.configure("next", drift: true)
            await reader.refresh()
            #expect(reader.review?.pull.head == "changed")
            #expect(reader.error != nil)
        }
    }

    @Test func aSlowDiscussionDoesNotHoldBackTheCode() async throws {
        try await exercise { phone in
            await phone.api.delayComments()
            let reader = ReviewModel(first, in: phone.launch())
            reader.start()
            try await until { reader.review != nil }
            #expect(reader.isLoading)
            #expect(reader.review?.files.first?.comments.isEmpty == true)
            try await until { !reader.isLoading }
            #expect(reader.review?.files.first?.comments.count == 1)
        }
    }

    @Test func reopeningAnUnchangedReviewMakesOneFreshnessRequest() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let reader = ReviewModel(first, in: pocket)
            try await reader.settle()
            let count = await phone.api.requests
            reader.stop()
            let again = ReviewModel(first, in: pocket)
            try await again.settle()
            #expect(again.review != nil)
            #expect(await phone.api.requests == count + 1)
            #expect(await phone.api.commentRequests == 1)
            await again.refresh()
            #expect(await phone.api.commentRequests == 2)
        }
    }

    @Test func olderLinkedReviewsCanBeFoundOfflineWithoutPastingTheLinkAgain() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let list = ProjectModel(repo, in: pocket)
            await list.refresh()
            #expect(list.pulls.map(\.id.number) == [1, 2])
            try await ReviewModel(PullID(project: repo, number: 150), in: pocket).settle()

            await phone.api.configure(fail: true)
            let relaunched = phone.launch()
            let offline = ProjectModel(repo, in: relaunched)
            await offline.refresh()
            #expect(offline.pulls.map(\.id.number) == [150, 1, 2])
            let saved = ReviewModel(try #require(offline.pulls.first).id, in: relaunched)
            try await saved.settle()
            #expect(saved.review?.pull.id.number == 150)
            await phone.api.configure()
            await offline.refresh()
            #expect(offline.pulls.map(\.id.number) == [1, 2])
        }
    }

    @Test func visibleCodeSurvivesLeavingBeforeTheDiscussionHasArrived() async throws {
        try await exercise { phone in
            await phone.api.delayComments()
            let reader = ReviewModel(first, in: phone.launch())
            reader.start()
            try await until { reader.review != nil }
            #expect(reader.isLoading)
            reader.stop()
            await phone.api.configure(fail: true)
            let relaunched = phone.launch()
            let restored = ReviewModel(first, in: relaunched)
            try await restored.settle()
            let partial = try #require(restored.review)
            #expect(partial.files.count == 1)
            #expect(partial.warnings.count == 1)
            #expect(relaunched.offline)
            await phone.api.configure()
            await restored.refresh()
            #expect(restored.review?.warnings.isEmpty == true)
            #expect(restored.review?.files.first?.comments.count == 1)
        }
    }

    @Test func aLockedKeychainAsksNothingAsAGuest() async throws {
        try await exercise { phone in
            phone.keyring.setLocked(true)
            let pocket = phone.launch()
            let list = ProjectModel(repo, in: pocket)
            await list.refresh()
            #expect(list.error == "Locked")
            #expect(await phone.api.listRequests.isEmpty)
            phone.keyring.setLocked(false)
            await list.refresh()
            #expect(list.pulls.count == 2 && list.error == nil)
        }
    }
}

@Suite @MainActor struct ProjectTests {
    @Test func aProjectIsThereAtOnceWhenItIsOpenedAgain() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            await ProjectModel(repo, in: pocket).refresh()
            #expect(ProjectModel(repo, in: pocket).pulls.count == 2)

            pocket.pin(repo)
            await phone.api.configure(fail: true)
            let relaunched = phone.launch()
            try await until { relaunched.list(Reading.listKey(repo)) != nil }
            #expect(ProjectModel(repo, in: relaunched).pulls.count == 2)
        }
    }

    @Test func aListThatWasReadFurtherStaysAsLongWhenItIsRefreshed() async throws {
        try await exercise { phone in
            let pages = PagedService()
            let model = ProjectModel(repo, in: phone.launch(pages))
            await model.refresh()
            #expect(model.pulls.map(\.id.number) == [9, 8, 7] && model.canLoadMore)
            model.loadMore()
            try await until { !model.isLoading }
            #expect(model.pulls.map(\.id.number) == [9, 8, 7, 6, 5, 4])
            await pages.update(5)
            await model.refresh()
            #expect(model.pulls.map(\.id.number) == [5, 9, 8, 7, 6, 4])
            model.loadMore()
            try await until { !model.isLoading }
            #expect(model.pulls.map(\.id.number) == [5, 9, 8, 7, 6, 4, 3, 2, 1] && !model.canLoadMore)
            // So much is new that the two no longer meet, so the list begins again.
            for number in 11...13 { await pages.update(number) }
            model.show(.open)
            model.show(.all)
            await model.refresh()
            #expect(model.pulls.map(\.id.number) == [13, 12, 11] && model.canLoadMore)
        }
    }

    @Test func aFilterIsRememberedAndNeverBlanksTheList() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let model = ProjectModel(repo, in: pocket)
            await model.refresh()
            model.show(.merged)
            #expect(model.pulls.map(\.id.number) == [2])
            await model.refresh()
            #expect(model.pulls.map(\.id.number) == [2])
            let relaunched = phone.launch()
            #expect(await relaunched.ready())
            #expect(ProjectModel(repo, in: relaunched).filter == .merged)
            #expect(ProjectModel(secondRepo, in: relaunched).filter == .all)
        }
    }

    @Test func aListShowsWhatWasLearnedSinceItCame() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let (list, inbox) = (ProjectModel(repo, in: pocket), InboxModel(pocket))
            pocket.pin(repo)
            await phone.api.answer(Feed(requested: [], authored: [], projects: [example(3), example(1)]))
            await inbox.refresh()
            list.show(.open)
            try await until { !list.isLoading }
            #expect(list.pulls.map(\.id.number) == [1])

            // It was merged while it was read. No row moves for it, and it no longer belongs to the open ones.
            pocket.noteOpened(example(1, state: .merged, updated: 2_000_000))
            #expect(inbox.sections.first?.pulls.map(\.id.number) == [3, 1])
            #expect(inbox.sections.first?.pulls.map(\.state) == [.open, .merged])
            #expect(list.pulls.isEmpty)
            list.show(.all)
            #expect(list.pulls.map(\.state) == [.merged])
        }
    }

    @Test func pinnedProjectsKeepTheOrderTheyAreGiven() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            #expect(await pocket.ready())
            let names = ["a/one", "a/two", "a/three", "a/four"]
            for name in names { pocket.pin(Project(name)!) }
            pocket.pin(Project("A/One")!)
            pocket.movePinned(from: [0], to: 3)
            #expect(pocket.pinned.map(\.name) == ["two", "three", "one", "four"])
            pocket.movePinned(from: [3], to: 0)
            pocket.unpin(Project("a/three")!)
            let relaunched = phone.launch()
            #expect(await relaunched.ready())
            #expect(relaunched.pinned.map(\.name) == ["four", "two", "one"])
        }
    }

    @Test func openedProjectsComeBackLastFirst() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            for project in [repo, secondRepo, repo] { await ProjectModel(project, in: pocket).refresh() }
            #expect(pocket.visited == [repo, secondRepo])
            pocket.forget(repo)
            let relaunched = phone.launch()
            #expect(await relaunched.ready())
            #expect(relaunched.visited == [secondRepo])
        }
    }
}

// What was opened is known to this phone alone. No list of GitHub brings back what is lost of it.
@Suite @MainActor struct HistoryTests {
    private func numbers(_ pulls: [Pull]?) -> [Int] { (pulls ?? []).map(\.id.number) }

    private func saved(on phone: Phone) async -> [Int] {
        numbers(
            await DiskStore(root: phone.root).load([Pull].self, key: Reading.openedKey, scope: Pocket.guest))
    }

    // What is shown and what the next start finds are the same.
    private func settle(_ pocket: Pocket, on phone: Phone, as expected: [Int]) async throws {
        let limit = ContinuousClock.now + .seconds(3)
        while .now < limit {
            if numbers(pocket.recentPulls) == expected, await saved(on: phone) == expected { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        // Nothing that is still on its way changes it.
        try await Task.sleep(for: .milliseconds(30))
        #expect(numbers(pocket.recentPulls) == expected)
        #expect(await saved(on: phone) == expected)
    }

    @Test(arguments: [false, true])
    func aStartInsideAReaderKeepsWhatWasOpenedBefore(isOffline: Bool) async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            for project in [repo, secondRepo] { await ProjectModel(project, in: pocket).refresh() }
            for number in [3, 2, 1] { try await ReviewModel(example(number).id, in: pocket).settle() }
            try await settle(pocket, on: phone, as: [1, 2, 3])

            await phone.api.configure(fail: isOffline)
            for _ in 1...3 {
                let relaunched = phone.launch()
                let reader = ReviewModel(example(1).id, in: relaunched)
                try await reader.settle()
                #expect(reader.review != nil && reader.error == nil)
                try await settle(relaunched, on: phone, as: [1, 2, 3])
            }
        }
    }

    @Test func oneThatIsOpenedBeforeTheOthersWereReadComesFirst() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            for project in [repo, secondRepo] { await ProjectModel(project, in: pocket).refresh() }
            for number in [3, 2, 1] { pocket.noteOpened(example(number)) }
            try await settle(pocket, on: phone, as: [1, 2, 3])

            for (number, expected) in [(1, [1, 2, 3]), (3, [3, 1, 2]), (4, [4, 3, 1, 2])] {
                let relaunched = phone.launch()
                #expect(await relaunched.ready())
                relaunched.noteOpened(example(number))
                try await settle(relaunched, on: phone, as: expected)
            }
        }
    }

    // An earlier version kept what was read with each project, and no list of its own.
    @Test func theFirstStartOfAnUpgradeKeepsThemAsWell() async throws {
        try await exercise { phone in
            phone.defaults.set([repo.slug, secondRepo.slug], forKey: "library.\(Pocket.guest)")
            let disk = DiskStore(root: phone.root)
            var positions: [String: Pocket.Position] = [:]
            for (pull, date) in [(example(7), 800_000_300), (example(8, in: secondRepo), 800_000_200)] {
                let edition = Edition(
                    pull: pull, changes: Batch(items: [], warnings: []), comments: Batch(items: [], warnings: []))
                try await disk.saveReview(edition, scope: Pocket.guest)
                positions[pull.id.id] = Pocket.Position(
                    revision: pull.revision, file: "App.swift", line: 1,
                    saved: Date(timeIntervalSinceReferenceDate: TimeInterval(date)))
            }
            phone.defaults.set(try JSONEncoder().encode(positions), forKey: "positions.\(Pocket.guest)")
            let pocket = phone.launch()
            #expect(await pocket.ready())
            pocket.noteOpened(example(1))
            try await settle(pocket, on: phone, as: [1, 7, 8])
        }
    }

    @Test func whatIsClearedBeforeItWasReadStaysCleared() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            try await ReviewModel(example(1).id, in: pocket).settle()
            try await settle(pocket, on: phone, as: [1])

            let relaunched = phone.launch()
            #expect(await relaunched.ready())
            relaunched.noteOpened(example(2))
            try await relaunched.clearSaved()
            try await settle(relaunched, on: phone, as: [])
            relaunched.noteOpened(example(3))
            try await settle(relaunched, on: phone, as: [3])
        }
    }
}

@Suite @MainActor struct SearchTests {
    @Test func onlyTheLastTextIsAskedForAndLocalMatchesComeFirst() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            await ProjectModel(repo, in: pocket).refresh()
            let search = SearchModel(
                .everything, in: pocket, library: RepositoriesModel(pocket), delay: .milliseconds(30))
            for text in ["s", "sa", "sam", "samp"] { search.text = text }
            #expect(search.repositories.map(\.project) == [repo])
            #expect(search.pulls.count == 2)
            try await until { !search.isSearching }
            #expect(await phone.api.searches == ["samp"])
            #expect(search.repositories.map(\.project.slug) == ["sample/project", "found/samp"])
            search.text = "samp zz"
            #expect(search.repositories.isEmpty && search.pulls.isEmpty)
            search.stop()
        }
    }

    @Test func whatWasFoundKeepsItsPlaceWhenItIsOpened() async throws {
        try await exercise { phone in
            let forge = Forge(isGuest: true)
            for number in 1...4 { await forge.put(example(number), [note("a")]) }
            let pocket = phone.launch(forge)
            let search = SearchModel(.everything, in: pocket, library: RepositoriesModel(pocket), delay: .zero)
            search.text = "change"
            try await until { !search.isSearching }
            #expect(search.pulls.map(\.id.number) == [4, 3, 2, 1] && pocket.knownPulls.isEmpty)
            try await ReviewModel(example(2).id, in: pocket).settle()
            #expect(search.pulls.map(\.id.number) == [4, 3, 2, 1])
            #expect(search.pulls.map(\.commentCount) == [nil, nil, 1, nil])
        }
    }

    @Test func insideAProjectOnlyItsOwnAreFound() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            await ProjectModel(repo, in: pocket).refresh()
            await ProjectModel(secondRepo, in: pocket).refresh()
            let search = SearchModel(.project(repo), in: pocket, library: RepositoriesModel(pocket), delay: .zero)
            search.text = "change"
            #expect(search.pulls.map(\.id.project) == [repo, repo] && search.repositories.isEmpty)
            try await until { !search.isSearching }
            #expect(await phone.api.searches == ["sample/project: change"])
            #expect(search.pulls.map(\.id.number).sorted() == [1, 2, 150])
            search.text = "#2"
            #expect(search.link?.pull == PullID(project: repo, number: 2) && !search.isSearching)
            #expect(search.pulls.map(\.id.number) == [2])
        }
    }

    @Test func anAddressLeadsThereWithoutASearch() async throws {
        try await exercise { phone in
            let pocket = phone.launch()
            let search = SearchModel(.everything, in: pocket, library: RepositoriesModel(pocket), delay: .zero)
            search.text = "https://github.com/sample/project/pull/12"
            #expect(search.link?.pull?.number == 12)
            #expect(!search.isSearching)
            search.text = "sample/project#3"
            #expect(search.link?.pull?.number == 3 && !search.isSearching)
            search.text = "sample/project"
            #expect(search.link?.project == repo && search.link?.pull == nil)
            try await until { !search.isSearching }
            #expect(await phone.api.searches == ["sample/project"])
        }
    }
}
