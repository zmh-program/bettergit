import BetterGitCore
import Foundation
import Synchronization

struct Line: Sendable {
    enum Kind: UInt8, Sendable { case context, removed, added }

    let kind: Kind
    let old, new: Int
    let text: String
    let columns: Int
    var isEmbedded = false
    var spans = 0..<0
    var marks: [Range<Int>] = []
}

final class Diff: Sendable {
    private static let counter = Atomic(0)

    static func nextID() -> Int { counter.add(1, ordering: .relaxed).newValue }

    let id = nextID()
    let lines: [Line]
    let spans: [Span]
    let edits: [Range<Int>]
    let hunks: [Int]
    let groups: [ReadingGroup]
    private let alignment: [Int: [ReadingPlan.Pair]]

    func pairs(in edit: Range<Int>) -> [ReadingPlan.Pair] {
        alignment[edit.lowerBound] ?? ReadingPlan.pairs(lines, in: edit)
    }

    let digits: Int
    let isPatch, isTruncated: Bool
    // Whether the lines hold both versions of the file from beginning to end.
    let isWhole: Bool

    private init(_ builder: Builder, isPatch: Bool, isTruncated: Bool) {
        var lines = builder.lines
        var edits: [Range<Int>] = []
        let breaks = Set(builder.hunks)
        var index = 0
        while index < lines.count {
            guard lines[index].kind != .context else {
                index += 1
                continue
            }
            let start = index
            while index < lines.count, lines[index].kind != .context, index == start || !breaks.contains(index) {
                index += 1
            }
            edits.append(start..<index)
        }
        let spans = builder.lexer?.spans ?? []
        let plan = ReadingPlan(
            path: builder.path, lines: lines, spans: spans, edits: edits, isPatch: isPatch,
            complete: !isTruncated && !builder.isClipped && breaks.isEmpty && builder.isIntact)
        groups = plan.groups
        alignment = plan.alignment
        var mechanical = IndexSet()
        for group in groups where group.isAutomatic {
            for range in group.ranges { mechanical.insert(integersIn: range) }
        }
        for edit in edits where !Task.isCancelled {
            guard
                lines[edit.lowerBound].kind != lines[edit.upperBound - 1].kind || plan.alignment[edit.lowerBound] != nil
            else { continue }
            let pairs = plan.alignment[edit.lowerBound] ?? ReadingPlan.pairs(lines, in: edit)
            Emphasis.apply(to: &lines, pairs: pairs, mechanical: mechanical)
        }
        self.lines = lines
        self.spans = spans
        self.edits = edits
        self.hunks = builder.hunks
        self.digits = String(max(builder.old, builder.new, 1)).count
        self.isPatch = isPatch
        self.isTruncated = isTruncated
        isWhole = !isTruncated && !builder.isClipped && builder.hunks.isEmpty && lines.count < 10_000
    }

    func reads(like other: Diff) -> Bool {
        isPatch == other.isPatch && isWhole == other.isWhole && isTruncated == other.isTruncated
            && lines.elementsEqual(other.lines) {
                $0.kind == $1.kind && $0.old == $1.old && $0.new == $1.new && $0.text == $1.text
            }
    }

    func source(_ side: Side) -> String {
        let hidden: Line.Kind = side == .left ? .added : .removed
        return lines.lazy.filter { $0.kind != hidden }.map(\.text).joined(separator: "\n")
    }

    convenience init(patch: String, path: String, isTruncated: Bool = false) {
        var builder = Builder(path)
        var patch = patch
        patch.withUTF8 { builder.read(patch: $0) }
        self.init(builder, isPatch: true, isTruncated: isTruncated)
    }

    convenience init(file: String, path: String, isTruncated: Bool = false) {
        var builder = Builder(path)
        var file = file
        file.withUTF8 { bytes in
            var cursor = 0
            while let range = Builder.line(in: bytes, &cursor) { builder.append(.context, bytes[range]) }
        }
        self.init(builder, isPatch: false, isTruncated: isTruncated)
    }

    @concurrent static func read(patch: String, path: String, isTruncated: Bool = false) async -> Diff {
        Diff(patch: patch, path: path, isTruncated: isTruncated)
    }

    @concurrent static func read(file: String, path: String, isTruncated: Bool = false) async -> Diff {
        Diff(file: file, path: path, isTruncated: isTruncated)
    }

    // Walks up to the nearest less indented line that declares something.
    func scope(of index: Int) -> String? {
        guard let first = lines[index...].prefix(40).first(where: { !$0.text.allSatisfy(\.isWhitespace) }) else {
            return nil
        }
        var limit = first.text.prefix(while: \.isWhitespace).count
        for line in lines[..<index].reversed() where limit > 0 {
            guard line.kind != .removed, let start = line.text.firstIndex(where: { !$0.isWhitespace }) else { continue }
            let indent = line.text.distance(from: line.text.startIndex, to: start)
            guard indent < limit else { continue }
            limit = indent
            let body = line.text[start...]
            let words = body.split(maxSplits: 6, whereSeparator: { !$0.isLetter && $0 != "_" }).map(String.init)
            if !Self.declarations.isDisjoint(with: words) { return String(body.prefix(120)) }
        }
        return nil
    }

