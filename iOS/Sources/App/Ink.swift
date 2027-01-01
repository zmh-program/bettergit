import CoreText
import UIKit

// One line of code, ready to be set at any width.
struct Ink: Sendable {
    let kind: LineKind
    let old, new: Int?
    // What the file holds, for copying.
    let source: String
    // What is drawn. It has one unit for each unit of the source, so spans and marks fit both.
    let text: String
    let count: Int
    // The blanks the line starts with, in units and in levels of indentation.
    let indent: Int
    let depth: CGFloat
    let isPlain: Bool
    // Where the words end of a line that is otherwise drawn out of one character. What follows them is not worth
    // another row.
    let rule: Int?
    // Where a line that is too long to stand among the others is cut, and an offer to read all of it begins.
    let cut: Int?
    let spans: [Span]
    var marks: [Range<Int>] = []
    var isDiscussed = false
    // What was looked for, and the one of them that the page went to.
    var finds: [Range<Int>] = []
    var find: Range<Int>?

    var number: Int? { kind == .deletion ? old : new }

    // What is longer was written by a tool. Its beginning tells what it is.
    static let longest = 1200

    init(
        _ source: String, kind: LineKind, old: Int?, new: Int?, unit: Int,
        scan: (String) -> [Span] = { _ in [] }
    ) {
        (self.kind, self.old, self.new, self.source) = (kind, old, new, source)
        let shown = Self.legible(source, limit: Self.longest)
        isPlain = shown.isPlain && !shown.isCut
        cut = shown.isCut ? shown.text.utf16.count : nil
        text = shown.isCut ? shown.text + " … Read all \(source.utf16.count.grouped) characters" : shown.text
        count = text.utf16.count
        var (tabs, blanks) = (0, 0)
        for byte in source.utf8 {
            if byte == 9 { tabs += 1 } else if byte == 32 { blanks += 1 } else { break }
        }
        indent = min(tabs + blanks, count)
        depth = CGFloat(tabs) + CGFloat(blanks) / CGFloat(unit)
        let drawn = count - indent
        let isRule =
            isPlain && drawn > 30
            && [45, 61, 42, 35, 95, 47, 126].contains { (mark: UInt8) in
                shown.text.utf8.count { $0 == mark } * 10 >= drawn * 7
            }
        rule =
            isRule
            ? (Array(shown.text.utf8).lastIndex { (48...57).contains($0) || (97...122).contains($0 | 32) } ?? -1) + 1
            : nil
        // Tabs separate words in the source, so that is what the lexer reads.
        spans = scan(source.utf16.count == count ? source : shown.text)
    }

    // Controls that reorder or hide text would let a line read differently from how it runs. They are shown.
    static func legible(_ source: String, limit: Int) -> (text: String, isPlain: Bool, isCut: Bool) {
        var bytes = 0
        var isClean = true
        var isPlain = true
        for byte in source.utf8 {
            bytes += 1
            if byte > 126 { (isClean, isPlain) = (false, false) }
            if byte < 32 { isClean = false }
        }
        if isClean, bytes <= limit { return (source, true, false) }
        var text = ""
        text.reserveCapacity(bytes / 3 <= limit ? bytes : limit * 3)
        var units = 0
        for scalar in source.unicodeScalars {
            if units >= limit { return (text, isPlain, true) }
            units += scalar.utf16.count
            switch scalar.value {
            case 9: text += " "
            case 13 where units == source.utf16.count: break
            case 0..<32, 127, 0x200B, 0x200E, 0x200F, 0x202A...0x202E, 0x2060, 0x2066...0x2069, 0xFEFF:
                text += "\u{FFFD}"
                isPlain = false
            default: text.unicodeScalars.append(scalar)
            }
        }
        return (text, isPlain, false)
    }

    // The name that a place in the line belongs to.
    func word(at index: Int) -> String? {
        let units = Array(text.utf16.prefix(cut ?? count))
        func isName(_ index: Int) -> Bool {
            guard let unit = units[safe: index] else { return false }
            return (48...57).contains(unit) || (97...122).contains(unit | 32) || unit == 95 || unit == 36 || unit > 127
        }
        guard let middle = [index, index - 1].first(where: isName) else { return nil }
        let first = (0..<middle).reversed().prefix(while: isName).last ?? middle
        let last = (middle..<units.count).prefix(while: isName).last ?? middle
        let word = String(decoding: units[first...last], as: UTF16.self)
        return word.count > 1 && word.contains(where: \.isLetter) ? word : nil
    }

