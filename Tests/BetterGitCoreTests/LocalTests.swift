import Foundation
import Testing

@testable import BetterGitCore

struct Fixture {
    let root: URL
    let url: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        url = root.appendingPathComponent("a repo")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try git("init", "-b", "main")
        try git("remote", "add", "origin", "git@github.com:sample/Reader.git")
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
    @discardableResult func git(_ arguments: String...) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.currentDirectoryURL = url
        task.arguments =
            [
                "-c", "core.hooksPath=/dev/null", "-c", "user.name=Tester", "-c", "user.email=test@example.org", "-c",
                "commit.gpgsign=false",
            ] + arguments
        task.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null"]
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw ReaderError("Fixture command failed.") }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
    func put(_ path: String, _ text: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    func commit(_ subject: String) throws {
        try git("add", "--all")
        try git("commit", "-qm", subject)
    }
}

@Test func localReading() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("a file.swift", "a\nb\nc\nd\n")
    try f.put("bin", "a\0b")
    try f.put("dir/old", "test")
    try f.commit("First")
    let original = try f.git("rev-parse", "HEAD")
    try f.git("mv", "a file.swift", "renamed\tfile.swift")
    try f.put("renamed\tfile.swift", "a\nb\nc\nnew\n")
    try f.put("tests/foo.swift", "test()\n")
    try f.git("rm", "dir/old")
    try f.commit("Update")
    try f.git("worktree", "add", "-qb", "other", f.root.appendingPathComponent("copy").path, original)
    try f.put("tests/foo.swift", "dirty\n")
    try f.put("untracked", "unstaged\n")
    let before = try f.git("status", "--porcelain")
    let reader = Reader()
    let repo = Repository(path: f.url.path, slug: "sample/Reader")
    let history = try await reader.commits(repo)
    #expect(history.map(\.subject) == ["Update", "First"])
    #expect(try await reader.commits(repo, search: "irst").map(\.sha) == [original])
    #expect(try await reader.worktrees(repo).count == 2)
    #expect(try await reader.branches(repo).contains { $0.current && $0.name == "main" })
    #expect(try await reader.paths(repo, ref: original).contains("dir/old"))
    let first = try await reader.changes(repo, .commit(original))
    #expect(first.changes.count == 3)
    #expect(first.changes.first { $0.path == "bin" }?.binary == true)
    #expect(try await reader.file(repo, ref: original, path: "bin").binary)
    let last = try await reader.changes(repo, .commit("HEAD"))
    #expect(last.changes.count == 3)
    let renamed = try #require(last.changes.first { $0.kind == .renamed })
    #expect(renamed.oldPath == "a file.swift")
    #expect(try await reader.diff(last, renamed).text.contains("+new"))
    #expect(try await reader.file(last, renamed, side: .left).text == "a\nb\nc\nd\n")
    #expect(Stats(last.changes, excluding: [.tests]).net == -1)
    #expect(Stats(last.changes).net == 0)
    let tree = try await reader.changes(repo, .workingTree(repo.path))
    #expect(tree.changes.count == 2)
    let added = try #require(tree.changes.first { $0.kind == .untracked })
    #expect(try await reader.diff(tree, added).text.contains("+unstaged"))
    #expect(try await reader.file(tree, added).text == "unstaged\n")
    #expect(try f.git("status", "--porcelain") == before)
    #expect(try f.git("branch", "--show-current") == "main")
}

