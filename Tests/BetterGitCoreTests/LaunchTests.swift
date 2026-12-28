import Foundation
import Testing

@testable import BetterGitCore

@Suite struct LaunchTests {
    @Test func selectedDirectoryIsTransient() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let reader = Reader(
            root: f.root.appendingPathComponent("cache"), folder: f.root.appendingPathComponent("empty"))
        #expect(try await reader.discover(in: f.root).map(\.path) == [f.git("rev-parse", "--show-toplevel")])
        #expect(await reader.discover(in: f.url).count == 1)
        #expect(await reader.discover().isEmpty)
    }

    @Test func parseSelections() throws {
        let cwd = URL(fileURLWithPath: "/tmp")
        #expect(try ReaderCommand(["pr", "9", "8", "9"], cwd: cwd).target == .pulls([9, 8]))
        #expect(try ReaderCommand(["pr", "9", "--commit", "deadbeef"], cwd: cwd).target == .pullCommit(9, "deadbeef"))
        #expect(try ReaderCommand(["commit", "main", "HEAD"], cwd: cwd).target == .commits(["main", "HEAD"]))
        for arguments in [
            ["pr"], ["pr", "0"], ["pr", "a"], ["commit"], ["commit", "--all"], ["pr", "1", "2", "--commit", "abcd"],
            ["pr", "1", "--commit", "main"], ["file"], ["file", "f", "--ref"], ["-C"], ["open", "x", "y"],
        ] {
            #expect(throws: ReaderError.self) { try ReaderCommand(arguments, cwd: cwd) }
        }
    }

    @Test func resolvesAgainstWorkingDirectory() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.put("dir/A B", "one")
        try f.commit("one")
        try f.put("dir/A B", "two")
        try f.commit("two")
        let reader = Reader(root: f.root.appendingPathComponent("state"))
        let sub = f.url.appendingPathComponent("dir")
        let request = try await reader.resolve(ReaderCommand(["file", "A B", "--ref", "HEAD~1"], cwd: sub))
        guard case .file(let path, let ref) = request.target else { throw ReaderError("Missing file") }
        #expect(path == "dir/A B")
        #expect(try ref == f.git("rev-parse", "HEAD~1"))
        let selection = try await reader.resolve(
            ReaderCommand(["-C", "a repo", "commit", "HEAD", "main", "HEAD~"], cwd: f.root))
        guard case .commits(let list) = selection.target else { throw ReaderError("Missing commits") }
        #expect(list.map(\.subject) == ["two", "one"])
        for args in [
            ["file", "../../outside"], ["file", "missing"], ["commit", "main..main"], ["commit", "missing"],
        ] {
            await #expect(throws: (any Error).self) { try await reader.resolve(ReaderCommand(args, cwd: sub)) }
        }
        let linked = f.root.appendingPathComponent("extra")
        try f.git("worktree", "add", "-qb", "extra", linked.path, "HEAD~1")
        let work = try await reader.resolve(ReaderCommand(["worktree"], cwd: linked))
        guard case .worktree(let tree) = work.target else { throw ReaderError("Missing worktree") }
        #expect(tree.branch == "extra")
        try Data("three".utf8).write(to: linked.appendingPathComponent("dir/A B"))
        let changes = try await reader.changes(work.repo, .workingTree(tree.path))
        #expect(changes.changes.map(\.path) == ["dir/A B"])
        #expect(work.repo == request.repo)
        let linkedRequest = try await reader.resolve(ReaderCommand(["commit", "HEAD"], cwd: linked))
        guard case .commits(let commits) = linkedRequest.target else { throw ReaderError("Missing linked commit") }
        #expect(commits.first?.sha == ref)
    }
}

@Test func cliRequestsArePrivateAndSingleUse() throws {
    let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    let command = try ReaderCommand(["pr", "63", "75"])
    let request = try LaunchTicket(command, in: temp)
    defer { request.remove() }
    #expect(request.url.pathExtension == "bettergit")
    #expect(LaunchTicket(receiving: request.url) == nil)
    let outside = temp.deletingLastPathComponent().appendingPathComponent(request.url.lastPathComponent)
    #expect(LaunchTicket(receiving: outside, in: temp) == nil)
    let ticket = try #require(LaunchTicket(receiving: request.url, in: temp))
    #expect(try ticket.consume() == command)
    #expect(throws: (any Error).self) { try ticket.consume() }
    try ticket.finish(error: nil)
    #expect(try request.response() == "")
}