    // How many spaces make one level in a file, which is what most of its lines are a multiple of.
    static func unit(of lines: some Sequence<String>) -> Int {
        var counts: [Int] = []
        for line in lines {
            let blanks = line.utf8.prefix { $0 == 32 }.count
            // The body of a block comment is set off by one more space.
            guard blanks > 1, let first = line.utf8.dropFirst(blanks).first, first != 42 else { continue }
            counts.append(blanks)
            if counts.count == 400 { break }
        }
        guard !counts.isEmpty else { return 4 }
        return [8, 4, 3].first { unit in counts.count { $0 % unit == 0 } * 100 >= counts.count * 85 } ?? 2
    }
}

// Colours the two sides of a change in one pass, each with what is still open on it.
struct Inker {
    private var lexer: Lexer?
    private var before: [Lexer.Frame] = []
    private var after: [Lexer.Frame] = []
    let unit: Int

    init(path: String, unit: Int) {
        lexer = Language.detect(path).map(Lexer.init)
        self.unit = unit
    }

    // A hunk can start inside a block comment, which shows by the comment ending without having begun.
    mutating func begin(_ lines: some Sequence<String>) {
        (before, after) = ([], [])
        guard let block = lexer?.language.blocks.first else { return }
        let open = String(decoding: block.open, as: UTF16.self)
        let close = String(decoding: block.close, as: UTF16.self)
        guard open != close else { return }
        for (index, line) in lines.enumerated() {
            if index == 0, open == "/*", line.drop(while: \.isWhitespace).hasPrefix("* ") {
                before = [.comment(0, depth: 1)]
                break
            }
            let start = line.range(of: open)
            if let end = line.range(of: close), start.map({ end.lowerBound < $0.lowerBound }) ?? true {
                before = [.comment(0, depth: 1)]
                break
            }
            if start != nil { break }
        }
        after = before
    }

    mutating func ink(_ text: String, kind: LineKind, old: Int?, new: Int?) -> Ink {
        Ink(text, kind: kind, old: old, new: new, unit: unit) { scan($0, kind) }
    }

    private mutating func scan(_ text: String, _ kind: LineKind) -> [Span] {
        guard lexer != nil else { return [] }
        let range: Range<Int>
        switch kind {
        case .deletion: range = lexer!.scan(text, &before)
        case .addition: range = lexer!.scan(text, &after)
        default:
            let isShared = before == after
            if !isShared { _ = lexer!.scan(text, &before) }
            range = lexer!.scan(text, &after)
            if isShared { before = after }
        }
        return Array(lexer!.spans[range])
    }
}

// How code is set on a page of some width. Every number follows from the size of the text, so the height of a line is
// known without drawing it and a jump to any line lands exactly.
struct Setting: Equatable, Sendable {
    static let sizes: ClosedRange<CGFloat> = 8...34
    // Fewer columns than these beside the numbers, and the numbers give way to the code.
    private static let comfortable: CGFloat = 36

    let size, width: CGFloat
    let digits: Int
    let advance: CGFloat
    let showsNumbers: Bool
    let gutter: CGFloat
    // How far one level of indentation goes. It is less than in the file, as a narrow page has no room for blanks.
    let step: CGFloat
    let leading, tight: CGFloat
    let numberSize: CGFloat
    private let numberAdvance: CGFloat

    static let margin: CGFloat = 8

    init(size: CGFloat, width: CGFloat, digits: Int) {
        (self.size, self.width, self.digits) = (size, width, digits)
        advance = Self.advance(UIFont.monospacedSystemFont(ofSize: size, weight: .regular))
        numberSize = (size * 0.8).rounded()
        numberAdvance = Self.advance(UIFont.monospacedDigitSystemFont(ofSize: numberSize, weight: .regular))
        let bare = Self.margin + advance + 5
        let full = bare + CGFloat(digits) * numberAdvance + 4
        showsNumbers = (width - full - Self.margin) / advance >= Self.comfortable
        gutter = showsNumbers ? full : bare
        step = advance * 1.5
        leading = (size * 1.48).rounded()
        // The rows of one line stand closer together than the lines do.
        tight = (size * 1.3).rounded()
    }

