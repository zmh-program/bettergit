import Foundation

struct ReadingGroup: Equatable, Sendable {
    enum Kind: Sendable { case imports, formatting, blankLines, relocation }

    let id: Int
    let kind: Kind
    let ranges: [Range<Int>]
    let title, detail: String
    let isAutomatic: Bool

    var count: Int { ranges.reduce(0) { $0 + $1.count } }
}

// Only the presentation is compacted. All coordinates refer to the original, interleaved patch.
struct ReadingPlan {
    typealias Pair = (Int?, Int?)

    private(set) var groups: [ReadingGroup] = []
    private(set) var alignment: [Int: [Pair]] = [:]

    init(path: String, lines: [Line], spans: [Span], edits: [Range<Int>], isPatch: Bool, complete: Bool) {
        guard complete, lines.count <= 16_000, edits.count <= 1_000, !Task.isCancelled,
            let dialect = Dialect(path)
        else { return }
        var budget = 1_000_000
        for line in lines {
            // The highlighter does not model arbitrary Swift raw delimiters or extended regexes.
            if dialect == .swift, line.text.utf8.contains(35),
                line.text.contains("#\"") || line.text.contains("#/")
            {
                return
            }
            if isPatch && line.kind == .context { continue }
            budget -= line.text.utf8.count
            if budget < 0 { return }
        }
        var analysis = Analysis(lines: lines, spans: spans, dialect: dialect)
        if !isPatch {
            analysis.fileImports()
        } else {
            for edit in edits {
                guard !Task.isCancelled else { return }
                if let pairs = analysis.compare(edit) { alignment[edit.lowerBound] = pairs }
            }
            analysis.relocations(in: edits)
        }
        groups = analysis.groups.sorted { $0.id < $1.id }
    }

    static func pairs(_ lines: [Line], in edit: Range<Int>) -> [Pair] {
        let old = edit.filter { lines[$0].kind == .removed }
        let new = edit.filter { lines[$0].kind == .added }
        return (0..<max(old.count, new.count)).map { (old[safe: $0], new[safe: $0]) }
    }
}

private struct Analysis {
    let lines: [Line]
    let spans: [Span]
    let dialect: Dialect
    var groups: [ReadingGroup] = []

    mutating func add(
        _ kind: ReadingGroup.Kind, _ ranges: [Range<Int>], _ title: String, _ detail: String, automatic: Bool = true
    ) {
        var parts: [Range<Int>] = []
        for range in ranges where !range.isEmpty {
            if let last = parts.last, last.upperBound == range.lowerBound {
                parts[parts.count - 1] = last.lowerBound..<range.upperBound
            } else {
                parts.append(range)
            }
        }
        guard let first = parts.first, groups.count < 256 else { return }
        groups.append(
            ReadingGroup(
                id: first.lowerBound, kind: kind, ranges: parts, title: title, detail: detail,
                isAutomatic: automatic))
    }

    func declaration(_ index: Int, _ end: Int) -> ImportDeclaration? {
        ImportDeclaration.read(at: index, until: end, lines: lines, spans: spans, dialect: dialect)
    }

