import AppKit
import BetterGitCore

// Two versions of a document read as one, or a single one as it stands.
final class Manuscript: @unchecked Sendable {
    enum Kind: Sendable { case same, added, removed, changed }

    struct Piece: Equatable, Sendable {
        let kind: Kind
        // Counted in the old text for what was removed and in the new text for everything else.
        let range: Range<Int>
        // What came is set apart from what went, so that two words never read as one.
        var isApart = false
    }

    struct Entry: Sendable {
        var kind: Kind
        var old, new: Int?
        var pieces: [Piece] = []
        // What differs within a line of code from the line it stands for.
        var marks: [Range<Int>] = []
    }

    enum Stretch: Equatable, Sendable {
        case shown(Range<Int>)
        case gap(Range<Int>)
    }

    private static let context = 2

    let id: Int
    let old, new: [Leaf]
    let entries: [Entry]
    let isCompared: Bool

    init(old: [Leaf]?, new: [Leaf]?) {
        id = Diff.nextID()
        self.old = old ?? []
        self.new = new ?? []
        isCompared = old != nil && new != nil
        if let old, let new {
            entries = Self.compare(old, new)
        } else {
            entries = (old ?? new ?? []).indices.map {
                Entry(kind: .same, old: old == nil ? nil : $0, new: new == nil ? nil : $0)
            }
        }
    }

    func leaf(_ index: Int, side: Side? = nil) -> Leaf? {
        let entry = entries[index]
        switch side {
        case .left: return entry.old.map { old[$0] }
        case .right: return entry.new.map { new[$0] }
        case nil: return entry.new.map { new[$0] } ?? entry.old.map { old[$0] }
        }
    }

    // What an entry reads as when both versions are woven together.
    func words(_ index: Int) -> String {
        let entry = entries[index]
        guard entry.kind == .changed, let before = entry.old, let after = entry.new else {
            return leaf(index)?.plain ?? ""
        }
        return entry.pieces.map { piece in
            let source = piece.kind == .removed ? old[before].plain : new[after].plain
            let words = (source as NSString).substring(
                with: NSRange(location: piece.range.lowerBound, length: piece.range.count))
            return piece.isApart ? " " + words : words
        }.joined()
    }

    // Whether two neighbours belong to the same table or block of code.
    func isJoined(_ index: Int, side: Side? = nil) -> Bool {
        if let side {
            let (leaves, place) = side == .left ? (old, entries[index].old) : (new, entries[index].new)
            guard let place, place > 0 else { return false }
            return Self.isJoined(leaves, place)
        }
        guard index > 0, let above = leaf(index - 1), let below = leaf(index),
            above.kind == below.kind, below.kind == .code || below.kind == .row
        else { return false }
        let (first, second) = (entries[index - 1], entries[index])
        if first.new != nil, second.new != nil { return above.group == below.group }
        if let one = first.old, let two = second.old { return old[one].group == old[two].group }
        return true
    }

    private static func isJoined(_ leaves: [Leaf], _ index: Int) -> Bool {
        guard index > 0 else { return false }
        let (above, below) = (leaves[index - 1], leaves[index])
        return above.kind == below.kind && [.code, .row].contains(below.kind) && above.group == below.group
    }

    // Whether the version of one side goes on with the same table or block of code.
    func continues(_ index: Int, side: Side?) -> Bool {
        guard let side else { return entries.indices.contains(index + 1) && isJoined(index + 1) }
        let (leaves, place) = side == .left ? (old, entries[index].old) : (new, entries[index].new)
        guard let place, place + 1 < leaves.count else { return false }
        return Self.isJoined(leaves, place + 1)
    }

    // The entry that a line of the source was made into.
    func entry(at line: Int, _ side: Side) -> Int? {
        var found: Int?
        var nearest = 0
        for index in entries.indices {
            guard let lines = leaf(index, side: side)?.lines else { continue }
            if lines.lowerBound <= line, lines.lowerBound >= nearest { (found, nearest) = (index, lines.lowerBound) }
        }
        return found ?? (entries.isEmpty ? nil : 0)
    }

    func line(of index: Int) -> Int? {
        entries[index...].indices.lazy.compactMap { self.leaf($0, side: .right)?.lines?.lowerBound }.first
    }

