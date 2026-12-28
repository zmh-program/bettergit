import AppKit
import BetterGitCore

// How a file is laid out when it is shown as it looks: rows one below another, like the lines of its source.
@MainActor
struct Sheet {
    enum Row {
        case prose(Galley)
        case pair(Galley?, Galley?)
        case picture
        case spread(Int)
        case remark
        case gap(Range<Int>)
        case thread(Int)
        case annotation(Int)
    }

    enum Attachment {
        case thread(Int)
        case annotation(Int)
    }

    private static let longest = 24_000

    let rows: [Row]
    let tops: [CGFloat]
    var height: CGFloat { tops[rows.count] }
    var hasGaps: Bool { rows.contains { if case .gap = $0 { true } else { false } } }

    // Comments and notes are keyed by the entry they stand under, and by -1 when they are about the whole file.
    init(
        _ preview: Preview, metrics: Metrics, revealed: IndexSet, attached: [Int: [Attachment]], like old: Sheet?,
        height: (Attachment) -> CGFloat
    ) {
        var rows: [Row] = []
        func attach(_ key: Int) {
            for item in attached[key] ?? [] {
                switch item {
                case .thread(let index): rows.append(.thread(index))
                case .annotation(let index): rows.append(.annotation(index))
                }
            }
        }
        attach(-1)
        switch preview {
        case .prose(let script):
            let kept = old?.galleys ?? [:]
            func galley(_ part: Part, _ side: Side?) -> Galley? {
                guard part.range.contains(where: { script.leaf($0, side: side) != nil }) else { return nil }
                let key = Galley.Key(
                    script: script.id, range: part.range, side: side, size: metrics.style.size, opens: part.opens,
                    closes: part.closes)
                return kept[key] ?? Galley(script, key)
            }
            let isSplit = metrics.style.isSplit && script.isCompared
            let cuts = Set(attached.keys.filter { $0 >= 0 }.map { script.end(of: $0) })
            for stretch in script.stretches(revealed: revealed) {
                guard case .shown(let range) = stretch else {
                    if case .gap(let range) = stretch { rows.append(.gap(range)) }
                    continue
                }
                for part in Self.parts(range, of: script, cuts: cuts, isSplit: isSplit) {
                    if isSplit {
                        rows.append(.pair(galley(part, .left), galley(part, .right)))
                    } else if let galley = galley(part, nil) {
                        rows.append(.prose(galley))
                    }
                    for key in attached.keys.sorted() where key >= 0 && script.end(of: key) == part.range.upperBound {
                        attach(key)
                    }
                }
            }
        case .picture(let exhibit):
            rows.append(.picture)
            if exhibit.remark != nil { rows.append(.remark) }
        case .paper(let booklet):
            if booklet.remark != nil { rows.append(.remark) }
            for stretch in booklet.stretches(revealed: revealed) {
                switch stretch {
                case .gap(let range): rows.append(.gap(range))
                case .shown(let range): rows += range.map(Row.spread)
                }
            }
        case .failed: break
        }
        if case .prose = preview {} else { for key in attached.keys.sorted() where key >= 0 { attach(key) } }

        var tops: [CGFloat] = []
        var y: CGFloat = 0
        for row in rows {
            tops.append(y)
            switch row {
            case .prose(let galley):
                galley.fit(metrics.width)
                y += galley.height
            case .pair(let left, let right):
                left?.fit(metrics.columnWidth)
                right?.fit(metrics.width - metrics.columnWidth - 1)
                if let left, let right { Galley.level(left, right) }
                y += max(left?.height ?? 0, right?.height ?? 0)
            case .picture:
                if case .picture(let exhibit) = preview {
                    y += Staging(exhibit, width: metrics.width, mode: metrics.style.comparison).height
                }
            case .spread(let index):
                if case .paper(let booklet) = preview { y += Spreading(booklet, index, width: metrics.width).height }
            case .remark: y += Metrics.gap
            case .gap: y += Metrics.gap
            case .thread(let index): y += height(.thread(index))
            case .annotation(let index): y += height(.annotation(index))
            }
        }
        tops.append(y)
        (self.rows, self.tops) = (rows, tops)
    }

