import Foundation
import Testing

@testable import PocketCore

private let repo = Project("sample/project")!
private let secondRepo = Project("sample/other")!

private func example(_ number: Int, in project: Project = repo, rev: String = "a") -> Pull {
    Pull(
        id: PullID(project: project, number: number), title: "Change \(number)", body: "", author: "dev",
        avatar: nil, state: .open, updated: Date(timeIntervalSince1970: 1_000_000), base: "base", head: rev,
        baseBranch: "main", headBranch: "change", additions: 1, deletions: 0, fileCount: 1, commentCount: 1)
}

private actor LocalService: Service {
    var revision = "a"
    var requests = 0
    var commentRequests = 0
    var slowComments = false
    func delayComments() { slowComments = true }
    var blobRequests = 0
    var fail = false
    var delayed = false
    var drift = false
    var lag: Duration = .milliseconds(10)

    func configure(_ rev: String = "a", fail: Bool = false, delay: Bool = false, drift: Bool = false) {
        revision = rev
        self.fail = fail
        self.delayed = delay
        self.drift = drift
    }
    func viewer() async throws -> String { "reader" }
    func pulls(_ project: Project, page: Int) async throws -> [Pull] {
        if fail { throw ReaderError.offline }
        return [example(1, in: project, rev: revision), example(2, in: project, rev: revision)]
    }
    func pull(_ id: PullID) async throws -> Pull {
        requests += 1
        if fail { throw ReaderError.offline }
        let old = example(id.number, in: id.project, rev: revision)
        if delayed && id.number == 1 {
            try? await Task.sleep(for: .milliseconds(360))
        } else {
            try await Task.sleep(for: lag)
        }
        return old
    }
    func files(_ id: PullID) async throws -> Batch<ChangedFile> {
        if fail { throw ReaderError.offline }
        let sha = revision
        if drift { revision += "x" }
        return Batch(
            items: [
                ChangedFile(
                    path: "App.swift", previousPath: nil, sha: sha, status: .modified, additions: 1,
                    deletions: 0, patch: "@@ -0,0 +1 @@\n+let id = \(id.number)")
            ], warnings: [])
    }
    func comments(_ id: PullID) async throws -> Batch<ReviewComment> {
        commentRequests += 1
        if slowComments { try await Task.sleep(for: .milliseconds(330)) }
        return Batch(
            items: [
                ReviewComment(
                    id: "c", author: "dev", avatar: nil,
                    date: .distantPast, body: "Line one", path: "App.swift", line: 1,
                    startLine: nil, isLeft: false, replyTo: nil, outdated: false, url: nil)
            ], warnings: [])
    }
    func blob(_ project: Project, sha: String) async throws -> Data {
        blobRequests += 1
        if fail { throw ReaderError.offline }
        return Data("alpha\r\nbeta\r\n".utf8)
    }
}

@MainActor private func until(_ predicate: () -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(3)
    while !predicate() && .now < limit { try await Task.sleep(for: .milliseconds(5)) }
    try #require(predicate())
}

@MainActor private func exercise(_ run: (Pocket, LocalService, @MainActor () -> Pocket) async throws -> Void)
    async throws
{
    let id = UUID().uuidString
    let directory = FileManager.default.temporaryDirectory.appending(path: id)
    let preferences = UserDefaults(suiteName: id)!
    let api = LocalService()
    defer {
        try? FileManager.default.removeItem(at: directory)
        preferences.removePersistentDomain(forName: id)
    }
    func make() -> Pocket {
        let store = Pocket(service: api, disk: DiskStore(root: directory), defaults: preferences)
        store.start()
        return store
    }
    try await run(make(), api, make)
}

@Test @MainActor func reviewAndSourceSurviveOfflineRelaunch() async throws {
    try await exercise { reader, api, reopen in
        try reader.open("sample/project")
        try await until { reader.pulls.count == 2 }
        reader.show(example(1))
        try await until { reader.review != nil && !reader.isLoadingReview }
        let file = try #require(reader.review?.files.first)
        #expect(file.comments.values.first?.first?.body == "Line one")
        #expect(try await reader.source(file.file).lines.prefix(2) == ["alpha", "beta"])
        reader.remember(file: file.id, line: 1)
        await api.configure(fail: true)
        let restored = reopen()
        try await until { restored.pulls.count == 2 }
        try restored.open("https://github.com/sample/project/pull/1/files")
        try await until { restored.review != nil && !restored.isLoadingReview }
        #expect(restored.focusPath == "App.swift")
        #expect(restored.focusLine == 1)
        #expect(restored.offline)
        _ = try await restored.source(file.file)
        #expect(await api.blobRequests == 1)
    }
}

