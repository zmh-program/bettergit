import AppKit
import BetterGitCore

// A run of a document set in type for one width. It is measured before it is shown, and the view that shows it
// draws the same lines.
@MainActor
final class Galley {
    struct Key: Hashable {
        let script: Int
        let range: Range<Int>
        let side: Side?
        let size: CGFloat
        // Whether something else stands above or below, rather than more of the same document.
        var opens = true
        var closes = true
    }

    struct Span {
        let entry: Int
        let range: NSRange
        // Where the words of the entry start, after the mark of a list.
        let start: Int
        // Room for a line that only the other version has, so both stay level.
        var isBlank = false
        var top: CGFloat = 0
        var bottom: CGFloat = 0
        var baseline: CGFloat = 0
    }

    struct Shape {
        enum Kind { case plate, rail, line }
        let kind: Kind
        let frame: NSRect
    }

    static let widest: CGFloat = 780
    static let step: CGFloat = 18
    static let pad = NSSize(width: 14, height: 10)

    let key: Key
    let script: Manuscript
    let storage: NSTextStorage
    let manager = Setter()
    let container = NSTextContainer(size: .zero)
    private(set) var spans: [Span]
    private(set) var shapes: [Shape] = []
    private(set) var height: CGFloat = 0
    private(set) var inset = NSPoint.zero
    private let tables: [Grid]
    private let plates: [Range<Int>]
    private let scale: CGFloat
    private var width: CGFloat = 0
    private var start: CGFloat = 0
    // Where the entries stand on their own, and the room put above each so that they meet the other version.
    private var tops: [CGFloat] = []
    private var rooms: [CGFloat]
    // The rooms that stand for something only the other version has.
    private var voids: Set<Int> = []
    weak var view: ProseView?

    convenience init(_ script: Manuscript, _ range: Range<Int>, side: Side?, size: CGFloat) {
        self.init(script, Key(script: script.id, range: range, side: side, size: size))
    }

