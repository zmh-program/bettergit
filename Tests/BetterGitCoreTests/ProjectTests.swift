import Foundation
import Testing

@testable import BetterGitCore

@Test func projectMeasurements() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("File", "text")
    try f.commit("one")
    try f.put("node_modules/x/thing", "packages")
    try f.put("apps/site/dist/out.js", "build")
    try f.put("My.app/Contents/Info.plist", "bundle")
    let repo = Repository(path: f.url.path, slug: nil)
    let tree = Worktree(path: f.url.path, branch: "main", sha: try f.git("rev-parse", "HEAD"))
    let usage = try await ProjectStorage.measure(tree)
    #expect(usage.bytes[.dependencies] == 8)
    #expect(usage.bytes[.build] == 5)
    #expect(usage.bytes[.bundles] == 6)
    #expect(usage.total == 23)
    #expect(try await ProjectStorage.snapshot(in: repo, sha: tree.sha) == 4)
    #expect(await ProjectLogos.detected(in: repo) == nil)
}

@Test func worktreeBoundaryAndLocalBranches() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("A\nfile", "main")
    try f.commit("base")
    let head = try f.git("rev-parse", "HEAD")
    try f.git("update-ref", "refs/remotes/origin/other", head)
    try f.git("worktree", "add", "-qb", "feature", ".trees/feature")
    try f.put(".trees/feature/target/code", "compiled")
    try f.put(".cache/a", "cached")
    try f.put(".build/Thing.app/content", "output")
    let fm = FileManager.default
    try fm.linkItem(at: f.url.appending(path: "A\nfile"), to: f.url.appending(path: "B"))
    try fm.createSymbolicLink(at: f.url.appending(path: "internal"), withDestinationURL: f.root)
    let reader = Reader(root: f.root.appending(path: "cache"))
    let repo = try await reader.add(f.url)
    let branches = try await reader.branches(repo)
    #expect(branches.filter { !$0.remote }.count == 2)
    #expect(branches.filter(\.remote).count == 1)
    let trees = try await reader.worktrees(repo)
    let main = try #require(trees.first(where: { $0.branch == "main" }))
    let linked = try #require(trees.first(where: { $0.branch == "feature" }))
    let usage = try await ProjectStorage.measure(main)
    #expect(usage.bytes == [.caches: 6, .build: 6, .other: 4])
    #expect(!usage.partial)
    #expect(try await ProjectStorage.measure(linked).bytes == [.other: 4, .build: 8])
    try f.put("file", "another")
    try f.git("add", "file")
    try f.git("commit", "-qm", "second")
    #expect(try await ProjectStorage.snapshot(in: repo, sha: head) == 4)
    await #expect(throws: ReaderError.self) { try await ProjectStorage.snapshot(in: repo, sha: "-r") }
    let missing = Worktree(path: f.root.appending(path: "missing").path, branch: "gone", sha: head)
    await #expect(throws: (any Error).self) { try await ProjectStorage.measure(missing) }
    let cancelled = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await ProjectStorage.measure(main)
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
}

@Test func frameworkOutputGroupsAndRecalculation() async throws {
    let f = try Fixture()
    defer { f.remove() }
    try f.put("readme", "first")
    try f.commit("start")
    let tree = Worktree(path: f.url.path, branch: "main", sha: try f.git("rev-parse", "HEAD"))
    try f.put("bundles/app.js", "data")
    try f.put("project/Framework.xcframework/info", "abc")
    try f.put("apps/web/.next/static/client.js", "client")
    try f.put("app/.turbo/cache/output", "meta")
    try f.put("apps/ios/Pods/library", "dep")
    let before = try await ProjectStorage.measure(tree)
    #expect(before.bytes == [.other: 5, .bundles: 7, .build: 6, .caches: 4, .dependencies: 3])
    try f.put("bundles/app.js", "larger")
    let after = try await ProjectStorage.measure(tree)
    #expect(after.total == before.total + 2)
    let repo = Repository(path: f.url.path, slug: nil)
    async let left = ProjectStorage.snapshot(in: repo, sha: tree.sha)
    async let right = ProjectStorage.snapshot(in: repo, sha: tree.sha)
    let pair = try await (left, right)
    #expect(pair.0 == 5 && pair.0 == pair.1)
}
