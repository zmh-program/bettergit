import Foundation
import Testing

@testable import PocketCore

private struct CacheFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    func remove() { try? FileManager.default.removeItem(at: root) }

    func onlyFile() throws -> URL {
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let folder = try #require(folders.first)
        return try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
    }
}

@Test func diskValuesSurviveRelaunchWithoutCrossingAccounts() async throws {
    let fixture = CacheFixture()
    defer { fixture.remove() }
    let cache = DiskStore(root: fixture.root)
    let key = "owner/project#11"
    let value = ["answer": "first\nnext 👨‍👩‍👧"]
    try await cache.save(value, key: key, scope: "user/123")
    let file = try fixture.onlyFile()
    #expect(file.deletingLastPathComponent().lastPathComponent != "123")
    #expect(!file.path.contains("project"))
    let attributes = try fixture.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(attributes.isExcludedFromBackup == true)
    try await cache.save("Public", key: key, scope: "anonymous")
    let relaunched = DiskStore(root: fixture.root)
    #expect(await relaunched.load([String: String].self, key: key, scope: "user/123") == value)
    #expect(await relaunched.load(String.self, key: key, scope: "user/456") == nil)
    try await relaunched.clear(scope: "user/123")
    try await relaunched.clear(scope: "user/123")
    #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
    #expect(await cache.load([String: String].self, key: key, scope: "user/123") == nil)
    #expect(await cache.load(String.self, key: key, scope: "anonymous") == "Public")
}

@Test func diskMissesForCorruptOrUnavailableContent() async throws {
    let fixture = CacheFixture()
    defer { fixture.remove() }
    let cache = DiskStore(root: fixture.root)
    #expect(await cache.load(String.self, key: "absent", scope: "user") == nil)
    #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
    try await cache.save("saved", key: "blob", scope: "user")
    #expect(await cache.load(Int.self, key: "blob", scope: "user") == nil)
    #expect(await cache.load(String.self, key: "blob", scope: "user") == "saved")
    try Data("partial".utf8).write(to: fixture.onlyFile())
    #expect(await cache.load(String.self, key: "blob", scope: "user") == nil)
    try await cache.save("fresh", key: "blob", scope: "user")
    #expect(await cache.load(String.self, key: "blob", scope: "user") == "fresh")
}

@Test func diskIdentifiersCannotEscapeTheirScope() async throws {
    let fixture = CacheFixture()
    defer { fixture.remove() }
    let cache = DiskStore(root: fixture.root)
    try await cache.save(1, key: "../blob", scope: "../viewer")
    let file = try fixture.onlyFile()
    #expect(file.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == fixture.root.path)
    try await cache.save(2, key: "blob", scope: "../viewer")
    try await cache.save(3, key: "../blob", scope: "viewer")
    #expect(await cache.load(Int.self, key: "../blob", scope: "../viewer") == 1)
    try await cache.clear(scope: "../viewer")
    #expect(await cache.load(Int.self, key: "../blob", scope: "viewer") == 3)
}

@Test func diskTrimsOldEntriesWithoutDiscardingTheOneJustRead() async throws {
    let fixture = CacheFixture()
    defer { fixture.remove() }
    let cache = DiskStore(root: fixture.root, byteLimit: 10)
    try await cache.save("aaa", key: "1", scope: "user")
    try await cache.save("bbb", key: "2", scope: "user")
    try await cache.save("abc", key: "1", scope: "other")
    #expect(await cache.load(String.self, key: "1", scope: "user") == "aaa")
    try await cache.save("ccc", key: "3", scope: "user")
    #expect(await cache.load(String.self, key: "1", scope: "user") == "aaa")
    #expect(await cache.load(String.self, key: "2", scope: "user") == nil)
    #expect(await cache.load(String.self, key: "3", scope: "user") == "ccc")
    #expect(await cache.load(String.self, key: "1", scope: "other") == "abc")
    await #expect(throws: (any Error).self) {
        try await cache.save("too large", key: "1", scope: "user")
    }
    #expect(await cache.load(String.self, key: "1", scope: "user") == "aaa")
}

@Test func diskRejectsRedirectedAccountDirectories() async throws {
    let fixture = CacheFixture()
    defer { fixture.remove() }
    let cache = DiskStore(root: fixture.root)
    try await cache.save("account", key: "blob", scope: "saved")
    let directory = try fixture.onlyFile().deletingLastPathComponent()
    let other = fixture.root.appending(path: "moved", directoryHint: .isDirectory)
    try FileManager.default.moveItem(at: directory, to: other)
    try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: other)
    #expect(await cache.load(String.self, key: "blob", scope: "saved") == nil)
    await #expect(throws: (any Error).self) {
        try await cache.save("wrong", key: "blob", scope: "saved")
    }
    await #expect(throws: (any Error).self) {
        try await cache.clear(scope: "saved")
    }
    #expect(FileManager.default.fileExists(atPath: other.path))
}

@Test func aCancelledDiskWriteCannotRecreateClearedData() async throws {
    let fixture = CacheFixture()
    defer { fixture.remove() }
    let cache = DiskStore(root: fixture.root)
    try await cache.save("first", key: "item", scope: "viewer")
    try await cache.clear(scope: "viewer")
    let write = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await cache.save("stale", key: "item", scope: "viewer")
    }
    await #expect(throws: CancellationError.self) { try await write.value }
    #expect(await cache.load(String.self, key: "item", scope: "viewer") == nil)
    try await cache.save("second", key: "item", scope: "viewer")
    #expect(await cache.load(String.self, key: "item", scope: "viewer") == "second")
}

@Test func signedOutScopesRejectEvenUncancelledLateResponses() async throws {
    let fixture = CacheFixture()
    defer { fixture.remove() }
    let cache = DiskStore(root: fixture.root)
    try await cache.save("visible", key: "blob", scope: "old")
    try await cache.retire(scope: "old")
    await #expect(throws: CancellationError.self) {
        try await cache.save("late", key: "blob", scope: "old")
    }
    #expect(await cache.load(String.self, key: "blob", scope: "old") == nil)
    try await cache.save("next", key: "blob", scope: "new")
    #expect(await cache.load(String.self, key: "blob", scope: "new") == "next")
}
