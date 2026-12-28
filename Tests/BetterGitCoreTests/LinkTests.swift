import Foundation
import Testing

@testable import BetterGitCore

@Suite struct LinkTests {
    let root = "https://github.com/Sample/Reader"

    @Test func directLinks() throws {
        #expect(try ReaderCommand([root + "/pull/51?x=1#discussion_r12"]).target == .pulls([51]))
        #expect(try ReaderCommand(["open", root + "/pull/2/files/"]).target == .pulls([2]))
        #expect(try ReaderCommand([root + "/pull/5/commits/ABCD1234"]).target == .pullCommit(5, "abcd1234"))
        #expect(try ReaderCommand([root + "/commit/cafe456"]).target == .commits(["cafe456"]))
        #expect(try ReaderCommand([root + "/blob/main/src/A%20B.swift"]).target == .file("src/A B.swift", "main"))
    }

    @Test func rejectsInvalidLinks() {
        for link in [
            "https://github.com.example.net/a/b/pull/1", "https://me@github.com/a/b/pull/1",
            "http://github.com/a/b/commit/deadbeef", "https://github.com:443/a/b/pull/1", root + "/pull/123/x",
            root + "/pull/-5", root + "/commit/HEAD", root + "/pull/1/commits/--help", root + "/blob/main/%2e%2e/x",
            root + "/blob/main/a%2F..%2Fb", root + "/blob/--help/file", root + "/blob/main/a%00b",
        ] {
            #expect(throws: ReaderError.self) { try ReaderCommand([link]) }
        }
    }

    @Test func checksActualOrigin() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.put("dir/A B", "one")
        try f.commit("First")
        let sub = f.url.appendingPathComponent("dir")
        let reader = Reader(root: f.root.appendingPathComponent("state"))
        let request = try await reader.resolve(ReaderCommand([root + "/blob/main/dir/A%20B"], cwd: sub))
        guard case .file(let path, let sha) = request.target else { throw ReaderError("Expected a file") }
        #expect(path == "dir/A B")
        #expect(try sha == f.git("rev-parse", "HEAD"))
        let unknown = "https://github.com/other/Reader/commit/" + sha
        await #expect(throws: ReaderError.self) { try await reader.resolve(ReaderCommand([unknown], cwd: sub)) }
    }

    @Test func matchesLibraryWithoutChangingSelection() async throws {
        let a = try Fixture()
        defer { a.remove() }
        let b = try Fixture()
        defer { b.remove() }
        try a.put("file", "one")
        try a.commit("Local")
        let reader = Reader(root: a.root.appendingPathComponent("state"))
        let repo = try await Projects.project(a.url)
        let second = try await Projects.project(b.url)
        let url = try root + "/commit/" + a.git("rev-parse", "HEAD")
        let link = try ReaderCommand([url], cwd: a.root)
        let launch = try await reader.resolve(link, projects: [repo, repo])
        #expect(launch.repo == repo)
        await #expect(throws: ReaderError.self) { try await reader.resolve(link, projects: [repo, second]) }
        let explicit = try ReaderCommand(["-C", a.url.path, url], cwd: a.root)
        #expect(try await reader.resolve(explicit, projects: [second, repo]).repo == repo)
        try a.git("remote", "set-url", "origin", "https://github.com/another/project")
        await #expect(throws: ReaderError.self) { try await reader.resolve(link, projects: [repo]) }
        await #expect(throws: ReaderError.self) { try await reader.resolve(explicit, projects: [second]) }
    }

    @Test func resolvesBranchNamesContainingSlashes() async throws {
        let f = try Fixture()
        defer { f.remove() }
        try f.put("dir/file", "first")
        try f.commit("First")
        let first = try f.git("rev-parse", "HEAD")
        try f.git("update-ref", "refs/remotes/origin/review/one", first)
        try f.git("branch", "local/one")
        try f.put("dir/file", "second")
        try f.commit("Second")
        let reader = Reader(root: f.root.appendingPathComponent("state"))
        for branch in ["review/one", "local/one", first] {
            let link = try ReaderCommand([root + "/blob/" + branch + "/dir/file"], cwd: f.url)
            let result = try await reader.resolve(link)
            guard case .file(let path, let sha) = result.target else { throw ReaderError("Expected a file") }
            #expect(sha == first)
            #expect(path == "dir/file")
        }
    }
}