    private static func advance(_ font: UIFont) -> CGFloat {
        var character: UniChar = 48
        var glyph = CGGlyph()
        CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        return CGFloat(CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1))
    }

    var font: UIFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    func start(of ink: Ink) -> CGFloat { gutter + min(ink.depth * step, (width - gutter) * 0.4) }

    func height(rows: Int) -> CGFloat { leading + CGFloat(rows - 1) * tight }

    // Where the rows after the first one begin.
    func breaks(_ ink: Ink) -> [Int] {
        let room = width - Self.margin - start(of: ink)
        guard CGFloat(ink.count - ink.indent) * advance > room || !ink.isPlain else { return [] }
        if let rule = ink.rule, ink.marks.isEmpty, CGFloat(rule - ink.indent) * advance <= room { return [] }
        return turns(Array(ink.text.utf16), from: ink.indent, isPlain: ink.isPlain, room: room, hang: step)
    }

    // The same for a line that has a page to itself, where nothing hangs. It can be as long as the file.
    func breaks(_ text: String, isPlain: Bool, indent: Int) -> [Int] {
        turns(Array(text.utf16), from: indent, isPlain: isPlain, room: width - Self.margin - gutter, hang: 0)
    }

    private func turns(_ units: [UInt16], from first: Int, isPlain: Bool, room: CGFloat, hang: CGFloat) -> [Int] {
        var result: [Int] = []
        var start = first
        // Text of any script is measured a stretch at a time, so the effort grows no faster than the line.
        var typesetter: CTTypesetter?
        var stretch = 0..<0
        while start < units.count {
            let space = max(result.isEmpty ? room : room - hang, advance * 4)
            var fit = Int(space / advance)
            if !isPlain {
                if stretch.upperBound < min(start + 500, units.count) {
                    stretch = start..<min(start + 2000, units.count)
                    let text = String(decoding: units[stretch], as: UTF16.self)
                    typesetter = CTTypesetterCreateWithAttributedString(
                        NSAttributedString(string: text, attributes: [.font: font]))
                }
                if let typesetter {
                    fit = CTTypesetterSuggestClusterBreak(typesetter, start - stretch.lowerBound, Double(space))
                }
            }
            guard start + fit < units.count else { break }
            start = Self.turn(units, from: start, to: start + max(fit, 1))
            guard start < units.count else { break }
            result.append(start)
        }
        return result
    }

    // The best place to go on in the next row: after a space, or next to a mark. Names are only cut when they have to.
    private static func turn(_ units: [UInt16], from start: Int, to end: Int) -> Int {
        // Blanks at the end of a row are not seen, so they may stand past it.
        if units[end] == 32 { return units[end...].firstIndex { $0 != 32 } ?? units.count }
        func isWide(_ unit: UInt16) -> Bool { (0x2E80...0xD7A3).contains(unit) || (0xF900...0xFFEF).contains(unit) }
        if isWide(units[end]) || isWide(units[end - 1]) { return end }
        func isWord(_ unit: UInt16) -> Bool {
            (48...57).contains(unit) || (97...122).contains(unit | 32) || unit == 95 || unit == 36 || unit > 127
        }
        let limit = start + (end - start) / 2
        var space: Int?
        var mark: Int?
        var opening: Int?
        for index in (limit + 1...max(end, limit + 1)).reversed() {
            let (before, after) = (units[index - 1], units[index])
            if before == 32 {
                // A space far from the edge would leave too much of the row empty.
                if end - index <= (end - start) / 3 { return index }
                space = space ?? index
            } else if [40, 60, 91, 123].contains(before) {
                opening = opening ?? index
            } else if after == 46 && before != 46 {
                mark = mark ?? index
            } else if isWord(after), !isWord(before), ![33, 34, 35, 39, 46, 64, 96].contains(before),
                before != 45 || !isWord(units[index - 2])
            {
                // What belongs to the word after it, such as a quote, is not left behind. A name with dashes is one word.
                mark = mark ?? index
            }
        }
        if let place = mark ?? space ?? opening { return place }
        // A name that is longer than the row is cut where one of its words ends.
        func isUpper(_ unit: UInt16) -> Bool { (65...90).contains(unit) }
        let hump = (limit..<end).reversed().first { index in
            units[index - 1] == 95 || isUpper(units[index]) && (97...122).contains(units[index - 1])
        }
        return hump ?? end
    }

    // The character at a point of a line that is set.
    func index(at point: CGPoint, of ink: Ink, breaks: [Int]) -> Int? {
        let row = point.y < leading ? 0 : min(Int((point.y - leading) / tight) + 1, breaks.count)
        let (start, end) = (row == 0 ? ink.indent : breaks[row - 1], breaks[safe: row] ?? ink.count)
        let x = point.x - self.start(of: ink) - (row == 0 ? 0 : step)
        guard end > start, x > -advance else { return nil }
        if ink.isPlain { return start + Int(max(x, 0) / advance) < end ? start + Int(max(x, 0) / advance) : nil }
        let units = Array(ink.text.utf16)[start..<end]
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: String(decoding: units, as: UTF16.self), attributes: [.font: font]))
        guard x < CTLineGetTypographicBounds(line, nil, nil, nil) else { return nil }
        return start + CTLineGetStringIndexForPosition(line, CGPoint(x: x, y: 0))
    }

    func draw(_ ink: Ink, breaks: [Int], in context: CGContext) {
        let font = self.font
        let tint: UIColor =
            switch ink.kind {
            case .addition: Theme.added
            case .deletion: Theme.removed
            default: Theme.faint
            }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let baseline = ((leading - font.lineHeight) / 2 + font.ascender).rounded()

        func put(_ text: String, _ font: UIFont, _ color: UIColor, end: CGFloat) {
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: text, attributes: [.font: font, Self.ink: color.cgColor]))
            context.textPosition = CGPoint(
                x: end - CTLineGetTypographicBounds(line, nil, nil, nil), y: baseline)
            CTLineDraw(line, context)
        }
        if showsNumbers, let number = ink.number {
            put(
                String(number), .monospacedDigitSystemFont(ofSize: numberSize, weight: .regular), tint,
                end: gutter - advance - 9)
        }
        if ink.kind == .addition || ink.kind == .deletion {
            put(ink.kind == .addition ? "+" : "−", font, tint, end: gutter - 5)
        }
        guard ink.count > 0 else { return }

        let string = NSMutableAttributedString(
            string: ink.text, attributes: [.font: font, Self.ink: Theme.text.cgColor])
        for span in ink.spans where Int(span.end) <= ink.count {
            string.addAttribute(
                Self.ink, value: Theme.color(span.token).cgColor,
                range: NSRange(location: Int(span.start), length: Int(span.end - span.start)))
        }
        if let cut = ink.cut {
            string.addAttribute(
                Self.ink, value: Theme.attention.cgColor, range: NSRange(location: cut, length: ink.count - cut))
        }
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let first = start(of: ink)
        let plate = (ink.kind == .deletion ? Theme.removedMark : Theme.addedMark).cgColor
        func mark(_ from: CGFloat, _ to: CGFloat, _ top: CGFloat, _ height: CGFloat, _ plate: CGColor) {
            guard to > from else { return }
            context.addPath(
                CGPath(
                    roundedRect: CGRect(x: from - 1, y: top + 1, width: to - from + 2, height: height - 2),
                    cornerWidth: min(3, (to - from + 2) / 2), cornerHeight: 3, transform: nil))
            context.setFillColor(plate)
            context.fillPath()
        }
        // The blanks in front are narrower than in the file, and so is what is marked in them.
        for range in ink.marks where range.lowerBound < ink.indent {
            let scale = (first - gutter) / CGFloat(max(ink.indent, 1))
            mark(
                gutter + CGFloat(range.lowerBound) * scale, gutter + CGFloat(min(range.upperBound, ink.indent)) * scale,
                0, leading, plate)
        }
        let units = ink.marks.isEmpty ? [] : Array(ink.text.utf16)
        // Blanks around a mark are only shown when nothing else changed.
        func trimmed(_ part: Range<Int>, of range: Range<Int>) -> Range<Int> {
            guard units[range].contains(where: { $0 != 32 }) else { return part }
            let first = part.first { units[$0] != 32 } ?? part.upperBound
            let last = part.last { units[$0] != 32 }.map { $0 + 1 } ?? first
            return first..<max(first, last)
        }
        var top: CGFloat = 0
        for row in 0...breaks.count {
            let start = row == 0 ? ink.indent : breaks[row - 1]
            let end = row < breaks.count ? breaks[row] : ink.count
            let x = row == 0 ? first : first + step
            if end > start {
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: end - start))
                for range in ink.marks {
                    let part = trimmed(range.clamped(to: start..<end), of: range)
                    guard !part.isEmpty else { continue }
                    mark(
                        x + CTLineGetOffsetForStringIndex(line, part.lowerBound, nil),
                        min(x + CTLineGetOffsetForStringIndex(line, part.upperBound, nil), width - 2),
                        top, row == 0 ? leading : tight, plate)
                }
                for range in ink.finds {
                    let part = range.clamped(to: start..<end)
                    guard !part.isEmpty else { continue }
                    mark(
                        x + CTLineGetOffsetForStringIndex(line, part.lowerBound, nil),
                        x + CTLineGetOffsetForStringIndex(line, part.upperBound, nil),
                        top, row == 0 ? leading : tight, (range == ink.find ? Theme.found : Theme.finds).cgColor)
                }
                context.textPosition = CGPoint(x: x, y: top + baseline - (row == 0 ? 0 : (leading - tight) / 2))
                CTLineDraw(line, context)
            }
            top += row == 0 ? leading : tight
        }
    }

    private static let ink = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
}