    private var galleys: [Galley.Key: Galley] {
        var result: [Galley.Key: Galley] = [:]
        for row in rows { for galley in row.galleys { result[galley.key] = galley } }
        return result
    }

    private struct Part {
        let range: Range<Int>
        let opens, closes: Bool
    }

    // A stretch is set in parts: it breaks where a comment stands, and next to each other the versions break
    // wherever they part, so both sides stay level. A long one breaks into lengths that are quick to set.
    private static func parts(_ range: Range<Int>, of script: Manuscript, cuts: Set<Int>, isSplit: Bool) -> [Part] {
        var parts: [Part] = []
        var start = range.lowerBound
        func close(_ end: Int) {
            let isCut = cuts.contains(end) || end == range.upperBound
            parts.append(Part(range: start..<end, opens: parts.last?.closes ?? true, closes: isCut))
        }
        var length = 0
        var isChanged = false
        for index in range {
            isChanged = isChanged || script.entries[index].kind != .same
            length += script.leaf(index)?.plain.utf16.count ?? 0
            let next = index + 1
            guard next < range.upperBound else { break }
            let isTurn = isSplit && isChanged != (script.entries[next].kind != .same)
            if cuts.contains(next) || (isTurn || length > longest) && !script.isJoined(next) {
                close(next)
                (start, length, isChanged) = (next, 0, false)
            }
        }
        close(range.upperBound)
        return parts
    }

    func row(at y: CGFloat) -> Int {
        let index = tops.lastIndex { $0 <= y } ?? 0
        return max(0, min(index, rows.count - 1))
    }

    // The entry or page at a height, with how far into it the height is.
    func entry(at y: CGFloat) -> (entry: Int, offset: CGFloat)? {
        guard !rows.isEmpty else { return nil }
        var index = row(at: y)
        while index > 0, rows[index].isAttached { index -= 1 }
        let inside = y - tops[index]
        switch rows[index] {
        case .prose, .pair:
            return rows[index].galleys.last?.entry(at: inside)
        case .spread(let entry): return (entry, inside)
        case .gap(let range): return (range.lowerBound, inside)
        case .picture, .remark, .thread, .annotation: return nil
        }
    }

    func y(of entry: Int) -> CGFloat? {
        for (index, row) in rows.enumerated() {
            switch row {
            case .prose, .pair:
                guard let galley = row.galleys.first(where: { $0.key.range.contains(entry) }) else { continue }
                let shown = row.galleys.last { $0.spans.contains { $0.entry == entry } } ?? galley
                return shown.top(of: entry).map { tops[index] + $0 } ?? tops[index]
            case .spread(let page) where page == entry: return tops[index]
            case .gap(let range) where range.contains(entry): return tops[index]
            default: continue
            }
        }
        return nil
    }

    // What the sheet is made of, in words.
    var outline: [String] {
        rows.map { row in
            switch row {
            case .prose(let galley): "prose \(galley.key.range)"
            case .pair(let left, let right): "pair \((left ?? right)?.key.range ?? 0..<0)"
            case .picture: "picture"
            case .spread(let index): "spread \(index)"
            case .remark: "remark"
            case .gap(let range): "gap \(range)"
            case .thread(let index): "thread \(index)"
            case .annotation(let index): "annotation \(index)"
            }
        }
    }
}

extension Sheet.Row {
    var galleys: [Galley] {
        switch self {
        case .prose(let galley): [galley]
        case .pair(let left, let right): [left, right].compactMap { $0 }
        default: []
        }
    }

    var isAttached: Bool {
        switch self {
        case .thread, .annotation: true
        default: false
        }
    }
}

extension Manuscript {
    // A table and a block of code stay whole, so what is said about a line of them stands after them.
    func end(of index: Int) -> Int {
        var end = index + 1
        while end < entries.count, isJoined(end) { end += 1 }
        return end
    }
}
