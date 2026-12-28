import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@MainActor private func file(_ path: String, _ patch: String) -> Block {
    let block = Block(.fixture(path), owner: "pull")
    block.show(.ready(Diff(patch: patch, path: path)))
    return block
}

@Test @MainActor func fileStaysViewedUntilItChangesAgain() async throws {
    try await withStore { store in
        let viewed = Viewed(store: store)
        let read = file("a.swift", "@@ -1,2 +1,2 @@\n same\n-old\n+new\n")
        let other = file("b.swift", "@@ -1,2 +1,2 @@\n same\n-old\n+new\n")
        #expect(!viewed.contains(read))
        viewed.set(true, read)
        #expect(viewed.contains(read) && !viewed.contains(other))

        // Kept between launches, and for the same change even when the lines around it moved.
        let later = Viewed(store: store)
        #expect(later.contains(file("a.swift", "@@ -7,3 +7,3 @@\n above\n same\n-old\n+new\n")))

        // Before the change is loaded the mark is taken at its word. Once it is, a file that changed again is unread.
        let pending = Block(.fixture("a.swift"), owner: "pull")
        #expect(later.contains(pending))
        let changed = file("a.swift", "@@ -1,2 +1,2 @@\n same\n-old\n+newer\n")
        #expect(!later.contains(changed))
        later.verify(changed)
        #expect(!later.contains(pending) && !Viewed(store: store).contains(pending))

        viewed.set(true, other)
        viewed.set(false, other)
        #expect(!Viewed(store: store).contains(other))
    }
}

@Test @MainActor func viewedFileFoldsAndTheNextOneComesUp() async throws {
    try await withStore { store in
        let changes = (0..<4).map { Change.fixture("folder/file\($0).swift") }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
        let canvas = Canvas(frame: scroll.bounds)
        scroll.documentView = canvas
        canvas.viewed = Viewed(store: store)
        canvas.fit(700)
        let backend = Fixture(compare: { _ in .fixture(changes) })
        canvas.present(try await book([.commit(1)], backend))
        try await reach { canvas.blocks.count == 5 && canvas.blocks.allSatisfy { !$0.isPending } }
        canvas.relayout(keeping: .init())
        let files = Array(canvas.blocks.dropFirst())

        canvas.show(block: files[0].id)
        canvas.arrange()
        canvas.toggleViewed()
        #expect(files[0].isCollapsed && canvas.viewed?.contains(files[0]) == true)
        #expect(canvas.position().block == files[1].id)
        #expect(canvas.viewed?.count(in: files) == 1)

        canvas.perform(.view, on: files[0])
        #expect(!files[0].isCollapsed && canvas.viewed?.contains(files[0]) == false)

        // From the cover, each press takes the next file: the first one, then the one after it.
        canvas.scroll(toY: 0)
        canvas.toggleViewed()
        #expect(canvas.viewed?.contains(files[0]) == true && canvas.position().block == files[1].id)
        canvas.toggleViewed()
        #expect(canvas.viewed?.count(in: files) == 2 && canvas.position().block == files[2].id)
        canvas.perform(.view, on: files[0])
        canvas.perform(.view, on: files[1])
        canvas.perform(.view, on: files[2])
        canvas.present(nil)

        // Read again later, the file that was viewed opens folded.
        let again = Canvas(frame: scroll.bounds)
        scroll.documentView = again
        again.viewed = Viewed(store: store)
        again.fit(700)
        again.present(try await book([.commit(1)], backend))
        try await reach { again.blocks.count == 5 && again.blocks.allSatisfy { !$0.isPending } }
        try await reach { again.blocks[3].isCollapsed }
        #expect(again.blocks.dropFirst().map(\.isCollapsed) == [false, false, true, false])
        again.present(nil)
    }
}

private let image = Change(path: "logo.png", oldPath: nil, kind: .modified, additions: 0, deletions: 0, binary: true)

@Test @MainActor func binaryFileStaysReadWhileBothSidesOfItHoldTheSameBytes() async throws {
    try await withStore { store in
        let viewed = Viewed(store: store)
        @MainActor func read(head: String, pair: String) async throws -> Block {
            var logo = image
            logo.blobPair = pair
            let set = ChangeSet.fixture([logo, .fixture("a.swift")], head: head)
            let page = try await Page.open(.pull(1), backend: Fixture(compare: { _ in set }))
            return try #require(page.blocks.first { $0.path == "logo.png" })
        }
        viewed.set(true, try await read(head: "head-1", pair: "before after"))

        // A commit that leaves the file alone moves the pull request on. What was read is still what is there.
        let later = try await read(head: "head-2", pair: "before after")
        viewed.verify(later)
        #expect(viewed.contains(later))

        // Other bytes on either side are a change that was not read.
        #expect(!viewed.contains(try await read(head: "head-3", pair: "before again")))
        #expect(!viewed.contains(try await read(head: "head-2", pair: "earlier after")))
        #expect(viewed.contains(try await read(head: "head-4", pair: "before after")))
    }
}

// Without an identity for its bytes, as in a pull request that was saved before there was one.
@Test @MainActor func binaryFileIsUnreadOnceEitherSideOfItMoves() async throws {
    try await withStore { store in
        let viewed = Viewed(store: store)
        @MainActor func read(base: String = "base", head: String) async throws -> Block {
            let set = ChangeSet(
                base: base, head: head, changes: [image, .fixture("a.swift")], warning: nil, directory: "/fixture",
                working: false)
            let page = try await Page.open(.pull(1), backend: Fixture(compare: { _ in set }))
            return try #require(page.blocks.first { $0.path == "logo.png" })
        }
        let first = try await read(head: "head-1")
        #expect(first.mark != nil)
        viewed.set(true, first)
        #expect(viewed.contains(try await read(head: "head-1")))

        // The bytes of a binary file are not compared, so a pull request that moved on may have changed them.
        let later = try await read(head: "head-2")
        #expect(!viewed.contains(later))
        #expect(!viewed.contains(try await read(base: "other", head: "head-1")))
        viewed.verify(later)
        #expect(!viewed.contains(try await read(head: "head-1")))
    }
}

@Test @MainActor func binaryFileOfAWorktreeIsUnreadOnceItIsSavedAgain() async throws {
    try await withStore { store in
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("logo.png")
        try Data([0, 1, 2]).write(to: file)
        let written = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: file.path)

        let tree = Worktree(path: folder.path, branch: "main", sha: "c1")
        let subject = Subject(repo: .fixture("one"), kind: .worktree(tree, base: nil))
        let set = ChangeSet(base: "c1", head: "", changes: [image], warning: nil, directory: folder.path, working: true)
        let backend = Fixture(compare: { _ in set })
        @MainActor func read() async throws -> Block {
            try #require(try await Page.open(subject, backend: backend).blocks.first)
        }

        let viewed = Viewed(store: store)
        viewed.set(true, try await read())
        #expect(viewed.contains(try await read()))

        try Data([0, 1, 2, 3]).write(to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: written.addingTimeInterval(60)], ofItemAtPath: file.path)
        #expect(!viewed.contains(try await read()))
    }
}
