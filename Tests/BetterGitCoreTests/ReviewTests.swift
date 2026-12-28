import Foundation
import Testing

@testable import BetterGitCore

@Test func discoveryAndPersistence() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("file", "start")
    try f.commit("Initial")
    let other = f.root.appendingPathComponent("linked")
    try f.git("worktree", "add", "-qb", "linked", other.path)
    let cache = f.root.appendingPathComponent("cache")
    let reader = Reader(root: cache, folder: f.root)
    let repo = try await reader.add(other)
    #expect(repo.slug == "sample/Reader")
    #expect(try await reader.add(f.url) == repo)
    #expect(await reader.discover() == [repo])
    let restarted = Reader(root: cache, folder: cache)
    #expect(await restarted.discover() == [repo])
    #expect(Projects.slug("https://username:secret@github.com/owner/name.git") == "owner/name")
    #expect(Projects.slug("https://github.com.example.org/owner/name") == nil)
}

@Test func incrementalReview() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("one", "a")
    try f.commit("First")
    let root = try f.git("rev-parse", "HEAD")
    try f.put("two", "b")
    try f.commit("Second")
    let prior = try f.git("rev-parse", "HEAD")
    try f.put("three", "c")
    try f.commit("Third")
    let latest = try f.git("rev-parse", "HEAD")
    try f.git("switch", "-qc", "base", root)
    try f.put("base", "d")
    try f.commit("Moved base")
    let base = try f.git("rev-parse", "HEAD")
    let repo = Repository(path: f.url.path, slug: "sample/Reader")
    func pr(_ head: String) -> PullRequest {
        PullRequest(
            slug: "sample/Reader", number: 1, title: "Feature", author: "tester", state: "OPEN", body: "", draft: false,
            updated: Date(), base: base, head: head, baseBranch: "base", headBranch: "main", additions: 2, deletions: 0,
            changedFiles: 2, commentCount: 0)
    }
    let cache = f.root.appendingPathComponent("cache")
    let reader = Reader(root: cache)
    await reader.markReviewed(pr(prior))
    let restarted = Reader(root: cache)
    let from = await restarted.reviewedSHA(pr(latest))
    #expect(from == prior)
    #expect(try await reader.changes(repo, .pull(pr(latest))).base == root)
    #expect(try await reader.changes(repo, .pull(pr(latest), since: from)).changes.map(\.path) == ["three"])
    #expect(try f.git("rev-parse", "HEAD") == base)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_LIVE"] == "1"))