@Test func boundaryCases() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let repo = Repository(path: f.url.path, slug: nil)
    #expect(try await reader.commits(repo).isEmpty)
    try f.put("empty", "")
    try f.put(":(glob)*.txt", "only this\n")
    try f.put("unrelated.txt", "a\n")
    try f.put("large", String(repeating: "abcdef\n", count: 400_000))
    try f.put("single", String(repeating: "b", count: 1_000_000))
    try f.git("add", "empty")
    let unborn = try await reader.changes(repo, .workingTree(repo.path))
    #expect(unborn.changes.count == 5)
    #expect(unborn.changes.first { $0.path == "large" }?.additions == 400_000)
    #expect(unborn.changes.first { $0.path == "single" }?.additions == 1)
    #expect(unborn.warning == nil)
    try f.commit("Start")
    let set = try await reader.changes(repo, .commit("HEAD"))
    let literal = try #require(set.changes.first { $0.path.hasPrefix(":") })
    let patch = try await reader.diff(set, literal)
    #expect(!patch.text.contains("unrelated"))
    let large = try #require(set.changes.first { $0.path == "large" })
    #expect(try await reader.file(set, large).truncated)
    #expect(try await reader.diff(set, large).truncated)
    let single = try #require(set.changes.first { $0.path == "single" })
    #expect(try await reader.file(set, single).truncated)
    try f.put("sensitive", "secret")
    try FileManager.default.createSymbolicLink(
        atPath: f.url.appendingPathComponent("link").path, withDestinationPath: "sensitive")
    let work = try await reader.changes(repo, .workingTree(repo.path))
    let link = try #require(work.changes.first { $0.path == "link" })
    #expect(try await reader.file(work, link).text == "sensitive")
    await #expect(throws: ReaderError.self) { try await reader.changes(repo, .commit("--help")) }
    await #expect(throws: ReaderError.self) { try await reader.changes(repo, .workingTree("/")) }
    await #expect(throws: ReaderError.self) { try await reader.commits(repo, ref: "--all") }
}

@Test func untrackedLineCountsAreIndependentOfPreviewSize() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("asset", "\0")
    let asset = try FileHandle(forWritingTo: f.url.appendingPathComponent("asset"))
    try asset.truncate(atOffset: 64 * 1024 * 1024)
    try asset.close()
    try f.put("page.html", String(repeating: "a", count: 50_000) + "\nsecond\nthird")
    let repo = Repository(path: f.url.path, slug: nil)
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let set = try await reader.changes(repo, .workingTree(repo.path))
    #expect(set.changes.first { $0.path == "asset" }?.binary == true)
    let page = try #require(set.changes.first { $0.path == "page.html" })
    #expect(try await reader.file(set, page).truncated)
    #expect(page.additions == 3)
    #expect(Stats(set.changes).net == 3)
    #expect(set.warning == nil)
}

@Test func commandCancellation() async throws {
    let start = ContinuousClock.now
    let job = Task { try await Command.run("/bin/sleep", ["10"], cap: 64) }
    try await Task.sleep(for: .milliseconds(20))
    job.cancel()
    await #expect(throws: CancellationError.self) { try await job.value }
    #expect(start.duration(to: .now) < .seconds(1))
}

@Test func unresolvedConflictAndIndex() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("conflict", "initial\n")
    try f.commit("Initial")
    try f.git("switch", "-qc", "topic")
    try f.put("conflict", "feature\n")
    try f.commit("Feature")
    try f.git("switch", "-q", "main")
    try f.put("conflict", "main\n")
    try f.commit("Main")
    #expect(throws: ReaderError.self) { try f.git("merge", "topic") }
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let repo = Repository(path: f.url.path, slug: nil)
    let before = try f.git("ls-files", "--stage")
    let set = try await reader.changes(repo, .workingTree(repo.path))
    let change = try #require(set.changes.first)
    #expect(change.kind == .conflicted)
    #expect(try await reader.file(set, change).text.contains("<<<<<<<"))
    #expect(try f.git("ls-files", "--stage") == before)
}

@Test func workingTreeReadsSkipExternalFilters() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put(".gitattributes", "data.txt filter=normalize\n")
    try f.put("data.txt", "original\n")
    try f.commit("Initial")
    try f.git("config", "filter.normalize.clean", "echo invoked >> filter.log && cat")
    try f.put("data.txt", "working copy\n")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let repo = Repository(path: f.url.path, slug: nil)
    let changes = try await reader.changes(repo, .workingTree(repo.path))
    let file = try #require(changes.changes.first { $0.path == "data.txt" })
    #expect(try await reader.diff(changes, file).text.contains("+working copy"))
    #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent("filter.log").path))
}

