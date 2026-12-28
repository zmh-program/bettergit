import CoreGraphics
import CryptoKit
import Foundation
import Testing

@testable import BetterGitCore

@Test func previewTracksContentAcrossBothSidesOfARename() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let original = "# Guide\n\nOne line stays, so Git can track the file.\n\nOriginal.\n"
    try f.put("old.md", original)
    try f.commit("Original")
    try f.git("mv", "old.md", "new.MD")
    let current = original.replacing("Original.", with: "Now.")
    try f.put("new.MD", current)
    try f.commit("Move")
    try f.put("new.MD", "Uncommitted")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let repo = Repository(path: f.url.path, slug: nil)
    let set = try await reader.changes(repo, .commit("HEAD"))
    let change = try #require(set.changes.first)
    #expect(change.kind == .renamed)
    let left = try await reader.preview(set, change, side: .left)
    let right = try await reader.preview(set, change, side: .right)
    #expect(left.path == "old.md" && left.text == original)
    #expect(right.path == "new.MD" && right.text == current && right.kind == .markdown)
    let full = try await reader.preview(repo, ref: "HEAD", path: "new.MD")
    #expect(full.text == current)
}

@Test func previewKeepsCommitAndMutableWorktreeSeparate() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let path = "a folder/:notes [1].md"
    try f.put(path, "first")
    try f.put("remove.md", "removed")
    try f.commit("First")
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let repo = Repository(path: f.url.path, slug: nil)
    let first = try await reader.preview(repo, ref: "main", path: path)
    #expect(first.text == "first")
    try f.git("rm", "remove.md")
    try f.put(path, "second")
    try f.put("empty.md", "")
    try f.commit("Second")
    let set = try await reader.changes(repo, .commit("HEAD"))
    let deleted = try #require(set.changes.first { $0.kind == .deleted })
    let added = try #require(set.changes.first { $0.kind == .added })
    #expect(try await reader.preview(set, deleted, side: .left).text == "removed")
    #expect(try await reader.preview(set, added).byteCount == 0)
    await #expect(throws: ReaderError.self) { try await reader.preview(set, deleted) }
    await #expect(throws: ReaderError.self) { try await reader.preview(set, added, side: .left) }
    #expect(try await reader.preview(repo, ref: "main", path: path).text == "second")
    try f.put(path, "third")
    try f.put("other.mdx", "# Example")
    let tree = try await reader.changes(repo, .workingTree(repo.path))
    let tracked = try #require(tree.changes.first { $0.path == path })
    let new = try #require(tree.changes.first { $0.kind == .untracked })
    #expect(try await reader.preview(tree, tracked, side: .left).text == "second")
    #expect(try await reader.preview(tree, tracked).text == "third")
    #expect(try await reader.preview(tree, new).text == "# Example")
    await #expect(throws: ReaderError.self) { try await reader.preview(tree, new, side: .left) }
    try f.put(path, "fourth")
    #expect(try await reader.preview(tree, tracked).text == "fourth")
    #expect(try await reader.preview(repo, ref: set.base, path: path).text == "first")
}

@Test func previewRejectsPointersAndInvalidOrOversizedFiles() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let repo = Repository(path: f.url.path, slug: nil)
    try f.put("file.md", "plain")
    try f.put("bad.md", "a\0b")
    try f.put("asset.pdf", "fake")
    try f.put("large.md", String(repeating: "a", count: Command.limit + 1))
    try f.put(
        "lfs.md",
        "version https://git-lfs.github.com/spec/v1\noid sha256:" + String(repeating: "a", count: 64) + "\nsize 27\n")
    try FileManager.default.createSymbolicLink(atPath: f.url.path + "/link.md", withDestinationPath: "file.md")
    try f.commit("Add files")
    for path in [
        "bad.md", "asset.pdf", "large.md", "lfs.md", "link.md", "file.swift", "../file.md", ".git/x.md", "/x.md",
        "a\0b.md",
    ] {
        await #expect(throws: ReaderError.self) { try await reader.preview(repo, path: path) }
    }
    try f.put("dir/track.md", "in tree")
    let tree = try await reader.changes(repo, .workingTree(repo.path))
    let tracked = try #require(tree.changes.first { $0.path == "dir/track.md" })
    try FileManager.default.moveItem(at: f.url.appendingPathComponent("dir"), to: f.root.appendingPathComponent("out"))
    try FileManager.default.createSymbolicLink(atPath: f.url.path + "/dir", withDestinationPath: "../out")
    await #expect(throws: ReaderError.self) { try await reader.preview(tree, tracked) }
}