    func scope(of index: Int) -> String? {
        for place in stride(from: index - 1, through: 0, by: -1) {
            if let leaf = leaf(place), case .heading = leaf.kind { return leaf.plain }
        }
        return nil
    }

    // Where each group of changes begins.
    var edits: [Int] {
        entries.indices.filter { entries[$0].kind != .same && ($0 == 0 || entries[$0 - 1].kind == .same) }
    }

    func stretches(revealed: IndexSet) -> [Stretch] {
        guard !entries.isEmpty else { return [] }
        guard isCompared, entries.contains(where: { $0.kind != .same }) else { return [.shown(entries.indices)] }
        var isShown = [Bool](repeating: false, count: entries.count)
        for index in entries.indices where entries[index].kind != .same {
            for near in max(0, index - Self.context)...min(entries.count - 1, index + Self.context) {
                isShown[near] = true
            }
        }
        for range in revealed.rangeView { for index in range.clamped(to: entries.indices) { isShown[index] = true } }
        var start = 0
        while start < entries.count {
            var end = start + 1
            while end < entries.count, isJoined(end) { end += 1 }
            if end - start > 1, isShown[start..<end].contains(true) {
                if end - start <= 24 {
                    for index in start..<end { isShown[index] = true }
                } else if leaf(start)?.kind == .row {
                    isShown[start] = true
                }
            }
            start = end
        }
        var result: [Stretch] = []
        start = 0
        while start < entries.count {
            let end = isShown[start...].firstIndex { $0 != isShown[start] } ?? entries.count
            if isShown[start] || end - start <= 2 {
                if case .shown(let last)? = result.last {
                    result[result.count - 1] = .shown(last.lowerBound..<end)
                } else {
                    result.append(.shown(start..<end))
                }
            } else {
                result.append(.gap(start..<end))
            }
            start = end
        }
        return result
    }
}

extension Manuscript {
    private static func compare(_ old: [Leaf], _ new: [Leaf]) -> [Entry] {
        let words = (old: Vocabulary(old), new: Vocabulary(new))
        var entries: [Entry] = []
        var (before, after) = (0, 0)
        func close(_ left: Int, _ right: Int) {
            entries += align(before..<left, after..<right, old, new, words)
        }
        for (left, right) in anchors(old.map(\.key), new.map(\.key)) {
            if left > before || right > after { close(left, right) }
            entries.append(Entry(kind: .same, old: left, new: right))
            (before, after) = (left + 1, right + 1)
        }
        close(old.count, new.count)
        return entries
    }

    // What both versions have, in order. A rewrite that is too large to be compared this way has nothing in common.
    private static func anchors(_ old: [Int], _ new: [Int]) -> [(Int, Int)] {
        var start = 0
        while start < min(old.count, new.count), old[start] == new[start] { start += 1 }
        var tail = 0
        while tail < min(old.count, new.count) - start, old[old.count - 1 - tail] == new[new.count - 1 - tail] {
            tail += 1
        }
        var result = (0..<start).map { ($0, $0) }
        let (left, right) = (old[start..<(old.count - tail)], new[start..<(new.count - tail)])
        let known = Set(left).intersection(right)
        let (first, second) = (
            left.indices.filter { known.contains(old[$0]) }, right.indices.filter { known.contains(new[$0]) }
        )
        if !known.isEmpty, first.count * second.count <= 16_000_000 {
            let difference = second.map { new[$0] }.difference(from: first.map { old[$0] })
            var (gone, fresh) = (Set<Int>(), Set<Int>())
            for change in difference {
                switch change {
                case .remove(let offset, _, _): gone.insert(offset)
                case .insert(let offset, _, _): fresh.insert(offset)
                }
            }
            result += zip(
                first.indices.filter { !gone.contains($0) }.map { first[$0] },
                second.indices.filter { !fresh.contains($0) }.map { second[$0] })
        }
        return result + (0..<tail).reversed().map { (old.count - 1 - $0, new.count - 1 - $0) }
    }