func livePulls() async throws {
    let repo = try await Projects.project(integrationProject())
    let reader = Reader.shared
    let page = try await reader.pulls(repo)
    #expect(page.count == 50)
    #expect(await reader.cachedPulls(repo).count >= 50)
    for (number, count) in [(63, 246), (75, 221), (248, 17)] {
        let pr = try await reader.pull(repo, number: number)
        let set = try await reader.changes(repo, .pull(pr))
        #expect(set.changes.count == count)
        #expect(Stats(set.changes).additions == pr.additions)
        #expect(Stats(set.changes).deletions == pr.deletions)
        print("Live PR", number, "files", set.changes.count, "local", set.directory == repo.path)
        if number == 248 {
            let discussion = try await reader.discussion(pr)
            #expect(discussion.threads.count >= 2)
            #expect(!discussion.incomplete)
            #expect(discussion.threads.contains { $0.outdated && $0.line == nil && $0.originalLine != nil })
            #expect(discussion.threads.contains { !$0.outdated && $0.line == 17 && $0.startLine == 12 })
            #expect(await Reader().cachedDiscussion(pr)?.threads == discussion.threads)
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_LIVE"] == "1"))
func isolatedObjectRecovery() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let source = try integrationProject()
    let repo = try await Repository(path: f.url.path, slug: Projects.project(source).slug)
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let pr = try await reader.pull(repo, number: 248)
    try f.git("fetch", "--no-tags", source.path, pr.base + ":refs/heads/base")
    let original = try f.git("show-ref")
    let set = try await reader.changes(repo, .pull(pr))
    #expect(set.directory != repo.path)
    #expect(set.changes.count == 17)
    let name = try #require(ProcessInfo.processInfo.environment["BETTERGIT_TEST_FILE"])
    let change = try #require(set.changes.first { $0.path.hasSuffix(name) })
    #expect(try await !reader.file(set, change).text.isEmpty)
    let next = Reader(root: f.root.appendingPathComponent("cache"))
    let full = try await next.file(repo, ref: pr.head, path: change.path)
    #expect(!full.text.isEmpty)
    #expect(try await next.paths(repo, ref: pr.head).contains(change.path))
    let series = try await next.commits(repo, ref: set.base + ".." + pr.head)
    #expect(series.first?.sha == pr.head)
    let commit = try await next.changes(repo, .commit(pr.head))
    #expect(commit.head == pr.head)
    let first = try #require(series.last?.sha)
    let span = try await next.changes(repo, .revisions(base: first + "^", head: pr.head, mergeBase: false))
    #expect(span.directory == set.directory)
    #expect(span.head == pr.head)
    #expect(try await next.commits(repo, ref: first + "^.." + pr.head).first?.sha == pr.head)
    #expect(try f.git("show-ref") == original)
    #expect(throws: (any Error).self) { try f.git("cat-file", "-e", pr.head) }
}

@Test func refreshAfterChanges() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let cache = f.root.appendingPathComponent("cache")
    let reader = Reader(root: cache, folder: f.root)
    let project = try #require(await reader.discover().first)
    #expect(project.slug == "sample/Reader")
    try f.git("remote", "set-url", "origin", "https://github.com/sample/Renamed.git")
    let updated = try #require(await Reader(root: cache, folder: f.root).discover().first)
    #expect(updated.slug == "sample/Renamed")
    try f.put("one", "start\n")
    try f.commit("One")
    let base = try f.git("rev-parse", "HEAD")
    try f.put("one", "end\n")
    try f.commit("Two")
    let tip = try f.git("rev-parse", "HEAD")
    let set = try await reader.changes(project, .revisions(base: base, head: tip, mergeBase: false))
    let file = try #require(set.changes.first)
    #expect(try await reader.file(set, file).text == "end\n")
    try f.put("one", "modified\n")
    let working = try await reader.changes(project, .workingTree(f.url.path))
    let dirty = try #require(working.changes.first)
    #expect(try await reader.file(working, dirty).text == "modified\n")
    try f.put("one", "changed again\n")
    #expect(try await reader.file(working, dirty).text == "changed again\n")
    #expect(try await reader.file(set, file).text == "end\n")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_LIVE"] == "1"))
func crossProjectPages() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let reader = Reader(root: root)
    let repos = await reader.discover()
    let mono = try #require(repos.first { $0.name == ProcessInfo.processInfo.environment["BETTERGIT_TEST_PROJECT"] })
    let ios = try #require(repos.first { $0.name == ProcessInfo.processInfo.environment["BETTERGIT_TEST_PEER"] })
    async let recent = reader.pulls(mono)
    async let mobile = reader.pulls(ios, openOnly: true)
    let (first, open) = try await (recent, mobile)
    let second = try await reader.pulls(mono, page: 2)
    #expect(!second.isEmpty)
    #expect(Set(first.map(\.id)).isDisjoint(with: second.map(\.id)))
    #expect(open.allSatisfy { $0.state == "OPEN" && $0.slug == ios.slug })
    #expect(await reader.cachedPulls(mono).count == first.count + second.count)
    #expect(await reader.cachedPulls(ios).count == open.count)
    print("INBOX", first.count, second.count, open.count)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_LIVE"] == "1"))
func simultaneousReaders() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let reader = Reader(root: root)
    let repo = try await Repository(path: "/unused", slug: Projects.project(integrationProject()).slug)
    async let a = reader.pulls(repo, openOnly: true)
    async let b = reader.pulls(repo, openOnly: true)
    let (one, two) = try await (a, b)
    #expect(one == two)
    let pr = try await reader.pull(repo, number: 248)
    async let left = reader.discussion(pr)
    async let right = reader.discussion(pr)
    let (first, second) = try await (left, right)
    #expect(first.threads == second.threads)
}

func integrationProject() throws -> URL {
    let name = try #require(ProcessInfo.processInfo.environment["BETTERGIT_TEST_PROJECT"])
    return FileManager.default.homeDirectoryForCurrentUser.appending(path: "projects").appending(path: name)
}