@Test func previewLoadsCompletePDFAndPreservesEncodedMarkdown() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let repo = Repository(path: f.url.path, slug: nil)
    let pdf = NSMutableData()
    let consumer = try #require(CGDataConsumer(data: pdf))
    var page = CGRect(x: 0, y: 0, width: 120, height: 120)
    let context = try #require(CGContext(consumer: consumer, mediaBox: &page, nil))
    for _ in 0..<3 {
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 10, y: 10, width: 64, height: 64))
        context.endPDFPage()
    }
    context.closePDF()
    let text = "# Title\n\nA note"
    let encoded = try #require(text.data(using: .utf16))
    try encoded.write(to: f.url.appendingPathComponent("guide.markdown"))
    try (pdf as Data).write(to: f.url.appendingPathComponent("report.PDF"))
    try f.commit("Versioned documents")
    let path = "report.PDF"
    let report = try await reader.preview(repo, path: path)
    #expect(report.data == pdf as Data && report.kind == .pdf)
    let article = try await reader.preview(repo, path: "guide.markdown")
    #expect(article.text == text && article.data == encoded)
    var bytes = pdf as Data
    bytes.append(Data(repeating: 32, count: 10240))
    try bytes.write(to: f.url.appendingPathComponent(path))
    let set = try await reader.changes(repo, .workingTree(repo.path))
    let change = try #require(set.changes.first)
    let modified = try await reader.preview(set, change)
    #expect(modified.data == bytes && modified.byteCount > 8192)
    #expect(try await reader.preview(set, change, side: .left).data == report.data)
}

@Test func previewUsesIsolatedPullObjectsWithoutChangingTheCheckout() async throws {
    let local = try Fixture()
    let fork = try Fixture()
    defer {
        local.remove()
        fork.remove()
    }
    try local.put("diagram.svg", "local")
    try local.commit("Local")
    let image =
        #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><circle cx="8" cy="8" r="6" fill="red"/></svg>"#
    try fork.put("diagram.svg", image)
    try fork.commit("Fork")
    let head = try fork.git("rev-parse", "HEAD")
    let repo = Repository(path: local.url.path, slug: "sample/Reader")
    let root = local.root.appendingPathComponent("objects")
    let id = UUID()
    let store = Store(root: root)
    try FileManager.default.moveItem(at: fork.url, to: root.appendingPathComponent(id.uuidString))
    #expect(store.put("keep/objects/sample/Reader/" + repo.path, id))
    let reader = Reader(root: root)
    let set = try await reader.changes(repo, .commit(head))
    let change = try #require(set.changes.first)
    let first = try await reader.preview(set, change)
    let full = try await reader.preview(repo, ref: head, path: change.path)
    #expect(first.text == image && first.data.starts(with: [0x89, 0x50, 0x4e, 0x47]))
    #expect(full.data == first.data && full.byteCount == image.utf8.count)
    #expect(try local.git("status", "--porcelain").isEmpty)
    #expect(try local.git("show", "HEAD:diagram.svg") == "local")
}

@Test func previewResolvesOnlyVerifiedLocalLargeFileObjects() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let bytes = Data(
        #"<svg xmlns="http://www.w3.org/2000/svg" width="64" height="64"><rect width="32" height="32"/></svg>"#.utf8)
    let oid = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    let pointer = "version https://git-lfs.github.com/spec/v1\noid sha256:\(oid)\nsize \(bytes.count)\n"
    try f.put("logo.svg", pointer)
    try f.commit("LFS reference")
    let repo = Repository(path: f.url.path, slug: nil)
    let reader = Reader(root: f.root.appendingPathComponent("cache"))
    let file = f.url.appendingPathComponent(".git/lfs/objects/\(oid.prefix(2))/\(oid.dropFirst(2).prefix(2))/\(oid)")
    await #expect(throws: ReaderError.self) { try await reader.preview(repo, path: "logo.svg") }
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 1, count: bytes.count).write(to: file)
    await #expect(throws: ReaderError.self) { try await reader.preview(repo, path: "logo.svg") }
    try bytes.write(to: file)
    let result = try await reader.preview(repo, path: "logo.svg")
    #expect(
        result.kind == .svg && result.byteCount == bytes.count && result.text == String(decoding: bytes, as: UTF8.self))
    #expect(try String(contentsOf: f.url.appendingPathComponent("logo.svg"), encoding: .utf8) == pointer)
    #expect(try f.git("status", "--porcelain").isEmpty)
}

@Test func previewChecksEveryPDFPageBeforeRasterization() async throws {
    func document(locked: Bool) throws -> Data {
        let bytes = NSMutableData()
        let sink = try #require(CGDataConsumer(data: bytes))
        var normal = CGRect(x: 0, y: 0, width: 612, height: 792)
        let info: CFDictionary? =
            locked
            ? [kCGPDFContextOwnerPassword: "preview-owner", kCGPDFContextUserPassword: "preview-test"] as CFDictionary
            : nil
        let writer = try #require(CGContext(consumer: sink, mediaBox: &normal, info))
        writer.beginPage(mediaBox: &normal)
        writer.endPage()
        var poster = CGRect(x: 0, y: 0, width: 1, height: 10_000)
        writer.beginPage(mediaBox: &poster)
        writer.endPage()
        writer.closePDF()
        return bytes as Data
    }
    for locked in [true, false] {
        let bytes = try document(locked: locked)
        let failure = await #expect(throws: ReaderError.self) {
            try await PreviewFile.decode(bytes, in: "", path: "sample.pdf", kind: .pdf)
        }
        #expect(failure?.localizedDescription.contains(locked ? "password" : "dimensions") == true)
    }
}