    // Finds the paragraphs that were rewritten rather than replaced, and keeps the order of both versions.
    private static func align(
        _ left: Range<Int>, _ right: Range<Int>, _ old: [Leaf], _ new: [Leaf],
        _ words: (old: Vocabulary, new: Vocabulary)
    ) -> [Entry] {
        var pairs: [(Int, Int)] = []
        func weigh(_ one: Int, _ two: Int) -> Double {
            likeness(old[one], words.old[one], new[two], words.new[two])
        }
        if left.count * right.count <= 6400 {
            var best = [[Double]](repeating: [Double](repeating: 0, count: right.count + 1), count: left.count + 1)
            var likes = best
            for one in stride(from: left.count - 1, through: 0, by: -1) {
                for two in stride(from: right.count - 1, through: 0, by: -1) {
                    let like = weigh(left.lowerBound + one, right.lowerBound + two)
                    likes[one][two] = like
                    let paired = like >= 0.4 ? like + best[one + 1][two + 1] : 0
                    best[one][two] = max(paired, best[one + 1][two], best[one][two + 1])
                }
            }
            var (one, two) = (0, 0)
            while one < left.count, two < right.count {
                if likes[one][two] >= 0.4, best[one][two] == likes[one][two] + best[one + 1][two + 1] {
                    pairs.append((left.lowerBound + one, right.lowerBound + two))
                    (one, two) = (one + 1, two + 1)
                } else if best[one][two] == best[one + 1][two] {
                    one += 1
                } else {
                    two += 1
                }
            }
        } else {
            pairs = zip(left, right).filter { weigh($0, $1) >= 0.4 }
        }
        var entries: [Entry] = []
        var (before, after) = (left.lowerBound, right.lowerBound)
        // Lines that go on with the code or the table above come before anything that stands on its own.
        func rest(of leaves: [Leaf], _ range: Range<Int>) -> Int {
            range.first { !isJoined(leaves, $0) } ?? range.upperBound
        }
        func alone(_ one: Int, _ two: Int) {
            let ends = (rest(of: old, before..<one), rest(of: new, after..<two))
            for (left, right) in [(before..<ends.0, after..<ends.1), (ends.0..<one, ends.1..<two)] {
                entries += left.map { Entry(kind: .removed, old: $0) }
                entries += right.map { Entry(kind: .added, new: $0) }
            }
            (before, after) = (one, two)
        }
        for (one, two) in pairs {
            alone(one, two)
            let pieces =
                old[one].kind == .row
                ? weave(old[one].cells.map(\.string), new[two].cells.map(\.string))
                : weave(old[one].plain, words.old[one], new[two].plain, words.new[two], isCode: old[one].kind == .code)
            if old[one].kind == .code {
                entries.append(Entry(kind: .removed, old: one, marks: pieces.ranges(of: .removed)))
                entries.append(Entry(kind: .added, new: two, marks: pieces.ranges(of: .added)))
            } else {
                entries.append(Entry(kind: .changed, old: one, new: two, pieces: pieces))
            }
            (before, after) = (one + 1, two + 1)
        }
        alone(left.upperBound, right.upperBound)
        return gathered(entries, old, new)
    }

    // Lines of code read like a diff: what went away, then what came.
    private static func gathered(_ entries: [Entry], _ old: [Leaf], _ new: [Leaf]) -> [Entry] {
        func isCode(_ entry: Entry) -> Bool {
            entry.kind != .changed && (entry.new.map { new[$0] } ?? entry.old.map { old[$0] })?.kind == .code
        }
        var result: [Entry] = []
        var index = 0
        while index < entries.count {
            guard isCode(entries[index]) else {
                result.append(entries[index])
                index += 1
                continue
            }
            let end = entries[index...].firstIndex { !isCode($0) } ?? entries.count
            let run = entries[index..<end]
            result += run.filter { $0.kind == .removed } + run.filter { $0.kind == .added }
            index = end
        }
        return result
    }

    private static func likeness(_ old: Leaf, _ before: [Word], _ new: Leaf, _ after: [Word]) -> Double {
        func family(_ kind: Leaf.Kind) -> Leaf.Kind { if case .heading = kind { .text } else { kind } }
        guard family(old.kind) == family(new.kind) else { return 0 }
        if old.plain == new.plain { return 1 }
        var counts: [Int: Int] = [:]
        var (first, second, shared) = (0, 0, 0)
        for word in before where !word.isBlank {
            counts[word.hash, default: 0] += 1
            first += word.range.count
        }
        for word in after where !word.isBlank {
            second += word.range.count
            if let count = counts[word.hash], count > 0 {
                counts[word.hash] = count - 1
                shared += word.range.count
            }
        }
        guard first + second > 0 else { return 0 }
        let likeness = Double(2 * shared) / Double(first + second)
        let isSameRow =
            old.kind == .row && old.cells.first?.length != 0 && old.cells.first?.string == new.cells.first?.string
        return isSameRow ? max(likeness, 0.5) : likeness
    }

