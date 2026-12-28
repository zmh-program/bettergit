import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private struct MockFailure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private let project = Repository(path: "/fixtures/alias", slug: "Example/Repo")
private let other = Repository(path: "/fixtures/repo", slug: "another/repo")

private func sample(
    _ number: Int, head: String = "head", base: String = "base", body: String = "Description",
    state: String = "OPEN", updated: Date = .now, slug: String = "Example/Repo"
) -> PullRequest {
    PullRequest(
        slug: slug, number: number, title: "PR \(number)", author: "author", state: state,
        body: body, draft: false, updated: updated, base: base, head: head, baseBranch: "main", headBranch: "feature",
        additions: 1, deletions: 1, changedFiles: 1, commentCount: 0)
}

@MainActor private final class Probe {
    var values = [PullRequest]()
    var requests = [(PullRequest, InsightLanguage)]()
    var generated = [Int]()
    var stopped = [Int]()
    var fetched = 0
    var held = Set<String>()
    var failing = Set<Int>()
    var offline = false
    var saved = [PullRequest]()
    var interval: Duration = .seconds(120)
    let answer = Insight(summary: "Verified")

    func make(_ store: UserDefaults, file: URL? = nil) -> Library {
        let fixture = Fixture(saved: { [saved] _ in saved }, fetch: { _ in try await self.fetch() })
        return Library(
            backend: fixture, store: store, folders: [],
            autoWarm: .init(interval: interval) {
                _, pull, language, _ in try await self.generate(pull, language)
            }, warmFile: file)
    }

    func fetch() throws -> [PullRequest] {
        fetched += 1
        if offline { throw MockFailure("Offline") }
        return values
    }

    func generate(_ pull: PullRequest, _ language: InsightLanguage) async throws -> WarmSnapshot {
        requests.append((pull, language))
        do {
            while held.contains(pull.head) { try await Task.sleep(for: .milliseconds(3)) }
        } catch {
            stopped.append(pull.number)
            throw error
        }
        if failing.contains(pull.number) { throw MockFailure("Invalid response") }
        generated.append(pull.number)
        return WarmSnapshot(
            slug: pull.slug, number: pull.number, base: pull.base, head: pull.head, language: language,
            cached: false, snapshot: answer)
    }
}

@Test @MainActor func autoWarmRequiresExplicitConsentForAKeptProject() async throws {
    try await withStore { store in
        let probe = Probe()
        let library = probe.make(store)
        let local = Repository(path: "/fixtures/local", slug: nil)
        library.visit(project)
        library.choose([other, local])
        #expect(!library.canAutoWarm(project))
        #expect(!library.canAutoWarm(local))
        #expect(library.canAutoWarm(other))
        library.setAutoWarm(true, for: project)
        library.keep(project)
        #expect(library.canAutoWarm(project))
        #expect(!library.isAutoWarming(project))
        #expect(!library.isAutoWarming(other))
        library.setAutoWarm(true, for: project)
        #expect(library.isAutoWarming(project))
        #expect(!library.isAutoWarming(other))
        library.setAutoWarm(false, for: project)
        #expect(!library.isAutoWarming(project))
    }
}

@Test @MainActor func autoWarmWritesLocalOptInsAndPreservesTiming() async throws {
    try await withStore { store in
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("auto-warm.json")
        let probe = Probe()
        let library = probe.make(store, file: file)
        library.choose([project, other])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!library.isAutoWarming(project))
        library.setAutoWarm(true, for: project)
        #expect(try WarmConfiguration.read(file).projects == ["example/repo"])
        let alternate = probe.make(store, file: file)
        #expect(alternate.isAutoWarming(project))
        #expect(!alternate.isAutoWarming(other))
        let edited = #"{"projects":["EXAMPLE/Repo","example/repo","Another/Repo"],"lookbackDays":12,"pollSeconds":80}"#
        try Data(edited.utf8).write(to: file)
        library.setAutoWarm(false, for: project)
        let saved = try WarmConfiguration.read(file)
        #expect(saved.projects == ["another/repo"])
        #expect(saved.lookbackDays == 12)
        #expect(saved.pollSeconds == 80)
        alternate.reloadWarmConfiguration()
        #expect(!alternate.isAutoWarming(project))
        #expect(alternate.isAutoWarming(other))
        #expect(!probe.make(store).isAutoWarming(other))
        let intact = try Data(contentsOf: file)
        try Data("{".utf8).write(to: file)
        alternate.setAutoWarm(false, for: other)
        try intact.write(to: file)
        alternate.reloadWarmConfiguration()
        #expect(!alternate.isAutoWarming(other))
    }
}

