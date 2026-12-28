import AppKit
import BetterGitCore

struct ReviewLocation {
    let diff: Int
    let first: Int
    let last: Int
    let side: Side
    let ranges: [Int: Range<Int>]
}

extension Diff {
    func location(of segment: ReviewSegment) -> ReviewLocation? {
        guard segment.line > 0, segment.endLine >= segment.line, segment.endLine - segment.line < lines.count else {
            return nil
        }
        let parts = segment.quote.components(separatedBy: "\n")
        guard parts.count == segment.endLine - segment.line + 1 else { return nil }
        var ranges = [Int: Range<Int>]()
        var first: Int?
        var changed = false
        for (index, row) in lines.enumerated() {
            let number = segment.side == .left ? row.old : row.new
            if number == 0 || number < segment.line { continue }
            guard number == segment.line + ranges.count else { return nil }
            let text = row.text as NSString
            let start = number == segment.line ? segment.start : 0
            let end = number == segment.endLine ? segment.end : text.length
            guard start >= 0, start <= end, end <= text.length,
                text.substring(with: NSRange(location: start, length: end - start)) == parts[ranges.count]
            else { return nil }
            if first == nil { first = index }
            changed = changed || row.kind != .context
            ranges[index] = start..<end
            if number == segment.endLine, let first {
                guard changed else { return nil }
                return ReviewLocation(diff: id, first: first, last: index, side: segment.side, ranges: ranges)
            }
        }
        return nil
    }
}

extension Canvas {
    func follow(_ segment: ReviewSegment, in id: String) {
        guard let block = blocks.first(where: { $0.id == id }) else { return }
        block.foldAnnotation(segment, folded: false)
        block.isHeld = true
        block.isCollapsed = false
        if block.isRendered { block.turn() }
        relayout(keeping: position())
        show(block: id)
        pendingSegment = (id, segment)
        resolveSegment()
    }

    func resolveSegment() {
        guard let (id, segment) = pendingSegment,
            let index = blocks.firstIndex(where: { $0.id == id })
        else { return }
        let block = blocks[index]
        guard !block.isPending else { return }
        pendingSegment = nil
        guard let diff = block.diff, let target = diff.location(of: segment) else { return }
        block.uncover(target.first..<(target.last + 1))
        relayout(keeping: position())
        guard let layout = block.layout(metrics), let row = layout.row(of: target.first) else { return }
        let wrap = pieces(diff, target.first).lastIndex { $0.start <= segment.start } ?? 0
        reviewLocation = target
        scroll(toY: tops[index] + layout.top(of: row) + CGFloat(wrap) * metrics.lineHeight - 56)
        needsDisplay = true
    }
}