    // The cells of a row are compared each with its own, so what changes in one stays in its column.
    private static func weave(_ old: [String], _ new: [String]) -> [Piece] {
        var pieces: [Piece] = []
        var (left, right) = (0, 0)
        for column in 0..<max(old.count, new.count) {
            let (before, after) = (old[safe: column] ?? "", new[safe: column] ?? "")
            if column > 0 {
                pieces.append(
                    column < new.count
                        ? Piece(kind: .same, range: right..<(right + 1))
                        : Piece(kind: .removed, range: left..<(left + 1)))
                if column < old.count { left += 1 }
                if column < new.count { right += 1 }
            }
            for var piece in weave(before, Word.split(before), after, Word.split(after), isCode: false)
            where !piece.range.isEmpty {
                let start = piece.kind == .removed ? left : right
                piece = Piece(
                    kind: piece.kind, range: (piece.range.lowerBound + start)..<(piece.range.upperBound + start),
                    isApart: piece.isApart)
                pieces.append(piece)
            }
            (left, right) = (left + before.utf16.count, right + after.utf16.count)
        }
        return pieces
    }

    private static func weave(_ old: String, _ before: [Word], _ new: String, _ after: [Word], isCode: Bool) -> [Piece]
    {
        if old == new { return [Piece(kind: .same, range: 0..<new.utf16.count)] }
        var groups: [(old: Range<Int>, new: Range<Int>)] = []
        var (one, two) = (0, 0)
        for (left, right) in anchors(before.map(\.hash), after.map(\.hash)) + [(before.count, after.count)] {
            if left > one || right > two { groups.append((one..<left, two..<right)) }
            (one, two) = (left + 1, right + 1)
        }
        // Words that changed on both sides of a space read as one change, and so do the parts of a number or a
        // compound word, which make no sense in halves.
        let compounds = isCode ? nil : (old: Word.compounds(before), new: Word.compounds(after))
        func isBound(_ left: Range<Int>, _ right: Range<Int>) -> Bool {
            guard let compounds, left.lowerBound >= 0, right.lowerBound >= 0, left.upperBound < before.count,
                right.upperBound < after.count
            else { return false }
            return compounds.old[left.lowerBound] == compounds.old[left.upperBound]
                && compounds.new[right.lowerBound] == compounds.new[right.upperBound]
        }
        var joined: [(old: Range<Int>, new: Range<Int>)] = []
        for group in groups {
            if let last = joined.last,
                after[last.new.upperBound..<group.new.lowerBound].allSatisfy(\.isBlank)
                    || isBound(
                        (last.old.upperBound - 1)..<group.old.lowerBound,
                        (last.new.upperBound - 1)..<group.new.lowerBound)
            {
                joined[joined.count - 1] = (
                    last.old.lowerBound..<group.old.upperBound, last.new.lowerBound..<group.new.upperBound
                )
            } else {
                joined.append(group)
            }
        }
        for index in joined.indices {
            var (left, right) = joined[index]
            guard !left.isEmpty, !right.isEmpty else { continue }
            let floor = index > 0 ? joined[index - 1].new.upperBound : 0
            let ceiling = index + 1 < joined.count ? joined[index + 1].new.lowerBound : after.count
            while right.lowerBound > floor,
                isBound((left.lowerBound - 1)..<left.lowerBound, (right.lowerBound - 1)..<right.lowerBound)
            {
                (left, right) = ((left.lowerBound - 1)..<left.upperBound, (right.lowerBound - 1)..<right.upperBound)
            }
            while right.upperBound < ceiling,
                isBound((left.upperBound - 1)..<left.upperBound, (right.upperBound - 1)..<right.upperBound)
            {
                (left, right) = (left.lowerBound..<(left.upperBound + 1), right.lowerBound..<(right.upperBound + 1))
            }
            joined[index] = (left, right)
        }
        func extent(_ words: [Word], _ range: Range<Int>) -> Range<Int> {
            guard let first = words[range].first, let last = words[range].last else { return 0..<0 }
            return first.range.lowerBound..<last.range.upperBound
        }
        var pieces: [Piece] = []
        var cursor = 0
        for group in joined {
            let start =
                group.new.lowerBound < after.count ? after[group.new.lowerBound].range.lowerBound : new.utf16.count
            if start > cursor { pieces.append(Piece(kind: .same, range: cursor..<start)) }
            if !group.old.isEmpty { pieces.append(Piece(kind: .removed, range: extent(before, group.old))) }
            if !group.new.isEmpty {
                let isApart =
                    !group.old.isEmpty && !before[group.old.upperBound - 1].isBlank
                    && !after[group.new.lowerBound].isBlank
                pieces.append(Piece(kind: .added, range: extent(after, group.new), isApart: isApart))
            }
            cursor = group.new.isEmpty ? start : extent(after, group.new).upperBound
        }
        if cursor < new.utf16.count { pieces.append(Piece(kind: .same, range: cursor..<new.utf16.count)) }
        return pieces
    }
}

