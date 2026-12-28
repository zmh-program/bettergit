import AppKit
import BetterGitCore

extension ReviewSegment {
    // What a note is about. It stays the same note when Agent rewords it or connects it to another one.
    struct Place: Hashable {
        let side: Side
        let line: Int
        let quote: String
    }

    var place: Place { Place(side: side, line: line, quote: quote) }
}

extension ReviewLink {
    var place: ReviewSegment.Place { .init(side: side, line: line, quote: quote) }
}

struct NoteID: Hashable {
    let block: String
    let place: ReviewSegment.Place
}

struct ReviewLocation {
    let diff: Int
    let first: Int
    let last: Int
    let side: Side
    let ranges: [Int: Range<Int>]
    // The note that led here. Code that moved leads here as well, without one.
    var note: NoteID?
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