    private static let declarations: Set<String> = [
        "func", "function", "def", "fn", "class", "struct", "enum", "protocol", "interface", "extension", "impl",
        "trait", "actor",
        "type", "const", "let", "var", "module", "namespace", "export", "object", "public", "private", "static", "void",
        "sub",
    ]
}

private struct Builder {
    private static let longest = 4096
    private static let shown = 2000

    let path: String
    var isIntact = true
    var lines: [Line] = []
    var hunks: [Int] = []
    var lexer: Lexer?
    private(set) var old = 0, new = 0
    private(set) var isClipped = false
    private var before: [Lexer.Frame] = [], after: [Lexer.Frame] = []

    init(_ path: String) {
        self.path = path
        lexer = Language.detect(path).map(Lexer.init)
    }

    static func line(in bytes: UnsafeBufferPointer<UInt8>, _ cursor: inout Int) -> Range<Int>? {
        guard cursor < bytes.count, let base = bytes.baseAddress else { return nil }
        let start = cursor
        let end =
            memchr(base + start, 10, bytes.count - start).map {
                base.distance(to: $0.assumingMemoryBound(to: UInt8.self))
            } ?? bytes.count
        cursor = end + 1
        return start..<(end > start && bytes[end - 1] == 13 ? end - 1 : end)
    }

    mutating func read(patch bytes: UnsafeBufferPointer<UInt8>) {
        var cursor = 0
        while let range = Self.line(in: bytes, &cursor) {
            guard let header = Self.header(bytes[range]) else {
                if bytes[range].first == 92 { isIntact = false }
                continue
            }
            if !lines.isEmpty || header.old > 1 || header.new > 1 { hunks.append(lines.count) }
            old = max(header.old - 1, 0)
            new = max(header.new - 1, 0)
            before = []
            after = []
            var removed = header.removed
            var added = header.added
            while removed > 0 || added > 0, let range = Self.line(in: bytes, &cursor) {
                if cursor >= 2, cursor <= bytes.count, bytes[cursor - 2] == 13 { isIntact = false }
                let body = bytes[range].dropFirst()
                switch bytes[range].first {
                case UInt8(ascii: "-"):
                    append(.removed, body)
                    removed -= 1
                case UInt8(ascii: "+"):
                    append(.added, body)
                    added -= 1
                case UInt8(ascii: "\\"): isIntact = false
                default:
                    if bytes[range].first != 32 { isIntact = false }
                    append(.context, body)
                    removed -= 1
                    added -= 1
                }
            }
            if removed != 0 || added != 0 { isIntact = false }
        }
    }

    mutating func append(_ kind: Line.Kind, _ bytes: Slice<UnsafeBufferPointer<UInt8>>) {
        if kind != .added { old += 1 }
        if kind != .removed { new += 1 }
        var text: String
        if bytes.count > 4000 || bytes.last == 92 { isIntact = false }
        if bytes.count > Self.longest {
            isClipped = true
            text =
                String(decoding: bytes.prefix(Self.shown), as: UTF8.self)
                + " … \(bytes.count - Self.shown) more bytes on this line"
        } else {
            text = String(decoding: bytes, as: UTF8.self)
        }
        text.makeContiguousUTF8()
        var line = Line(
            kind: kind, old: kind == .added ? 0 : old, new: kind == .removed ? 0 : new, text: text,
            columns: Cells.count(text))
        line.isEmbedded = kind == .removed ? !before.isEmpty : !after.isEmpty
        switch kind {
        case .removed: line.spans = lexer?.scan(text, &before) ?? 0..<0
        case .added: line.spans = lexer?.scan(text, &after) ?? 0..<0
        case .context:
            let isShared = before == after
            if !isShared { _ = lexer?.scan(text, &before) }
            line.spans = lexer?.scan(text, &after) ?? 0..<0
            if isShared { before = after }
        }
        if kind == .removed ? !before.isEmpty : !after.isEmpty { line.isEmbedded = true }
        lines.append(line)
    }

    private static func header(_ bytes: Slice<UnsafeBufferPointer<UInt8>>) -> (
        old: Int, removed: Int, new: Int, added: Int
    )? {
        guard bytes.starts(with: "@@ -".utf8) else { return nil }
        var numbers: [Int] = []
        var hasCount = [false, false]
        var side = 0
        var value: Int?
        for byte in bytes.dropFirst(4) {
            switch byte {
            case 48...57:
                guard (value ?? 0) <= Int(Int32.max) else { return nil }
                value = (value ?? 0) * 10 + Int(byte - 48)
            case UInt8(ascii: ","):
                numbers.append(value ?? 0)
                value = nil
                hasCount[side] = true
            case UInt8(ascii: "+"): side = 1
            case UInt8(ascii: " "):
                if let number = value {
                    numbers.append(number)
                    if !hasCount[side] { numbers.append(1) }
                    value = nil
                }
            case UInt8(ascii: "@"):
                return numbers.count == 4 ? (numbers[0], numbers[1], numbers[2], numbers[3]) : nil
            default: return nil
            }
        }
        return nil
    }
}