@Test @MainActor func staleResponsesCannotChangeTheNewSelection() async throws {
    try await exercise { reader, api, _ in
        await api.configure(delay: true)
        try reader.open("sample/project#1")
        try await Task.sleep(for: .milliseconds(25))
        try reader.open("sample/other#2")
        try await until { reader.review?.pull.id == example(2, in: secondRepo).id }
        try await Task.sleep(for: .milliseconds(420))
        #expect(reader.review?.pull.id.project == secondRepo)
        #expect(reader.selected == secondRepo)
        reader.closeReview()
        #expect(reader.active == nil && reader.review == nil)
    }
}

@Test @MainActor func changesInvalidateProgressAndOldFileHandles() async throws {
    try await exercise { reader, api, _ in
        try reader.open("sample/project#1")
        try await until { reader.review != nil && !reader.isLoadingReview }
        let old = try #require(reader.review?.files.first?.file)
        reader.remember(file: old.path, line: 1)
        await api.configure("b")
        await reader.refreshReview()
        #expect(reader.review?.pull.head == "b")
        #expect(reader.review?.files.first?.file.sha == "b")
        #expect(reader.focusLine == nil)
        do {
            _ = try await reader.source(old)
            Issue.record("A stale file should not be fetched")
        } catch {}
    }
}

@Test @MainActor func cachedDataStaysDuringRefreshAndDriftNeverPersists() async throws {
    try await exercise { reader, api, _ in
        try reader.open("sample/project#1")
        try await until { reader.review != nil && !reader.isLoadingReview }
        await api.configure("changed", delay: true)
        let refresh = Task { await reader.refreshReview() }
        try await Task.sleep(for: .milliseconds(80))
        #expect(reader.review?.pull.head == "a")
        await refresh.value
        #expect(reader.review?.pull.head == "changed")
        await api.configure("next", drift: true)
        await reader.refreshReview()
        #expect(reader.review?.pull.head == "changed")
        #expect(reader.reviewError != nil)
    }
}

@Test @MainActor func aSlowDiscussionDoesNotHoldBackTheCode() async throws {
    try await exercise { reader, api, _ in
        await api.delayComments()
        try reader.open("sample/project#1")
        try await until { reader.review != nil }
        #expect(reader.isLoadingReview)
        #expect(reader.review?.files.first?.comments.isEmpty == true)
        try await until { !reader.isLoadingReview }
        #expect(reader.review?.files.first?.comments.count == 1)
    }
}

@Test @MainActor func reopeningAnUnchangedReviewMakesOneFreshnessRequest() async throws {
    try await exercise { reader, api, _ in
        try reader.open("sample/project#1")
        try await until { reader.review != nil && !reader.isLoadingReview }
        let count = await api.requests
        reader.closeReview()
        try reader.open("sample/project#1")
        try await until { reader.review != nil && !reader.isLoadingReview }
        #expect(await api.requests == count + 1)
        #expect(await api.commentRequests == 1)
        await reader.refreshReview()
        #expect(await api.commentRequests == 2)
    }
}

@Test @MainActor func olderLinkedReviewsCanBeFoundOfflineWithoutPastingTheLinkAgain() async throws {
    try await exercise { reader, api, reopen in
        try reader.open("sample/project#150")
        try await until { reader.review != nil && !reader.isLoadingReview && !reader.isLoadingList }
        #expect(reader.pulls.map(\.id.number) == [1, 2])
        await api.configure(fail: true)
        let offline = reopen()
        try await until { !offline.isLoadingList }
        #expect(offline.pulls.map(\.id.number) == [150, 1, 2])
        let saved = try #require(offline.pulls.first)
        offline.show(saved)
        try await until { !offline.isLoadingReview }
        #expect(offline.review?.pull.id.number == 150)
        await api.configure()
        await offline.refreshList()
        #expect(offline.pulls.map(\.id.number) == [1, 2])
    }
}

@Test @MainActor func visibleCodeSurvivesLeavingBeforeTheDiscussionHasArrived() async throws {
    try await exercise { reader, api, reopen in
        await api.delayComments()
        try reader.open("sample/project#1")
        try await until { reader.review != nil }
        #expect(reader.isLoadingReview)
        reader.closeReview()
        await api.configure(fail: true)
        let restored = reopen()
        try restored.open("sample/project#1")
        try await until { !restored.isLoadingReview }
        let partial = try #require(restored.review)
        #expect(partial.files.count == 1)
        #expect(partial.warnings.count == 1)
        #expect(restored.offline)
        await api.configure()
        await restored.refreshReview()
        #expect(restored.review?.warnings.isEmpty == true)
        #expect(restored.review?.files.first?.comments.count == 1)
    }
}