    mutating func fileImports() {
        let limit = min(lines.count, 512)
        var index = 0
        while index < limit {
            var names: [String] = []
            let start = index
            while index < limit, let item = declaration(index, limit) {
                names.append(item.module)
                index = item.range.upperBound
            }
            if names.count >= 3 || index - start >= 6 {
                let preview = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " …" : "")
                add(.imports, [start..<index], "\(names.count) import\(names.count == 1 ? "" : "s")", preview)
            }
            index += 1
        }
    }

    struct Unit {
        let range: Range<Int>
        let spelling: Spelling?
        let dependency: ImportDeclaration?

        var key: [UInt16]? { dependency?.signature ?? spelling?.key }
    }

    func units(_ range: Range<Int>) -> [Unit] {
        var index = range.lowerBound
        var result: [Unit] = []
        while index < range.upperBound {
            if let item = declaration(index, range.upperBound) {
                result.append(Unit(range: item.range, spelling: nil, dependency: item))
                index = item.range.upperBound
            } else {
                let source = lines[index].text.drop(while: { $0 == " " || $0 == "\t" })
                let uncertain = dialect.ecma && (source.hasPrefix("import") || source.hasPrefix("require"))
                let spelling = dialect.canFormat && !uncertain ? Spelling(lines[index], spans, dialect) : nil
                result.append(Unit(range: index..<(index + 1), spelling: spelling, dependency: nil))
                index += 1
            }
        }
        return result
    }

    // A line added in the middle of a rewrite must not offset all later pairs. Anchor on unique
    // token sequences in increasing order, then reconcile the intervals between them.
    static func anchors(_ left: [Unit], _ right: [Unit]) -> [(Int, Int)]? {
        func positions(_ units: [Unit]) -> [[UInt16]: [Int]] {
            var result: [[UInt16]: [Int]] = [:]
            for (index, unit) in units.enumerated() {
                guard let key = unit.key, key.count >= 4 else { continue }
                result[key, default: []].append(index)
            }
            return result
        }
        let old = positions(left)
        let new = positions(right)
        var result: [(Int, Int)] = []
        var used: [[UInt16]: Int] = [:]
        var previous = -1
        for (i, unit) in left.enumerated() {
            guard let key = unit.key, let matches = new[key], old[key]?.count == matches.count else { continue }
            let j = matches[used[key, default: 0]]
            used[key, default: 0] += 1
            // Matching a subsequence across crossing anchors could hide a change in evaluation order.
            guard j > previous else { return nil }
            previous = j
            if matches.count == 1 { result.append((i, j)) }
        }
        return result
    }

    // Newlines are tokens too, except at explicit continuation points. In particular, never
    // erase the break after return/throw, a postfix operator or a line comment.
    static func rewrap(_ left: ArraySlice<Unit>, _ right: ArraySlice<Unit>) -> (Int, Int)? {
        guard let first = left.first?.spelling, let second = right.first?.spelling,
            first.reflows, second.reflows, !first.key.isEmpty, !second.key.isEmpty
        else { return nil }
        var a = first.key
        var b = second.key
        var i = left.startIndex
        var j = right.startIndex
        func join(_ rows: ArraySlice<Unit>, _ index: inout Int, _ key: inout [UInt16]) -> Bool {
            guard index + 1 < rows.endIndex, index - rows.startIndex < 24,
                let next = rows[index + 1].spelling, next.reflows, !next.key.isEmpty,
                rows[index].spelling?.joinsNext == true || next.joinsPrevious
            else { return false }
            key += next.key
            index += 1
            return true
        }
        while a.count != b.count, max(a.count, b.count) < 4096 {
            if a.count < b.count {
                guard b.starts(with: a), join(left, &i, &a) else { return nil }
            } else {
                guard a.starts(with: b), join(right, &j, &b) else { return nil }
            }
        }
        return a == b ? (i + 1, j + 1) : nil
    }

    // Equal text can have moved inside a condition, loop or closure. Track the unmatched
    // delimiters on each side, excluding those belonging to literals and comments.
    private func balance(_ range: Range<Int>) -> Int {
        var depth = 0
        for line in lines[range] {
            var next = line.spans.lowerBound
            for (offset, unit) in line.text.utf16.enumerated() {
                let delta: Int
                switch unit {
                case 40, 91, 123: delta = 1
                case 41, 93, 125: delta = -1
                default: continue
                }
                while next < line.spans.upperBound, spans[next].end <= offset { next += 1 }
                if next < line.spans.upperBound, spans[next].start <= offset,
                    spans[next].token == .comment || spans[next].token == .string || spans[next].token == .property
                {
                    continue
                }
                depth += delta
            }
        }
        return depth
    }

    private func controlsNext(_ range: Range<Int>) -> Bool {
        guard let index = range.last else { return false }
        let text = lines[index].text.trimmingCharacters(in: .whitespaces)
        guard !text.hasSuffix("{"), !text.hasSuffix(";") else { return false }
        let keyword = text.prefix { $0.isLetter }
        return ["if", "else", "for", "while", "do", "with"].contains(String(keyword))
    }

    mutating func compare(_ edit: Range<Int>) -> [ReadingPlan.Pair]? {
        let mid = edit.first { lines[$0].kind == .added } ?? edit.upperBound
        let old = edit.lowerBound..<mid
        let new = mid..<edit.upperBound
        guard new.allSatisfy({ lines[$0].kind == .added }) else { return nil }
        if old.isEmpty || new.isEmpty {
            if edit.count >= 3, dialect.canFormat,
                edit.allSatisfy({
                    !lines[$0].isEmbedded && lines[$0].text.utf8.allSatisfy { $0 == 32 || $0 == 9 }
                })
            {
                add(
                    .blankLines, [edit], "Blank lines",
                    old.isEmpty ? "Only empty lines added" : "Only empty lines removed")
            } else if edit.count >= 3 {
                var start = edit.lowerBound
                while start < edit.upperBound {
                    let first = start
                    var count = 0
                    while start < edit.upperBound, let item = declaration(start, edit.upperBound) {
                        count += 1
                        start = item.range.upperBound
                    }
                    if count >= 3 {
                        add(
                            .imports, [first..<start], "\(count) imports \(old.isEmpty ? "added" : "removed")",
                            "Review the modules and bindings in source order", automatic: false)
                    }
                    start += 1
                }
            }
            return nil
        }
        let left = units(old)
        let right = units(new)
        guard let anchors = Self.anchors(left, right) else {
            if (left + right).allSatisfy({ $0.dependency != nil }) {
                add(
                    .imports, [edit], "Import order changed", "Review initialization order and bindings",
                    automatic: false)
            }
            return nil
        }
        var pairs: [ReadingPlan.Pair] = []
        var i = 0
        var j = 0
        var scopeDifference = 0
        var conditional = false
        var pending: (kind: ReadingGroup.Kind, left: Range<Int>, right: Range<Int>)?
        func flush(_ analysis: inout Self) {
            guard let part = pending else { return }
            pending = nil
            let (a, b) = (part.left, part.right)
            let ranges = [a, b]
            switch part.kind {
            case .imports:
                analysis.add(.imports, ranges, "Imports", "Same modules and bindings in the same declaration order")
            case .blankLines:
                analysis.add(.blankLines, ranges, "Blank lines", "Only whitespace on empty lines")
            case .formatting:
                let wraps = a.count != b.count
                analysis.add(
                    .formatting, ranges, wraps ? "Line wrapping" : "Formatting",
                    wraps ? "Same tokens across continuation lines" : "Same tokens with different spacing")
            case .relocation: break
            }
        }
        func advance(_ x: Int, _ y: Int, kind: ReadingGroup.Kind?, _ analysis: inout Self) {
            func span(_ units: [Unit], _ from: Int, _ to: Int, _ end: Int) -> Range<Int> {
                let first = from < units.count ? units[from].range.lowerBound : end
                let last = to < units.count ? units[to].range.lowerBound : end
                return first..<last
            }
            let a = span(left, i, x, old.upperBound)
            let b = span(right, j, y, new.upperBound)
            for offset in 0..<max(a.count, b.count) {
                pairs.append(
                    (offset < a.count ? a.lowerBound + offset : nil, offset < b.count ? b.lowerBound + offset : nil))
            }
            let identical =
                a.count == b.count
                && zip(a, b).allSatisfy { analysis.lines[$0].text.utf8.elementsEqual(analysis.lines[$1].text.utf8) }
            let sameScope = scopeDifference == 0 && !conditional
            conditional = false
            if kind == nil {
                scopeDifference += analysis.balance(b) - analysis.balance(a)
                conditional = analysis.controlsNext(a) || analysis.controlsNext(b)
            }
            if let kind, !identical, sameScope {
                if let last = pending, last.kind == kind {
                    pending = (kind, last.left.lowerBound..<a.upperBound, last.right.lowerBound..<b.upperBound)
                } else {
                    flush(&analysis)
                    pending = (kind, a, b)
                }
            } else {
                flush(&analysis)
            }
            (i, j) = (x, y)
        }
        for (x, y) in anchors + [(left.count, right.count)] {
            while i < x && j < y {
                if let a = left[i].key, a == right[j].key {
                    let kind: ReadingGroup.Kind =
                        left[i].dependency != nil ? .imports : a.isEmpty ? .blankLines : .formatting
                    advance(i + 1, j + 1, kind: kind, &self)
                } else if let ends = Self.rewrap(left[i..<x], right[j..<y]) {
                    advance(ends.0, ends.1, kind: .formatting, &self)
                } else {
                    advance(i + 1, j + 1, kind: nil, &self)
                }
            }
            if i < x || j < y { advance(x, y, kind: nil, &self) }
            if x < left.count {
                advance(x + 1, y + 1, kind: left[x].dependency == nil ? .formatting : .imports, &self)
            }
        }
        flush(&self)
        return pairs
    }

    // A move can change execution order. Keep both sites visible, even for an exact match.
    mutating func relocations(in edits: [Range<Int>]) {
        guard edits.count > 1 else { return }
        var candidates: [[UInt8]: [Range<Int>]] = [:]
        let occupied = Set(groups.flatMap { $0.ranges.flatMap { $0 } })
        for edit in edits where edit.count >= 3 && edit.count <= 500 {
            guard edit.allSatisfy({ lines[$0].kind == lines[edit.lowerBound].kind && !occupied.contains($0) }),
                edit.filter({ lines[$0].text.utf8.count > 8 }).count >= 2
            else { continue }
            let key = Array(lines[edit].map(\.text).joined(separator: "\n").utf8)
            candidates[key, default: []].append(edit)
        }
        for ranges in candidates.values where ranges.count == 2 {
            let a = lines[ranges[0].lowerBound]
            let b = lines[ranges[1].lowerBound]
            guard a.kind != b.kind else { continue }
            let old = max(a.old, b.old)
            let new = max(a.new, b.new)
            add(
                .relocation, ranges, "Moved from L\(old) to L\(new)",
                "Identical text in a new location. Check its scope and execution order.", automatic: false)
        }
    }
}