    init(_ script: Manuscript, _ key: Key) {
        (self.script, self.key) = (script, key)
        scale = (key.size + 1) / Writing.size
        let text = Composer(script, side: key.side, scale: scale).set(key.range)
        storage = NSTextStorage(attributedString: text.words)
        (spans, tables, plates) = (text.spans, text.tables, text.plates)
        rooms = [CGFloat](repeating: 0, count: text.spans.count)
        container.lineFragmentPadding = 0
        manager.usesFontLeading = false
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    func fit(_ width: CGFloat) {
        guard width != self.width else { return }
        self.width = width
        let widest = Self.widest * key.size / 14
        let room: CGFloat
        if key.side == nil {
            let left: CGFloat = width > 560 ? 60 : 24
            room = max(80, min(widest, width - left - 24))
            inset.x = script.isCompared || width < room + 2 * left ? left : ((width - room) / 2).rounded()
        } else {
            room = max(80, min(widest, width - 60))
            inset.x = 40
        }
        let first = spans.first.flatMap(leaf)
        start = key.opens ? (first?.kind == .code ? 18 : 12) : 7 + (first.map { Composer.lead($0, scale) } ?? 0)
        for grid in tables { grid.fit(room) }
        container.size = NSSize(width: room, height: .greatestFiniteMagnitude)
        lay()
        var sum: CGFloat = 0
        tops = zip(spans, rooms).map { span, room in
            sum += room
            return span.top - sum
        }
    }

    // Sets what both versions have at one height, and the lines that stand for each other too.
    static func level(_ left: Galley, _ right: Galley) {
        let common = Set(left.spans.map(\.entry)).intersection(right.spans.map(\.entry))
        var rooms = [left, right].map { [CGFloat](repeating: 0, count: $0.spans.count) }
        var voids: [Set<Int>] = [[], []]
        var (one, two) = (0, 0)
        var (first, second): (CGFloat, CGFloat) = (0, 0)
        var isBeside = true
        while one < left.spans.count, two < right.spans.count {
            let isCommon = (common.contains(left.spans[one].entry), common.contains(right.spans[two].entry))
            if isCommon.0 != isCommon.1 {
                if isCommon.0 { two += 1 } else { one += 1 }
                isBeside = false
                continue
            }
            if isCommon.0 || left.isLine(one) && right.isLine(two) {
                let gap = left.tops[one] + first - right.tops[two] - second
                if gap < -0.1 {
                    (rooms[0][one], first) = (-gap, first - gap)
                    if !isBeside { voids[0].insert(one) }
                }
                if gap > 0.1 {
                    (rooms[1][two], second) = (gap, second + gap)
                    if !isBeside { voids[1].insert(two) }
                }
            }
            (one, two, isBeside) = (one + 1, two + 1, true)
        }
        for (index, galley) in [left, right].enumerated() {
            galley.voids = voids[index]
            guard zip(galley.rooms, rooms[index]).contains(where: { abs($0 - $1) > 0.1 }) else { continue }
            galley.make(rooms[index])
            galley.lay()
        }
    }

    private func isLine(_ index: Int) -> Bool {
        leaf(spans[index]).map { $0.kind == .row || $0.kind == .code } ?? false
    }

    private func isRow(_ index: Int) -> Bool { leaf(spans[index])?.kind == .row }

    // A row has no room of its own above it, so that belongs to what stands before.
    private func make(_ rooms: [CGFloat]) {
        let text = storage.string as NSString
        func shape(_ place: Int, _ change: (NSMutableParagraphStyle) -> Void) {
            let range = text.paragraphRange(for: NSRange(location: place, length: 0))
            guard
                let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                    as? NSParagraphStyle,
                let fresh = style.mutableCopy() as? NSMutableParagraphStyle
            else { return }
            change(fresh)
            storage.addAttribute(.paragraphStyle, value: fresh, range: range)
        }
        storage.beginEditing()
        for index in spans.indices.dropFirst() where rooms[index] != self.rooms[index] {
            let more = rooms[index] - self.rooms[index]
            if !isRow(index) {
                shape(spans[index].range.location) { $0.paragraphSpacingBefore += more }
            } else if !isRow(index - 1) {
                shape(NSMaxRange(spans[index - 1].range)) { $0.paragraphSpacing += more }
            } else {
                for (block, _) in blocks(of: spans[index - 1]) {
                    let room = block.width(for: .padding, edge: .maxY) + more
                    block.setWidth(room, type: .absoluteValueType, for: .padding, edge: .maxY)
                }
            }
        }
        storage.endEditing()
        self.rooms = rooms
    }

    private func lay() {
        inset.y = start + (rooms.first ?? 0)
        manager.invalidateLayout(
            forCharacterRange: NSRange(location: 0, length: storage.length), actualCharacterRange: nil)
        manager.ensureLayout(for: container)
        for index in spans.indices { measure(&spans[index]) }
        shapes = outline(container.size.width)
        let last = max(spans.last?.bottom ?? inset.y, shapes.map(\.frame.maxY).max() ?? 0)
        height = (last + (key.closes ? 14 : 8)).rounded(.up)
        view?.needsDisplay = true
    }

    private func blocks(of row: Span) -> [(block: NSTextBlock, start: Int)] {
        var blocks: [(NSTextBlock, Int)] = []
        let place = NSRange(location: row.range.location, length: max(row.range.length, 1))
        storage.enumerateAttribute(.paragraphStyle, in: place) { value, range, _ in
            guard let block = (value as? NSParagraphStyle)?.textBlocks.last else { return }
            blocks.append((block, range.location))
        }
        return blocks
    }

    private func leaf(_ span: Span) -> Leaf? { script.leaf(span.entry, side: span.isBlank ? nil : key.side) }

    // The lines of an entry from the top of its first letters to the bottom of its last, without the room around them.
    private func measure(_ span: inout Span) {
        let place = NSRange(location: span.range.location, length: max(span.range.length, 1))
        guard NSMaxRange(place) <= storage.length else {
            let rest = manager.extraLineFragmentRect
            let font = Writing.font(code: leaf(span)?.kind == .code, size: Writing.size * scale)
            span.top = inset.y + (rest.isEmpty ? manager.usedRect(for: container).maxY : rest.minY)
            span.baseline = span.top + font.ascender
            span.bottom = span.baseline - font.descender
            return
        }
        if leaf(span)?.kind == .row {
            let frame = blocks(of: span).reduce(NSRect.null) { frame, cell in
                let glyph = manager.glyphIndexForCharacter(at: cell.start)
                return frame.union(manager.boundsRect(for: cell.block, at: glyph, effectiveRange: nil))
            }
            let first = manager.glyphIndexForCharacter(at: place.location)
            let line = manager.lineFragmentRect(forGlyphAt: first, effectiveRange: nil)
            (span.top, span.bottom) = (frame.minY + inset.y, frame.maxY + inset.y)
            span.baseline = inset.y + line.minY + manager.location(forGlyphAt: first).y
            return
        }
        let glyphs = manager.glyphRange(forCharacterRange: place, actualCharacterRange: nil)
        var next = glyphs.location
        while next < NSMaxRange(glyphs) {
            var part = NSRange()
            let line = manager.lineFragmentRect(forGlyphAt: next, effectiveRange: &part)
            let baseline = line.minY + manager.location(forGlyphAt: part.location).y + inset.y
            var (rise, fall): (CGFloat, CGFloat) = (0, 0)
            var isPicture = false
            storage.enumerateAttributes(in: manager.characterRange(forGlyphRange: part, actualGlyphRange: nil)) {
                attributes, _, _ in
                if attributes[.attachment] != nil { isPicture = true }
                guard let font = attributes[.font] as? NSFont else { return }
                (rise, fall) = (max(rise, font.ascender), max(fall, -font.descender))
            }
            if isPicture {
                let used = manager.lineFragmentUsedRect(forGlyphAt: next, effectiveRange: nil)
                rise = max(rise, baseline - used.minY - inset.y)
            }
            if next == glyphs.location {
                span.top = baseline - rise
                span.baseline = isPicture ? span.top + 14 : baseline
            }
            span.bottom = baseline + (isPicture ? 0 : fall)
            next = max(NSMaxRange(part), next + 1)
        }
    }

    // Lines of code stand on a plate, and what is quoted stands beside a rail.
    private func outline(_ room: CGFloat) -> [Shape] {
        var shapes: [Shape] = []
        let leaves = spans.map(leaf)
        let pad = NSSize(width: Self.pad.width * scale, height: Self.pad.height * scale)
        func left(_ index: Int) -> CGFloat { inset.x + CGFloat(leaves[index]?.quotes.count ?? 0) * Self.step * scale }
        for (index, leaf) in leaves.enumerated() where leaf?.kind == .rule {
            let y = ((spans[index].top + spans[index].bottom) / 2).rounded()
            shapes.append(
                Shape(kind: .line, frame: NSRect(x: left(index), y: y, width: inset.x + room - left(index), height: 1)))
        }
        var reach = spans.map { ($0.top, $0.bottom) }
        for plate in plates {
            let (first, last) = (plate.lowerBound, plate.upperBound - 1)
            let (top, bottom) = ((spans[first].top - pad.height).rounded(), (spans[last].bottom + pad.height).rounded())
            let frame = NSRect(x: left(first), y: top, width: inset.x + room - left(first), height: bottom - top)
            shapes.append(Shape(kind: .plate, frame: frame))
            (reach[first].0, reach[last].1) = (top, bottom)
        }
        for level in 0..<(leaves.compactMap { $0?.quotes.count }.max() ?? 0) {
            var start = 0
            while start < spans.count {
                let quote = leaves[start]?.quotes[safe: level]
                var end = start + 1
                while end < spans.count, leaves[end]?.quotes[safe: level] == quote { end += 1 }
                if quote != nil {
                    shapes.append(
                        Shape(
                            kind: .rail,
                            frame: NSRect(
                                x: inset.x + CGFloat(level) * Self.step * scale, y: reach[start].0, width: 3,
                                height: reach[end - 1].1 - reach[start].0)))
                }
                start = end
            }
        }
        return shapes.sorted { $0.frame.minY < $1.frame.minY }
    }

    // The band behind a span. Neighbours share an edge, half way between their words, and what is shorter than
    // the other version of it is as tall.
    func band(_ index: Int) -> (top: CGFloat, bottom: CGFloat) {
        let leaf = leaf(spans[index])
        let reach: CGFloat = leaf?.kind == .row ? 0 : leaf?.kind == .code ? Self.pad.height * scale : 8
        func end(_ index: Int) -> CGFloat {
            let next = index + 1
            guard next < spans.count, !voids.contains(next), !isRow(index) || !isRow(next) else {
                return spans[index].bottom
            }
            return spans[index].bottom + rooms[next]
        }
        func isTinted(_ index: Int) -> Bool { script.entries[spans[index].entry].kind != .same }
        func isAlike(_ one: Int, _ two: Int) -> Bool {
            guard !voids.contains(two), !spans[one].isBlank, !spans[two].isBlank else { return false }
            if key.side != nil { return isTinted(one) == isTinted(two) }
            return script.entries[spans[one].entry].kind == script.entries[spans[two].entry].kind
        }
        var (top, bottom) = (spans[index].top - reach, end(index) + reach)
        if index > 0 {
            let edge = (end(index - 1) + spans[index].top) / 2
            top = isAlike(index - 1, index) ? edge : max(edge, top)
        }
        if index + 1 < spans.count {
            let edge = (end(index) + spans[index + 1].top) / 2
            bottom = isAlike(index, index + 1) ? edge : min(edge, bottom)
        }
        return (top.rounded(), bottom.rounded())
    }

    func entry(at y: CGFloat) -> (entry: Int, offset: CGFloat)? {
        guard let span = spans.last(where: { $0.top <= y }) ?? spans.first else { return nil }
        return (span.entry, y - span.top)
    }

    func top(of entry: Int) -> CGFloat? { spans.first { $0.entry >= entry }?.top }

    // The words of a selection, without the room for lines that only the other version has.
    func words(in range: NSRange) -> NSAttributedString {
        let words = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        for span in spans.reversed() where span.isBlank {
            let place = NSIntersectionRange(
                NSRange(location: span.range.location, length: span.range.length + 1), range)
            guard place.length > 0 else { continue }
            words.deleteCharacters(in: NSRange(location: place.location - range.location, length: place.length))
        }
        return words
    }

    func entries(in range: NSRange) -> [Int] {
        spans.filter { !$0.isBlank && NSIntersectionRange($0.range, range).length > 0 }.map(\.entry)
    }
}

// The columns of a table. Each takes the room its words need, and the long ones share what the others leave.
private struct Grid {
    let table: NSTextTable
    let margin: CGFloat
    var columns: [(words: CGFloat, padding: CGFloat)] = []
    var cells: [(block: NSTextTableBlock, column: Int)] = []