// Finds what changed within a line that was rewritten.
enum Emphasis {
    static func apply(to inks: inout [Ink], removed: Range<Int>, added: Range<Int>) {
        guard !removed.isEmpty, !added.isEmpty, removed.count + added.count <= 400 else { return }
        var next = added.lowerBound
        for old in removed {
            guard next < added.upperBound else { break }
            var match = next
            if removed.count != added.count {
                // With more lines on one side, a line belongs to the closest one of the next few.
                let candidates = next..<min(next + 8, added.upperBound)
                let scored = candidates.map { ($0, likeness(inks[old].text, inks[$0].text)) }
                guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= 0.4 else { continue }
                match = best.0
            }
            next = match + 1
            guard let marks = compare(inks[old].text, inks[match].text) else { continue }
            inks[old].marks = marks.0
            inks[match].marks = marks.1
        }
    }

    private static func likeness(_ left: String, _ right: String) -> Double {
        let a = Array(left.utf8.drop { $0 == 32 })
        let b = Array(right.utf8.drop { $0 == 32 })
        let shorter = min(a.count, b.count)
        guard shorter > 0 else { return 0 }
        let start = zip(a, b).prefix { $0 == $1 }.count
        let tail = zip(a.reversed(), b.reversed()).prefix(shorter - start).prefix { $0 == $1 }.count
        return Double(start + tail) / Double(max(a.count, b.count))
    }

