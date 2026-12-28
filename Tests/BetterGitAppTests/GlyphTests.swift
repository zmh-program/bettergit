import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private func pull(_ state: String, draft: Bool = false) -> PullRequest {
    PullRequest(
        slug: "test/one", number: 1, title: "Pull", author: "reader", state: state, body: "", draft: draft,
        updated: .distantPast, base: "base", head: "head", baseBranch: "main", headBranch: "topic", additions: 1,
        deletions: 1, changedFiles: 1, commentCount: 0)
}

@Test func everyStateOfAPullRequestHasAMarkOfItsOwn() {
    #expect(pull("OPEN").glyph == .open && pull("OPEN", draft: true).glyph == .draft)
    #expect(pull("MERGED").glyph == .merged && pull("CLOSED").glyph == .closed)
    #expect(pull("CLOSED", draft: true).glyph == .closed)

    // Strokes stay inside the box with their width, and no two marks are the same shape.
    let box = CGRect(x: 0, y: 0, width: 16, height: 16)
    let shapes = Glyph.allCases.map { $0.path(in: box) }
    #expect(Set(shapes).count == Glyph.allCases.count)
    for shape in shapes {
        #expect(box.insetBy(dx: Glyph.stroke / 2, dy: Glyph.stroke / 2).contains(shape.boundingBoxOfPath))
    }
    let large = Glyph.open.path(in: CGRect(x: 10, y: 20, width: 32, height: 32)).boundingBoxOfPath
    let small = Glyph.open.path(in: box).boundingBoxOfPath
    #expect(abs(large.width - small.width * 2) < 0.001 && abs(large.minX - (10 + small.minX * 2)) < 0.001)
}

@Test @MainActor func listDrawsTheMarkInItsColourBesideTheTitle() throws {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
    let scroll = ListScrollView()
    window.contentView = scroll
    scroll.tile()
    let list = scroll.list
    list.show(
        [
            Row(id: "a", title: .init(text: ""), icon: .init(glyph: .merged, color: .systemRed)),
            Row(id: "b", title: .init(text: "")),
        ], key: "items", selection: nil)
    let bitmap = try #require(list.bitmapImageRepForCachingDisplay(in: list.bounds))
    list.cacheDisplay(in: list.bounds, to: bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / list.bounds.width

    func inked(_ area: CGRect) -> Int {
        var count = 0
        for x in Int(area.minX * scale)..<Int(area.maxX * scale) {
            for y in Int(area.minY * scale)..<Int(area.maxY * scale) {
                guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5 else { continue }
                if color.redComponent > 0.7, color.greenComponent < 0.45 { count += 1 }
            }
        }
        return count
    }
    // The mark fills a box of 16 at the start of the row: enough ink to read, and nothing outside it.
    let box = CGRect(x: 18, y: 6, width: 16, height: 16)
    #expect(inked(box) > Int(30 * scale * scale))
    #expect(inked(CGRect(x: 0, y: 0, width: 300, height: 28)) == inked(box))
    #expect(inked(CGRect(x: 0, y: 28, width: 300, height: 28)) == 0)
}