    func fit(_ room: CGFloat) {
        var rest = room - margin - columns.reduce(0) { $0 + $1.padding } - 2
        var widths = columns.map(\.words)
        let order = widths.indices.sorted { widths[$0] < widths[$1] }
        for (place, column) in order.enumerated() {
            widths[column] = max(24, min(widths[column], (rest / CGFloat(order.count - place)).rounded(.down)))
            rest -= widths[column]
        }
        for (block, column) in cells { block.setContentWidth(widths[column], type: .absoluteValueType) }
        let total = zip(widths, columns).reduce(0) { $0 + $1.0 + $1.1.padding }
        table.setContentWidth(total, type: .absoluteValueType)
    }
}

// Turns entries of a document into words with their shape.
@MainActor
private struct Composer {
    private let script: Manuscript
    private let side: Side?
    private let scale: CGFloat
    private var table: NSTextTable?
    private var tables: [Grid] = []
    private var row = 0

    init(_ script: Manuscript, side: Side?, scale: CGFloat) {
        (self.script, self.side, self.scale) = (script, side, scale)
    }

    func set(_ range: Range<Int>) -> (
        words: NSAttributedString, spans: [Galley.Span], tables: [Grid], plates: [Range<Int>]
    ) {
        var composer = self
        let result = NSMutableAttributedString()
        var spans: [Galley.Span] = []
        var missing: [Int] = []
        // The versions differ by whole lines of code and rows of tables. The shorter one is filled up where they part.
        func level(before next: Int) {
            defer { missing = [] }
            guard let first = missing.first, let kind = script.leaf(first)?.kind else { return }
            let own = spans.reversed().prefix {
                [.added, .removed].contains(script.entries[$0.entry].kind)
                    && script.leaf($0.entry, side: side)?.kind == kind
            }
            let goesOn = range.contains(next) && script.leaf(next, side: side)?.kind == kind && script.isJoined(next)
            guard !own.isEmpty || goesOn || spans.last?.entry == first - 1 && script.isJoined(first),
                kind == .code || next < range.upperBound
            else { return }
            let rest = missing.dropFirst(own.count)
            for index in rest {
                guard let leaf = script.leaf(index) else { continue }
                let start = result.length
                if kind == .row {
                    let isRuled = index == rest.last && goesOn && script.isJoined(next, side: side)
                    composer.appendRow(leaf, isJoined: true, isRuled: isRuled, to: result)
                } else {
                    result.append(
                        NSAttributedString(
                            string: "\n",
                            attributes: [.font: composer.font(for: leaf), .paragraphStyle: composer.shape(leaf)]))
                }
                let place = NSRange(location: start, length: result.length - 1 - start)
                spans.append(Galley.Span(entry: index, range: place, start: start, isBlank: true))
            }
        }
        for index in range {
            let entry = script.entries[index]
            guard let leaf = script.leaf(index, side: side) else {
                guard let kind = script.leaf(index)?.kind, kind == .code || kind == .row else { continue }
                if let first = missing.first, script.leaf(first)?.kind != kind { level(before: index) }
                missing.append(index)
                continue
            }
            let isAlone = entry.kind == .added || entry.kind == .removed
            if !isAlone || missing.first.flatMap({ script.leaf($0)?.kind }) != leaf.kind { level(before: index) }
            let start = result.length
            let offset = composer.append(leaf, index, isFirst: index == range.lowerBound, to: result)
            let end = max(start, result.length - 1)
            spans.append(
                Galley.Span(entry: index, range: NSRange(location: start, length: end - start), start: start + offset))
        }
        level(before: range.upperBound)
        let plates = plates(in: spans)
        for plate in plates {
            for index in plate {
                let place = NSRange(location: spans[index].range.location, length: spans[index].range.length + 1)
                guard
                    let shape = result.attribute(.paragraphStyle, at: place.location, effectiveRange: nil)
                        as? NSParagraphStyle,
                    let style = shape.mutableCopy() as? NSMutableParagraphStyle
                else { continue }
                if index > plate.lowerBound { style.paragraphSpacingBefore = 0 }
                if index < plate.upperBound - 1 { style.paragraphSpacing = 0 }
                result.addAttribute(.paragraphStyle, value: style, range: place)
            }
        }
        if result.length > 0 { result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1)) }
        return (result, spans, composer.tables, plates)
    }

    private func plates(in spans: [Galley.Span]) -> [Range<Int>] {
        var plates: [Range<Int>] = []
        for (index, span) in spans.enumerated() {
            guard script.leaf(span.entry, side: span.isBlank ? nil : side)?.kind == .code else { continue }
            if let last = plates.last, last.upperBound == index,
                span.isBlank || spans[index - 1].isBlank || script.isJoined(span.entry, side: side)
            {
                plates[plates.count - 1] = last.lowerBound..<(index + 1)
            } else {
                plates.append(index..<(index + 1))
            }
        }
        return plates
    }

    private mutating func append(_ leaf: Leaf, _ index: Int, isFirst: Bool, to result: NSMutableAttributedString) -> Int
    {
        let entry = script.entries[index]
        let isJoined = !isFirst && script.isJoined(index, side: side)
        if leaf.kind == .row {
            let gone = side == nil && entry.kind == .changed ? entry.old.map { script.old[$0].cells.count } ?? 0 : 0
            appendRow(
                leaf, words(leaf, index, entry), count: max(leaf.cells.count, gone), isJoined: isJoined,
                isRuled: script.continues(index, side: side), to: result)
            return 0
        }
        let words = NSMutableAttributedString(attributedString: words(leaf, index, entry))
        let style = shape(leaf)
        if table != nil { style.paragraphSpacingBefore += 10 * scale }
        table = nil
        switch leaf.kind {
        case .rule: words.append(NSAttributedString(string: "\u{200B}", attributes: [.font: font(for: leaf)]))
        case .image:
            if let picture = leaf.picture {
                let attachment = NSTextAttachment()
                attachment.attachmentCell = Inset(picture)
                words.setAttributedString(NSAttributedString(attachment: attachment))
                if let link = leaf.text.length > 0 ? leaf.text.attribute(.link, at: 0, effectiveRange: nil) : nil {
                    words.addAttribute(.link, value: link, range: NSRange(location: 0, length: words.length))
                }
            }
        case .text, .heading, .row, .code: break
        }
        var offset = 0
        if !leaf.marker.isEmpty {
            let mark = NSAttributedString(
                string: leaf.marker + "\t",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: Writing.size * scale, weight: .regular),
                    .foregroundColor: Theme.secondary,
                ])
            words.insert(mark, at: 0)
            offset = mark.length
        }
        words.append(NSAttributedString(string: "\n", attributes: [.font: font(for: leaf)]))
        words.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: words.length))
        result.append(words)
        return offset
    }

    private func font(for leaf: Leaf) -> NSFont {
        switch leaf.kind {
        case .code: Writing.font(code: true, size: Writing.size * scale)
        case .heading(let level): .systemFont(ofSize: Writing.heading(level) * scale, weight: .semibold)
        case .rule: .systemFont(ofSize: 2)
        case .text, .row, .image: .systemFont(ofSize: Writing.size * scale)
        }
    }

    private mutating func appendRow(
        _ leaf: Leaf, _ words: NSAttributedString? = nil, count: Int = 1, isJoined: Bool, isRuled: Bool,
        to result: NSMutableAttributedString
    ) {
        if !isJoined || table == nil {
            let fresh = NSTextTable()
            fresh.layoutAlgorithm = .fixedLayoutAlgorithm
            fresh.collapsesBorders = true
            fresh.hidesEmptyCells = false
            let margin = CGFloat(leaf.quotes.count) * Galley.step * scale
            fresh.setWidth(margin, type: .absoluteValueType, for: .margin, edge: .minX)
            (table, row) = (fresh, 0)
            tables.append(Grid(table: fresh, margin: margin))
        } else {
            row += 1
        }
        guard let table else { return }
        let columns = max(count, table.numberOfColumns)
        table.numberOfColumns = columns
        var grid = tables[tables.count - 1]
        while grid.columns.count < columns { grid.columns.append((0, 0)) }
        let cells = (words ?? NSAttributedString()).split(at: "\t", count: columns)
        for (column, cell) in cells.enumerated() {
            let block = NSTextTableBlock(
                table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
            let (left, right): (CGFloat, CGFloat) = (column == 0 ? 0 : 14 * scale, 14 * scale)
            // Whole points, since the room in a cell is rounded up to them and rows would come out of step.
            block.setWidth((6 * scale).rounded(), type: .absoluteValueType, for: .padding, edge: .minY)
            block.setWidth((6 * scale).rounded(), type: .absoluteValueType, for: .padding, edge: .maxY)
            block.setWidth(left, type: .absoluteValueType, for: .padding, edge: .minX)
            block.setWidth(right, type: .absoluteValueType, for: .padding, edge: .maxX)
            block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
            block.setBorderColor(isRuled ? Theme.line : .clear, for: .maxY)
            block.verticalAlignment = .topAlignment
            grid.columns[column] = (max(grid.columns[column].words, cell.size().width.rounded(.up) + 2), left + right)
            grid.cells.append((block, column))
            let style = NSMutableParagraphStyle()
            style.alignment = leaf.alignments[safe: column] ?? .left
            style.lineSpacing = (3 * scale).rounded()
            style.textBlocks = [block]
            let text = NSMutableAttributedString(attributedString: cell)
            text.append(NSAttributedString(string: "\n", attributes: [.font: font(for: leaf)]))
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            result.append(text)
        }
        tables[tables.count - 1] = grid
    }

    // The room above a leaf that is more than the room between two paragraphs.
    static func lead(_ leaf: Leaf, _ scale: CGFloat) -> CGFloat {
        switch leaf.kind {
        case .heading(let level): return (level < 3 ? 14 : 8) * scale
        case .code: return 8 * scale
        case .rule: return 6 * scale
        case .text, .row, .image:
            guard leaf.style != nil, leaf.text.length > 0,
                let size = (leaf.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize
            else { return 0 }
            return size > Writing.size * 1.1 ? 10 * scale : 0
        }
    }

    private func shape(_ leaf: Leaf) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 5 * scale
        style.paragraphSpacing = 10 * scale
        style.paragraphSpacingBefore = Self.lead(leaf, scale)
        switch leaf.kind {
        case .heading: style.lineSpacing = 3 * scale
        case .code:
            style.lineSpacing = 3 * scale
            style.paragraphSpacing = (Galley.pad.height + 12) * scale
            style.tabStops = []
            style.defaultTabInterval = 4 * ("0" as NSString).size(withAttributes: [.font: font(for: leaf)]).width
            style.lineBreakMode = .byCharWrapping
            style.headIndent = Galley.pad.width * scale
            style.firstLineHeadIndent = Galley.pad.width * scale
            style.tailIndent = -Galley.pad.width * scale
        case .text where leaf.depth > 0: style.paragraphSpacing = 6 * scale
        case .rule: style.paragraphSpacing = 16 * scale
        case .text, .row, .image: break
        }
        if let given = leaf.style {
            style.alignment = given.alignment
            style.headIndent = given.headIndent * scale
            style.firstLineHeadIndent = given.firstLineHeadIndent * scale
            style.tabStops = given.tabStops.map {
                NSTextTab(textAlignment: $0.alignment, location: $0.location * scale)
            }
        } else if leaf.depth > 0, leaf.kind != .code {
            let indent = CGFloat(leaf.depth) * 24 * scale
            style.headIndent = indent
            style.firstLineHeadIndent = leaf.marker.isEmpty ? indent : indent - 18 * scale
            style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
        }
        let inside = CGFloat(leaf.quotes.count) * Galley.step * scale
        if inside > 0 {
            style.headIndent += inside
            style.firstLineHeadIndent += inside
            style.tabStops = style.tabStops.map {
                NSTextTab(textAlignment: $0.alignment, location: $0.location + inside)
            }
        }
        return style
    }

    private func words(_ leaf: Leaf, _ index: Int, _ entry: Manuscript.Entry) -> NSAttributedString {
        let result = NSMutableAttributedString()
        func mark(_ text: NSMutableAttributedString, _ ranges: [Range<Int>], isAdded: Bool, isStruck: Bool) {
            for range in ranges where range.upperBound <= text.length {
                let place = NSRange(location: range.lowerBound, length: range.count)
                text.addAttribute(.backgroundColor, value: isAdded ? Theme.addedMark : Theme.removedMark, range: place)
                guard isStruck else { continue }
                text.addAttributes(
                    [
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: Theme.removed,
                        .foregroundColor: Theme.removed,
                    ], range: place)
            }
        }
        if side == nil, entry.kind == .changed, let one = entry.old, let two = entry.new {
            for piece in entry.pieces {
                let source = piece.kind == .removed ? script.old[one].text : script.new[two].text
                let text = NSMutableAttributedString(
                    attributedString: source.attributedSubstring(
                        from: NSRange(location: piece.range.lowerBound, length: piece.range.count)))
                let whole = [0..<text.length]
                if piece.kind == .removed { mark(text, whole, isAdded: false, isStruck: true) }
                if piece.kind == .added { mark(text, whole, isAdded: true, isStruck: false) }
                if piece.isApart {
                    let font = text.attribute(.font, at: 0, effectiveRange: nil) ?? Writing.font()
                    text.insert(NSAttributedString(string: " ", attributes: [.font: font]), at: 0)
                }
                result.append(text)
            }
        } else {
            let text = NSMutableAttributedString(attributedString: leaf.text)
            switch entry.kind {
            case .removed: mark(text, entry.marks, isAdded: false, isStruck: false)
            case .added: mark(text, entry.marks, isAdded: true, isStruck: false)
            case .changed:
                mark(
                    text, entry.pieces.ranges(of: side == .left ? .removed : .added), isAdded: side != .left,
                    isStruck: false)
            case .same: break
            }
            result.append(text)
        }
        guard scale != 1 else { return result }
        result.enumerateAttribute(.font, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            guard let font = value as? NSFont,
                let scaled = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale)
            else { return }
            result.addAttribute(.font, value: scaled, range: range)
        }
        return result
    }
}