    static func compare(_ old: String, _ new: String) -> ([Range<Int>], [Range<Int>])? {
        guard old != new, old.utf8.count < 1000, new.utf8.count < 1000 else { return nil }
        let left = words(old)
        let right = words(new)
        let shorter = min(left.count, right.count)
        let start = zip(left, right).prefix { $0.units == $1.units }.count
        let tail = zip(left.reversed(), right.reversed()).prefix(shorter - start)
            .prefix { $0.units == $1.units }.count
        let before = left[start..<(left.count - tail)]
        let after = right[start..<(right.count - tail)]
        var removed = Array(before)
        var added = Array(after)
        if before.count * after.count < 40_000 {
            let difference = after.map(\.units).difference(from: before.map(\.units))
            removed = difference.removals.map { left[start + $0.offset] }
            added = difference.insertions.map { right[start + $0.offset] }
        }
        func size(_ words: [Word]) -> Int { words.reduce(0) { $0 + ($1.isBlank ? 0 : $1.units.count) } }
        let total = max(size(left), size(right))
        let kept = min(size(left) - size(removed), size(right) - size(added))
        // When little is left of a line, it was replaced and not edited.
        guard total > 0, Double(kept) / Double(total) >= 0.35 else { return nil }
        return (merge(removed, in: old), merge(added, in: new))
    }

    private struct Word {
        let units: ArraySlice<UInt16>
        let isBlank: Bool
    }

    // A space between two changed words belongs to the change.
    private static func merge(_ words: [Word], in text: String) -> [Range<Int>] {
        let units = Array(text.utf16)
        var result: [Range<Int>] = []
        for word in words {
            let range = word.units.indices
            if let last = result.last,
                units[last.upperBound..<range.lowerBound].allSatisfy({ $0 == 32 }),
                range.lowerBound - last.upperBound < 2
            {
                result[result.count - 1] = last.lowerBound..<range.upperBound
            } else {
                result.append(range)
            }
        }
        return result
    }

    private static func words(_ text: String) -> [Word] {
        let units = Array(text.utf16)
        func kind(_ unit: UInt16) -> Int {
            let isWord = (48...57).contains(unit) || (97...122).contains(unit | 32) || unit == 95 || unit > 127
            return isWord ? 1 : unit <= 32 ? 2 : 3
        }
        var result: [Word] = []
        var start = 0
        for index in units.indices {
            let current = kind(units[index])
            if index + 1 == units.count || current == 3 || kind(units[index + 1]) != current {
                result.append(Word(units: units[start...index], isBlank: current == 2))
                start = index + 1
            }
        }
        return result
    }
}

extension CollectionDifference.Change {
    fileprivate var offset: Int {
        switch self {
        case .insert(let offset, _, _), .remove(let offset, _, _): offset
        }
    }
}