@Test @MainActor func autoWarmLoadsOnlyMatchingOriginsAndStopsOnInvalidSettings() async throws {
    try await withStore { store in
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("auto-warm.json")
        let config = #"{"projects":["example/repo"],"lookbackDays":5}"#
        try Data(config.utf8).write(to: file)
        let probe = Probe()
        probe.values = [sample(1), sample(2, updated: .now.addingTimeInterval(-6 * 86400))]
        probe.held = ["head"]
        let library = probe.make(store, file: file)
        let copy = Repository(path: "/fixtures/copy", slug: project.slug)
        library.choose([project, other, copy])
        #expect(library.isAutoWarming(project))
        #expect(library.isAutoWarming(copy))
        #expect(!library.isAutoWarming(other))
        await library.start()
        defer { library.stopAutoWarm() }
        try await reach { probe.requests.count >= 1 && !library.isRefreshing }
        #expect(probe.requests.map { $0.0.number } == [1])
        let broken = Data(#"{"projects":["example/repo"],"pollSeconds":0}"#.utf8)
        try broken.write(to: file)
        library.refreshIfNeeded()
        try await reach { probe.stopped == [1] }
        library.setAutoWarm(true, for: project)
        #expect(!library.isAutoWarming(project))
        #expect(try Data(contentsOf: file) == broken)
        probe.held.removeAll()
        try Data(config.utf8).write(to: file)
        library.refreshIfNeeded()
        try await reach { probe.generated == [1] }
        try FileManager.default.removeItem(at: file)
        library.refreshIfNeeded()
        #expect(!library.isAutoWarming(project))
        #expect(!library.isAutoWarming(copy))
    }
}

@Test @MainActor func autoWarmKeepsParallelQueuesAndCancellationSeparate() async throws {
    try await withStore { store in
        let probe = Probe()
        probe.values = [sample(1, head: "paused"), sample(1, head: "fresh", slug: "another/repo")]
        probe.held = ["paused", "fresh"]
        let library = probe.make(store)
        library.choose([project, other])
        for repo in [project, other] { library.setAutoWarm(true, for: repo) }
        await library.start()
        defer { library.stopAutoWarm() }
        try await reach { probe.requests.count == 2 }
        #expect(Set(probe.requests.map { $0.0.head }) == ["paused", "fresh"])
        library.setAutoWarm(false, for: project)
        try await reach { probe.stopped.count == 1 }
        #expect(library.autoWarmStatus(project) == "Off")
        #expect(library.autoWarmStatus(other) == "Preparing #1")
        probe.held.remove("fresh")
        try await reach { probe.generated == [1] }
        #expect(probe.requests.count == 2)
    }
}

@Test @MainActor func autoWarmUsesFreshRevisionsOnlyAndSkipsFailureLoops() async throws {
    try await withStore { store in
        let probe = Probe()
        let first = sample(7)
        probe.values = [
            first, sample(8, state: "MERGED"), sample(9, slug: "another/repo"),
            sample(10, updated: Date.now.addingTimeInterval(-91 * 86400)),
        ]
        probe.saved = [sample(11)]
        probe.failing.insert(8)
        let library = probe.make(store)
        library.keep(project)
        library.setAutoWarm(true, for: project)
        await library.start()
        defer { library.remove(project) }
        try await reach { probe.requests.count == 2 && probe.generated == [7] }
        library.offerForWarming([first, sample(7), sample(8, state: "MERGED")], for: project)
        library.offerForWarming([sample(13)], for: other)
        library.offerForWarming([sample(7, head: "reverted")], for: project)
        try await reach { probe.requests.count == 3 }
        library.offerForWarming([first], for: project)
        library.offerForWarming([sample(7, head: "reverted", base: "new")], for: project)
        try await reach { probe.requests.count == 4 }
        library.offerForWarming([sample(7, head: "reverted", base: "new", body: "Changed")], for: project)
        try await reach { probe.requests.count == 5 }
        #expect(probe.requests.map { $0.0.number }.sorted() == [7, 7, 7, 7, 8])
        #expect(probe.requests.last?.0.body == "Changed")
    }
}

@Test @MainActor func autoWarmCancelsSupersededAndRemovedJobs() async throws {
    try await withStore { store in
        let probe = Probe()
        probe.values = [sample(1)]
        probe.held = ["head", "changed"]
        let library = probe.make(store)
        library.keep(project)
        library.setAutoWarm(true, for: project)
        await library.start()
        try await reach { probe.requests.count == 1 && !library.isRefreshing }
        library.offerForWarming([sample(1, head: "changed")], for: project)
        try await reach { probe.requests.count == 2 && probe.stopped.count == 1 }
        library.setAutoWarm(false, for: project)
        try await reach { probe.stopped.count == 2 }
        library.setAutoWarm(true, for: project)
        try await reach { probe.requests.count == 3 }
        library.remove(project)
        try await reach { probe.stopped.count == 3 }
        #expect(probe.generated.isEmpty)
    }
}

@Test @MainActor func autoWarmPollsAfterOfflineAndDeliversOnlyMatchingOpenGuide() async throws {
    try await withStore { store in
        let probe = Probe()
        probe.offline = true
        probe.interval = .milliseconds(45)
        let library = probe.make(store)
        let pr = sample(1)
        library.keep(project)
        library.setAutoWarm(true, for: project)
        await library.start()
        defer { library.remove(project) }
        try await reach { probe.fetched >= 2 }
        #expect(probe.requests.isEmpty)
        let page = try await Page.open(.init(repo: project, kind: .pull(pr, .all)), backend: library.backend)
        let current = try #require(page.guide(in: .simplifiedChinese))
        let japanese = try #require(page.guide(in: .japanese))
        let prior = try await Page.open(
            .init(repo: project, kind: .pull(sample(1, head: "old"), .all)), backend: library.backend)
        let stale = try #require(prior.guide(in: .simplifiedChinese))
        for question in [current, japanese, stale] { library.insights.recall(question) }
        try await reach { library.insights.isUnasked(current.topic) }
        probe.values = [pr]
        probe.offline = false
        try await reach { library.insights.answer(to: current.topic) == probe.answer }
        #expect(library.insights.answer(to: stale.topic) == nil)
        #expect(library.insights.answer(to: japanese.topic) == nil)
        #expect(probe.requests.count == 1)
        library.warmLanguageChanged(.japanese)
        try await reach { library.insights.answer(to: japanese.topic) == probe.answer }
        #expect(probe.requests.count == 2)
        probe.values = [sample(2), pr]
        try await reach { probe.generated.contains(2) }
        #expect(probe.requests.map { $0.1 } == [.simplifiedChinese, .japanese, .japanese])
    }
}

@Test @MainActor func autoWarmHonorsAnUnsavedOptOutUntilTheNextSuccessfulSave() async throws {
    try await withStore { store in
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let file = directory.appendingPathComponent("auto-warm.json")
        let probe = Probe()
        let library = probe.make(store, file: file)
        library.keep(project)
        library.setAutoWarm(true, for: project)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        library.setAutoWarm(false, for: project)
        library.reloadWarmConfiguration()
        #expect(!library.isAutoWarming(project))
        #expect(library.autoWarmStatus(project).contains("session"))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        library.setAutoWarm(true, for: project)
        library.setAutoWarm(false, for: project)
        #expect(!probe.make(store, file: file).isAutoWarming(project))
    }
}

@Test @MainActor func autoWarmStopsTheQueueWhenItsFileIsDeletedInTheBackground() async throws {
    try await withStore { store in
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("auto-warm.json")
        let probe = Probe()
        probe.values = [sample(1), sample(2)]
        probe.held = ["head"]
        let library = probe.make(store, file: file)
        library.keep(project)
        library.setAutoWarm(true, for: project)
        await library.start()
        defer { library.stopAutoWarm() }
        try await reach { probe.requests.count == 1 }
        try FileManager.default.removeItem(at: file)
        try await reach { !library.isAutoWarming(project) && probe.stopped.count == 1 }
        #expect(probe.requests.count == 1)
    }
}

@Test @MainActor func autoWarmDeliversToBothClonesWithoutRestartingOnReorder() async throws {
    try await withStore { store in
        let probe = Probe()
        let pull = sample(1)
        probe.values = [pull]
        probe.held = [pull.head]
        let library = probe.make(store)
        let clone = Repository(path: "/fixtures/second", slug: project.slug)
        library.choose([project, clone])
        library.setAutoWarm(true, for: project)
        await library.start()
        defer { library.stopAutoWarm() }
        try await reach { probe.requests.count == 1 }
        var questions = [Question]()
        for repo in [project, clone] {
            let page = try await Page.open(.init(repo: repo, kind: .pull(pull, .all)), backend: library.backend)
            let question = try #require(page.guide(in: .simplifiedChinese))
            questions.append(question)
            library.insights.recall(question)
        }
        library.move(clone, before: project)
        probe.held.removeAll()
        try await reach { questions.allSatisfy { library.insights.answer(to: $0.topic) == probe.answer } }
        #expect(probe.requests.count == 1)
        #expect(probe.stopped.isEmpty)
    }
}