enum Emphasis {
    private struct Word {
        let units: ArraySlice<UInt16>
        var range: Range<Int> { units.indices }
        let isBlank: Bool
    }

    static func apply(to lines: inout [Line], pairs: [ReadingPlan.Pair], mechanical: IndexSet) {
        var budget = 200
        for case (let left?, let right?) in pairs {
            if pairs.count > 200 && mechanical.contains(left) { continue }
            guard budget > 0 else { break }
            budget -= 1
            guard let marks = compare(lines[left].text, lines[right].text) else { continue }
            lines[left].marks = marks.0
            lines[right].marks = marks.1
        }
    }

    static func compare(_ old: String, _ new: String) -> ([Range<Int>], [Range<Int>])? {
        guard old.utf8.count < 1000, new.utf8.count < 1000 else { return nil }
        let left = words(old)
        let right = words(new)
        var start = 0
        while start < min(left.count, right.count), left[start].units == right[start].units { start += 1 }
        var tail = 0
        while tail < min(left.count, right.count) - start,
            left[left.count - 1 - tail].units == right[right.count - 1 - tail].units
        {
            tail += 1
        }
        let before = left[start..<(left.count - tail)]
        let after = right[start..<(right.count - tail)]
        var removed = Array(before.indices)
        var inserted = Array(after.indices)
        if before.count * after.count < 40_000 {
            let difference = after.map(\.units).difference(from: before.map(\.units))
            removed = difference.removals.map {
                if case .remove(let offset, _, _) = $0 { offset + start } else { start }
            }
            inserted = difference.insertions.map {
                if case .insert(let offset, _, _) = $0 { offset + start } else { start }
            }
        }
        func size(_ words: some Sequence<Word>) -> Int { words.reduce(0) { $0 + ($1.isBlank ? 0 : $1.range.count) } }
        let total = max(size(left), size(right))
        let kept = min(size(left) - size(removed.map { left[$0] }), size(right) - size(inserted.map { right[$0] }))
        guard total > 0, Double(kept) / Double(total) >= 0.35 else { return nil }
        return (merge(removed.map { left[$0] }), merge(inserted.map { right[$0] }))
    }

    private static func merge(_ words: [Word]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for word in words {
            if let last = result.last, word.range.lowerBound == last.upperBound {
                result[result.count - 1] = last.lowerBound..<word.range.upperBound
            } else {
                result.append(word.range)
            }
        }
        return result
    }

    private static func words(_ text: String) -> [Word] {
        var result: [Word] = []
        var start = 0
        var index = 0
        let units = Array(text.utf16)
        var kind = 0
        func close() {
            if index > start { result.append(Word(units: units[start..<index], isBlank: kind == 2)) }
        }
        for unit in units {
            let isWord =
                (unit >= 48 && unit <= 57) || (unit | 32 >= 97 && unit | 32 <= 122) || unit == 95 || unit >= 128
            let next = isWord ? 1 : unit <= 32 ? 2 : 3
            if next != kind || next == 3 {
                close()
                start = index
                kind = next
            }
            index += 1
        }
        close()
        return result
    }
}

enum Cells {
    static let tab = 4

    struct Wrap: Equatable, Sendable {
        var starts = [0]
        var hang = 0
    }

    static func count(_ text: String) -> Int {
        var columns = 0
        for byte in text.utf8 {
            guard byte < 128 else { return text.unicodeScalars.reduce(0) { advance($0, $1) } }
            columns += byte == 9 ? tab - columns % tab : 1
        }
        return columns
    }

    static func wrap(_ line: Line, limit: Int) -> Wrap {
        guard line.columns > limit else { return Wrap() }
        var indent = 0
        for unit in line.text.utf8 {
            guard unit == 32 || unit == 9 else { break }
            indent += unit == 9 ? tab - indent % tab : 1
        }
        var result = Wrap(hang: min(indent + 2, limit / 2))
        var column = 0
        var offset = 0
        var opportunity: (offset: Int, column: Int)?
        for scalar in line.text.unicodeScalars {
            let next = advance(column, scalar)
            if next > limit, offset > result.starts[result.starts.count - 1] {
                let split = opportunity ?? (offset, column)
                result.starts.append(split.offset)
                column = result.hang + column - split.column
                opportunity = nil
            }
            column = advance(column, scalar)
            offset += scalar.utf16.count
            if column > limit / 2, !scalar.properties.isAlphabetic, scalar != "_", scalar.properties.numericType == nil
            {
                opportunity = (offset, column)
            }
        }
        return result
    }

    private static func advance(_ column: Int, _ scalar: Unicode.Scalar) -> Int {
        switch scalar.value {
        case 9: column + tab - column % tab
        case 0..<0x300: column + 1
        case 0x300...0x36F, 0x200B...0x200F, 0xFE00...0xFE0F, 0x1F3FB...0x1F3FF: column
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60,
            0xFFE0...0xFFE6, 0x20000...0x3FFFD:
            column + 2
        case 0x1F000...0x1FAFF: column + 3
        default: column + 1
        }
    }
}
