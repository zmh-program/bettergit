import AppKit
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private func mixedPatch(_ size: Int) -> String {
    let removed = (0..<size).map { "-const v\($0)=\($0);" }
    var added = (0..<size).map { "+  const v\($0) = \($0);" }
    added[size / 2] = "+  const v\(size / 2) = 9999;"
    added.insert("+  audit();", at: 1)
    return "@@ -1,\(size) +1,\(size + 1) @@\n" + (removed + added).joined(separator: "\n")
}

@Test @MainActor func everySourceRowHasExactlyOneDestination() throws {
    for size in [4, 13, 60] {
        let diff = Diff(patch: mixedPatch(size), path: "quota.ts")
        let block = Block(path: "quota.ts", owner: "test", content: .ready(diff))
        for split in [false, true] {
            for enabled in [true, false] {
                var style = Style(isSplit: split)
                style.rules.isOn = enabled
                let layout = try #require(block.layout(Metrics(style: style, width: 760)))
                var visits = [Int](repeating: 0, count: diff.lines.count)
                var code = Set<Int>()
                for (row, kind) in layout.rows.enumerated() {
                    let indices: [Int]
                    switch kind {
                    case .line(let i): indices = [i]
                    case .pair(let left, let right): indices = Array(Set([left, right].compactMap { $0 }))
                    case .digest(let digest):
                        for range in digest.folded + digest.unchanged {
                            for i in range {
                                #expect(layout.row(of: i) == row)
                                visits[i] += 1
                            }
                        }
                        continue
                    default:
                        Issue.record("Unexpected row in a context-free change")
                        continue
                    }
                    for i in indices {
                        #expect(layout.row(of: i) == row)
                        code.insert(i)
                        visits[i] += 1
                    }
                }
                #expect(visits.allSatisfy { $0 == 1 })
                if enabled {
                    #expect(code == Set([size / 2, size + 1, size + size / 2 + 1]))
                } else {
                    #expect(code.count == diff.lines.count)
                }
                let range =
                    Selection.Caret(
                        line: 0, offset: 0)..<Selection.Caret(line: diff.lines.count - 1, offset: 99)
                for side in [Side.left, .right] {
                    let selection = Selection(block: block.id, side: side, anchor: range, head: range)
                    #expect(selection.text(in: diff) == diff.source(side))
                }
            }
        }
    }
}

@Test @MainActor func samePathAcrossRapidVersionSwitchesKeepsSearchBoundToTheRightDiff()
    async throws
{
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 810, height: 480))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(810)
    var backend = Fixture()
    backend.compare = { _ in .fixture([.fixture("quota.ts", 61, 60)]) }
    backend.patch = { _ in mixedPatch(60) }
    let a = try await book([.commit(1)], backend)
    backend.patch = { _ in mixedPatch(60).replacingOccurrences(of: "v47", with: "safe47") }
    let b = try await book([.commit(2)], backend)
    for i in 0..<12 {
        canvas.present(i.isMultiple(of: 2) ? a : b)
        let block = try #require(canvas.blocks.last)
        canvas.show(block: block.id)
        canvas.find("safe47")
    }
    try await reach { canvas.search.results.count == 2 && canvas.search.current != nil }
    let block = try #require(canvas.blocks.last)
    let hit = try #require(canvas.search.results.first)
    #expect(hit.block == block.id)
    let layout = try #require(block.layout(canvas.metrics))
    let row = try #require(layout.row(of: hit.line))
    #expect(layout.rows[row] == .line(hit.line))
    canvas.present(a)
    #expect(canvas.search.query.isEmpty)
    let original = try #require(canvas.blocks.last)
    let previous = try #require(original.layout(canvas.metrics))
    let place = try #require(previous.row(of: hit.line))
    guard case .digest = previous.rows[place] else {
        Issue.record("Opening the match in one revision revealed a different revision")
        return
    }
    canvas.present(nil)
}

@Test @MainActor func replacingThePatchInPlaceInvalidatesSelectionAndRefreshesMatches() async throws {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(800)
    var backend = Fixture()
    backend.patch = { _ in mixedPatch(24) }
    let volume = try await book([.commit(1)], backend)
    canvas.present(volume)
    defer { canvas.present(nil) }
    let page = try #require(volume.page)
    let block = try #require(canvas.blocks.last)
    canvas.find("v19")
    try await reach { canvas.search.results.count == 2 && canvas.search.current != nil }
    let match = try #require(canvas.search.results.first)
    let selected = Selection.Caret(line: match.line, offset: 0)..<Selection.Caret(line: match.line, offset: 6)
    canvas.selection = Selection(block: block.id, side: nil, anchor: selected, head: selected)
    let updated = Diff(patch: "@@ -1 +1 @@\n-const old=1;\n+const v19=2;\n", path: block.path)
    block.show(.ready(updated))
    page.onUpdate?(.blocks)
    #expect(canvas.selection == nil)
    await canvas.searchTask?.value
    #expect(canvas.search.results.map(\.diff) == [updated.id])
    #expect(canvas.search.results.first?.line == 1)

    let longer = Diff(patch: mixedPatch(32), path: "quota.ts")
    block.show(.ready(longer))
    page.onUpdate?(.blocks)
    await canvas.searchTask?.value
    let current = try #require(canvas.search.current)
    let result = try #require(canvas.search.results[safe: current])
    #expect(result.diff == longer.id)
    let layout = try #require(block.layout(canvas.metrics))
    let row = try #require(layout.row(of: result.line))
    #expect(layout.rows[row] == .line(result.line))
}

@Test @MainActor func agentNotesRevealOriginalCoordinatesOnBothSidesOfARewrite() async throws {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 820, height: 480))
    let canvas = Canvas(frame: scroll.bounds)
    scroll.documentView = canvas
    canvas.fit(820)
    var backend = Fixture(compare: { _ in .fixture([.fixture("quota.ts", 25, 24)]) })
    backend.patch = { _ in mixedPatch(24) }
    let volume = try await book([.commit(1)], backend)
    canvas.present(volume)
    defer { canvas.present(nil) }
    let block = try #require(canvas.blocks.last)
    let diff = try #require(block.diff)
    let group = try #require(diff.groups.first { $0.ranges.contains { $0.contains(19) } })
    #expect(group.isAutomatic)
    for split in [true, false] {
        for side in [Side.left, .right] {
            let number = side == .left ? 20 : 21
            let offset = side == .left ? 6 : 8
            let index = side == .left ? 19 : 44
            let note = ReviewSegment(
                side: side, line: number, endLine: number, start: offset, end: offset + 3,
                quote: "v19", explanation: "Check this value.")
            canvas.apply(
                Style(isSplit: split), sieve: Sieve(),
                notes: [block.id: .init(path: block.path, tier: 1, comment: "Quota", segments: [note])])
            #expect(block.annotations.first?.location.first == index)
            block.fold([group.id], true)
            let folded = try #require(block.layout(canvas.metrics))
            let hidden = try #require(folded.row(of: index))
            guard case .digest = folded.rows[hidden] else {
                Issue.record("Expected the target to be folded before following the note")
                return
            }
            canvas.follow(note, in: block.id)
            let target = try #require(canvas.reviewLocation)
            #expect(target.diff == diff.id && target.first == index && target.side == side)
            #expect(target.ranges[index] == offset..<(offset + 3))
            let layout = try #require(block.layout(canvas.metrics))
            let row = try #require(layout.row(of: index))
            #expect(layout.rows[row] == (split ? .pair(19, 44) : .line(index)))
            #expect(layout.rows[row + 1] == .annotation(0))
        }
    }
}