extension NSAttributedString {
    fileprivate func split(at mark: Character, count: Int) -> [NSAttributedString] {
        var cells: [NSAttributedString] = []
        var start = 0
        let text = string as NSString
        while cells.count < count {
            let rest = NSRange(location: start, length: text.length - start)
            let found =
                cells.count == count - 1
                ? NSRange(location: NSNotFound, length: 0) : text.range(of: String(mark), range: rest)
            let end = found.location == NSNotFound ? text.length : found.location
            cells.append(attributedSubstring(from: NSRange(location: start, length: end - start)))
            start = min(text.length, end + 1)
        }
        return cells
    }
}

// Rounds what stands behind words, the way marks are drawn in code.
final class Setter: NSLayoutManager {
    private var origin = NSPoint.zero

    override func drawBackground(forGlyphRange range: NSRange, at origin: NSPoint) {
        self.origin = origin
        super.drawBackground(forGlyphRange: range, at: origin)
    }

    override func fillBackgroundRectArray(
        _ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor
    ) {
        color.setFill()
        let marks = [
            textStorage?.attribute(.backgroundColor, at: range.location, effectiveRange: nil),
            temporaryAttribute(.backgroundColor, atCharacterIndex: range.location, effectiveRange: nil),
        ]
        guard marks.contains(where: { $0 as? NSColor == color }), let container = textContainers.first else {
            for index in 0..<count { rects[index].fill() }
            return
        }
        let font = textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
        let tall = font.map { ceil($0.ascender - $0.descender) + 3 }
        for rect in UnsafeBufferPointer(start: rects, count: count) {
            var top = rect.minY
            while top < rect.maxY - 1 {
                let place = NSPoint(x: rect.minX - origin.x + 1, y: top - origin.y + 1)
                let glyph = glyphIndex(for: place, in: container)
                let end = min(rect.maxX, origin.x + lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).maxX)
                let next = origin.y + lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).maxY
                let mark = NSRect(x: rect.minX - 1, y: top, width: end - rect.minX + 2, height: tall ?? next - top)
                NSBezierPath(roundedRect: mark, xRadius: 3.5, yRadius: 3.5).fill()
                guard next > top else { break }
                top = next
            }
        }
    }
}

// An image between paragraphs, never larger than it is and never wider than the words around it.
private final class Inset: NSTextAttachmentCell {
    private let picture: CGImage

    init(_ picture: CGImage) {
        self.picture = picture
        super.init(imageCell: nil)
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    nonisolated override func cellFrame(
        for container: NSTextContainer, proposedLineFragment line: NSRect, glyphPosition: NSPoint, characterIndex: Int
    ) -> NSRect {
        MainActor.assumeIsolated {
            let (width, height) = (CGFloat(picture.width), CGFloat(picture.height))
            let scale = min(1, max(line.width - 1, 20) / width, 640 / height)
            return NSRect(x: 0, y: 0, width: (width * scale).rounded(.down), height: (height * scale).rounded(.down))
        }
    }

    nonisolated override func draw(
        withFrame frame: NSRect, in view: NSView?, characterIndex: Int, layoutManager: NSLayoutManager
    ) {
        MainActor.assumeIsolated {
            NSImage(cgImage: picture, size: frame.size).draw(
                in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
    }
}