@Test func combinedPatchesMatchSingleFileReads() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("before", "alpha\nbeta\n")
    try f.put("bin", "x\0y")
    try f.commit("Initial")
    try f.git("mv", "before", "name with\ttab")
    for index in 0..<24 {
        try f.put("file \(index)", "item-\(index)\ndiff --git a/foo b/foo\n")
    }
    try f.put("bin", "a\0b")
    try f.put("empty", "")
    try f.commit("Changes")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let repo = Repository(path: f.url.path, slug: nil)
    let set = try await reader.changes(repo, .commit("HEAD"))
    for change in set.changes {
        let combined = try await reader.diff(set, change, context: 10000)
        let single = try await LocalGit.patch(set, change, context: 10000)
        #expect(combined.text == single.text)
        #expect(combined.binary == single.binary)
    }
    let patches = try await LocalGit.patches(set, context: 10000)
    #expect(patches.count == set.changes.count - 1)
}

@Test func binaryIdentitySurvivesUnrelatedCommits() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("art", "a\0one")
    try f.commit("First")
    let base = try f.git("rev-parse", "HEAD")
    try f.put("art", "a\0two")
    try f.commit("Update art")
    let before = try f.git("rev-parse", "HEAD~1:art")
    let after = try f.git("rev-parse", "HEAD:art")
    func changes() async throws -> ChangeSet {
        try await LocalGit.changes(f.url.path, base: base, head: f.git("rev-parse", "HEAD"))
    }
    let update = try await changes()
    let pair = try #require(update.changes.first?.blobPair)
    #expect(pair == "\(before) \(after)")
    try f.put("text", "edited\n")
    try f.commit("Unrelated edit")
    let other = try await changes()
    #expect(other.changes.first?.blobPair == pair)
    #expect(other.changes.last?.blobPair == nil)
    let patches = try await LocalGit.patches(other, context: 5)
    #expect(patches["text"]?.text.contains("+edited") == true)
    try f.put("art", "a\0new")
    let dirty = try await LocalGit.changes(f.url.path, base: "HEAD", head: "", working: true)
    #expect(dirty.changes.first?.blobPair == nil)
    try f.commit("Update art again")
    let newPair = try await changes().changes.first?.blobPair
    #expect(newPair != nil && newPair != pair)
}

@Test func cachedBinaryComparisonGetsItsBlobIdentity() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("icon", "a\0old")
    try f.commit("Initial")
    try f.put("icon", "a\0new")
    try f.commit("Replace icon")
    let repo = Repository(path: f.url.path, slug: "sample/Reader")
    let pull = PullRequest(
        slug: "sample/Reader", number: 5, title: "Icon", author: "Tester", state: "OPEN", body: "", draft: false,
        updated: Date(), base: try f.git("rev-parse", "HEAD~"), head: try f.git("rev-parse", "HEAD"),
        baseBranch: "main", headBranch: "icon", additions: 0, deletions: 0, changedFiles: 1, commentCount: 0)
    let cache = f.root.appendingPathComponent("cache")
    let key = "set/\(repo.path)/\(pull.base)/\(pull.head)"
    let legacy = ChangeSet(
        base: pull.base, head: pull.head,
        changes: [Change(path: "icon", oldPath: nil, kind: .modified, additions: 0, deletions: 0, binary: true)],
        warning: nil, directory: repo.path, working: false)
    let store = Store(root: cache)
    try #require(store.put(key, legacy))
    let result = try await Reader(root: cache).changes(repo, .pull(pull))
    #expect(result.changes.first?.blobPair != nil)
    let saved: ChangeSet? = store.get(key)
    #expect(saved?.changes.first?.blobPair != nil)
}