extension [Manuscript.Piece] {
    func ranges(of kind: Manuscript.Kind) -> [Range<Int>] { filter { $0.kind == kind }.map(\.range) }
}

private struct Word {
    let range: Range<Int>
    let hash: Int
    let family: Int
    let first, last: UInt16
    var isBlank: Bool { family == 2 }

    // Numbers the words so that those which make up one, such as a time or a version, share theirs.
    static func compounds(_ words: [Word]) -> [Int] {
        func isDigit(_ unit: UInt16) -> Bool { (48...57).contains(unit) }
        func isLink(_ index: Int) -> Bool {
            guard index > 0, index + 1 < words.count, words[index].family == 0, words[index - 1].family == 1,
                words[index + 1].family == 1
            else { return false }
            switch words[index].first {
            case 0x2D, 0x2E, 0x3A, 0x27, 0x2019: return true
            case 0x2C: return isDigit(words[index - 1].last) && isDigit(words[index + 1].first)
            default: return false
            }
        }
        var result: [Int] = []
        for index in words.indices {
            let goesOn = isLink(index) || index > 0 && isLink(index - 1)
            result.append(goesOn ? result[index - 1] : index)
        }
        return result
    }

    static func split(_ text: String) -> [Word] {
        let units = Array(text.utf16)
        var words: [Word] = []
        func append(_ range: Range<Int>, _ family: Int) {
            var hasher = Hasher()
            for unit in units[range] { hasher.combine(unit) }
            words.append(
                Word(
                    range: range, hash: hasher.finalize(), family: family, first: units[range.lowerBound],
                    last: units[range.upperBound - 1]))
        }
        func kind(_ unit: UInt16) -> Int {
            if Writing.isIdeograph(unit) { return 3 }
            if unit <= 32 || unit == 0xA0 || unit == 0x3000 { return 2 }
            let isWord =
                (48...57).contains(unit) || (97...122).contains(unit | 32) || unit == 95
                || unit >= 128 && !(0x2000...0x206F).contains(unit) && !(0x3000...0x303F).contains(unit)
                    && !(0xFF00...0xFFEF).contains(unit)
            return isWord ? 1 : 0
        }
        var start = 0
        while start < units.count {
            let family = kind(units[start])
            let end = family == 0 ? start + 1 : units[start...].firstIndex { kind($0) != family } ?? units.count
            if family == 3 {
                // Nothing separates words of Chinese or Japanese, so the system says where they are.
                let run = String(decoding: units[start..<end], as: UTF16.self) as CFString
                let whole = CFRange(location: 0, length: end - start)
                let tokenizer = CFStringTokenizerCreate(nil, run, whole, kCFStringTokenizerUnitWord, nil)
                var cursor = 0
                while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
                    let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                    if token.location > cursor { append((start + cursor)..<(start + token.location), family) }
                    cursor = token.location + token.length
                    append((start + token.location)..<(start + cursor), family)
                }
                if cursor < end - start { append((start + cursor)..<end, family) }
            } else {
                append(start..<end, family)
            }
            start = end
        }
        return words
    }
}

// The words of each leaf, found when they are first compared.
private final class Vocabulary {
    private let leaves: [Leaf]
    private var known: [Int: [Word]] = [:]

    init(_ leaves: [Leaf]) { self.leaves = leaves }

    subscript(_ index: Int) -> [Word] {
        if let words = known[index] { return words }
        let words = Word.split(leaves[index].plain)
        known[index] = words
        return words
    }
}