@Test func exactCommitMustBelongToPull() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("a", "1")
    try f.commit("base")
    let base = try f.git("rev-parse", "HEAD")
    try f.put("a", "2")
    try f.commit("change")
    let head = try f.git("rev-parse", "HEAD")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let repo = try await Projects.project(f.url)
    let pr = PullRequest(
        slug: "sample/Reader", number: 1, title: "Feature", author: "tester", state: "OPEN", body: "", draft: false,
        updated: Date(), base: base, head: head, baseBranch: "trunk", headBranch: "main", additions: 1, deletions: 1,
        changedFiles: 1, commentCount: 0)
    #expect(try await reader.exactCommit(repo, pr, String(head.prefix(8)))?.sha == head)
    #expect(try await reader.exactCommit(repo, pr, base) == nil)
}

@Test func launchErrorsHaveActionableContext() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.git("remote", "remove", "origin")
    let reader = Reader(root: f.root.appendingPathComponent("state"))
    do {
        _ = try await reader.resolve(ReaderCommand(["pr", "42"], cwd: f.url))
        Issue.record("A project without an origin cannot open a GitHub pull request.")
    } catch {
        #expect(error.localizedDescription.contains("origin"))
    }
}

@Test(
    .enabled(
        if: ProcessInfo.processInfo.environment["BETTERGIT_BENCH"] == "1"
            && ProcessInfo.processInfo.environment["BETTERGIT_OFFLINE"] == "1"))
func openCachedPullSelectionOffline() async throws {
    let reader = Reader()
    let cwd = try integrationProject()
    let request = try await reader.resolve(ReaderCommand(["pr", "75", "63", "75", "248"], cwd: cwd))
    guard case .pulls(let items) = request.target else { throw ReaderError("Expected PR selection") }
    #expect(items.map(\.number) == [75, 63, 248])
    let exact = try await reader.resolve(
        ReaderCommand(["pr", "63", "--commit", String(items[1].head.prefix(8))], cwd: cwd))
    guard case .pullCommit(let pr, let commit) = exact.target else { throw ReaderError("Expected exact PR commit") }
    #expect(pr == items[1])
    #expect(commit.sha == pr.head)
    #expect(try await reader.changes(exact.repo, .commit(commit.sha)).head == pr.head)
    await #expect(throws: ReaderError.self) {
        try await reader.resolve(ReaderCommand(["pr", "63", "--commit", items[0].head], cwd: cwd))
    }
}

@Test func rangeStartingWithRootCommit() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("first", "A")
    try f.commit("Root")
    let root = try f.git("rev-parse", "HEAD")
    try f.put("last", "B")
    try f.commit("Tip")
    let head = try f.git("rev-parse", "HEAD")
    let repo = try await Projects.project(f.url)
    let reader = Reader(root: f.root.appending(path: "cache"))
    let set = try await reader.changes(repo, .revisions(base: root + "^", head: head, mergeBase: false))
    #expect(set.changes.map(\.path) == ["first", "last"])
    #expect(try await reader.commits(repo, ref: root + "^.." + head).map(\.sha) == [head, root])
    let last = try await reader.changes(repo, .revisions(base: head + "^", head: head, mergeBase: false))
    #expect(last.changes.map(\.path) == ["last"])
    #expect(try await reader.commits(repo, ref: head + "^.." + head).map(\.sha) == [head])
}

@Test func shallowBoundaryIsNotARepositoryRoot() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("first", "A")
    try f.commit("First")
    try f.put("second", "B")
    try f.commit("Second")
    let copy = f.root.appending(path: "shallow")
    try f.git("clone", "--depth=1", "--quiet", f.url.absoluteString, copy.path)
    let repo = try await Projects.project(copy)
    let reader = Reader(root: f.root.appending(path: "cache"))
    await #expect(throws: ReaderError.self) {
        try await reader.changes(repo, .commit("HEAD"))
    }
}

@Test func directoryCandidatesRefreshWithoutSubscribing() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let cache = f.root.appending(path: "cache")
    let folder = f.root.appending(path: "other")
    let reader = Reader(root: cache, folder: folder)
    let first = await reader.discover(in: f.root)
    #expect(first.first?.slug == "sample/Reader")
    let saved = Store(root: cache)
    let records: [String: Projects.Record]? = saved.get("discovery/" + f.root.resolvingSymlinksInPath().path)
    #expect(records?.count == 1)
    try f.git("remote", "set-url", "origin", "https://github.com/sample/Updated.git")
    let reopened = Reader(root: cache, folder: folder)
    #expect(await reopened.discover(in: f.root).first?.slug == "sample/Updated")
    try FileManager.default.moveItem(at: f.url, to: folder)
    #expect(await reopened.discover(in: f.root).map(\.name) == ["other"])
    #expect(await reopened.discover(in: f.url).isEmpty)
}

@Test func supersededLaunchKeepsCancellationIdentity() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let reader = Reader(root: f.root.appending(path: "state"))
    let command = try ReaderCommand(["pr", "42"], cwd: f.url)
    let pending = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await reader.resolve(command)
    }
    await #expect(throws: CancellationError.self) { try await pending.value }
}
