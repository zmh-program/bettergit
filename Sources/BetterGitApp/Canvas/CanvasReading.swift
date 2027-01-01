import AppKit
import BetterGitCore

// The rows that stand for changes that need no reading, and the lines that come out of them.
extension Canvas {
    // What a digest says, set for one width. Drawing and the pointer go by the same places.
    struct Caption {
        struct Piece {
            let line: CTLine
            let x: CGFloat
        }

        var pieces: [Piece] = []
        var symbol = ""
        var tint = Theme.secondary
        // What leads somewhere else than into the group: the lines around it, or the other end of a move.
        var link: ClosedRange<CGFloat>?
    }

    struct Hover: Equatable {
        let block: String
        let digest: Digest
        let isLink: Bool
    }

    // Lines that just came out of a digest appear in a moment instead of at once, so the eye sees where from.
    struct Unveiling {
        let block: String
        let lines: [Range<Int>]
        var veil = Spring(value: 1, target: 0, response: 0.2, tolerance: 0.01)
    }

    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    private static let detailFont = NSFont.systemFont(ofSize: 13)
    private static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
    private static let rail: CGFloat = 6

    // MARK: What a digest says

    func caption(for digest: Digest, in layout: Layout, _ diff: Diff, isLinkHovered: Bool = false) -> Caption {
        let groups = layout.groups(of: digest)
        guard let first = groups.first else { return Caption() }
        var caption = Caption(
            symbol: first.kind.symbol, tint: groups.allSatisfy(\.isAutomatic) ? Theme.secondary : Theme.attention)
        let start = metrics.gutter(diff.digits)
        var right = metrics.width - Metrics.trailing
        func width(_ line: CTLine) -> CGFloat { CTLineGetTypographicBounds(line, nil, nil, nil) }
        func trail(_ text: String, _ font: NSFont, _ color: NSColor, gap: CGFloat) {
            let line = label(text, font: font, color: color)
            right -= width(line)
            caption.pieces.append(.init(line: line, x: right))
            right -= gap
        }
        let (removed, added) = diff.changes(in: digest.isOpen ? titled(by: digest, groups, diff) : digest.folded)
        if added > 0 { trail("+\(added.grouped)", Self.countFont, Theme.added, gap: 8) }
        if removed > 0 { trail("−\(removed.grouped)", Self.countFont, Theme.removed, gap: 8) }
        if added + removed > 0 { right -= 14 }

        let title = label(digest.title(groups), font: Self.titleFont, color: Theme.text)
        caption.pieces.append(.init(line: title, x: start))
        let left = start + width(title) + 12
        if let text = link(of: digest, in: layout, diff), right - left > 150 {
            let end = right
            trail(text, Self.detailFont, isLinkHovered ? Theme.text : Theme.secondary, gap: 14)
            caption.link = (right + 14 - 8)...(end + 8)
        }
        if let detail = digest.detail(groups), right - left > 60 {
            let whole = label(detail, font: Self.detailFont, color: Theme.secondary)
            let dots = label("…", font: Self.detailFont, color: Theme.secondary)
            if let line = CTLineCreateTruncatedLine(whole, right - left, .end, dots) {
                caption.pieces.append(.init(line: line, x: left))
            }
        }
        return caption
    }

    // The lines an open row is the title of. Code that moved has one at each end, for the lines that are there.
    func titled(by digest: Digest, _ groups: [ReadingGroup], _ diff: Diff) -> [Range<Int>] {
        let kind = diff.lines[digest.place].kind
        return groups.flatMap { group in
            group.kind == .relocation
                ? group.ranges.filter { diff.lines[$0.lowerBound].kind == kind } : group.ranges
        }
    }

    private func link(of digest: Digest, in layout: Layout, _ diff: Diff) -> String? {
        if let other = counterpart(of: digest, in: layout, diff) {
            let line = diff.lines[other.lowerBound]
            return "Go to line \(line.kind == .removed ? line.old : line.new)"
                + (other.lowerBound > digest.place ? " ↓" : " ↑")
        }
        let count = digest.unchanged.total
        return count > 0 ? Subject.count(count, "unchanged line") : nil
    }

    // Where code that moved went to, or where it came from.
    private func counterpart(of digest: Digest, in layout: Layout, _ diff: Diff) -> Range<Int>? {
        guard digest.groups.count == 1, let group = layout.groups(of: digest).first, group.kind == .relocation else {
            return nil
        }
        let place = digest.folded.first?.lowerBound ?? digest.place
        let kind = diff.lines[place].kind
        return group.ranges.first { !$0.contains(place) && diff.lines[$0.lowerBound].kind != kind }
    }

    // MARK: Drawing

    func draw(
        _ digest: Digest, of block: Block, _ layout: Layout, _ diff: Diff, in rect: NSRect, _ context: CGContext
    ) {
        // The pointer on the edge of an open group stands for its title.
        let hover = hoveredDigest.flatMap { hover in
            let isTitle = digest.isOpen && hover.digest.isOpen && digest.groups.contains(hover.digest.groups[0])
            return hover.block == block.id && (hover.digest == digest || isTitle) ? hover : nil
        }
        // Folded it is a plate among the lines. Open it is the title of those below it.
        if hover != nil || !digest.isOpen {
            (hover == nil ? Theme.raised : Theme.hover).setFill()
            context.fill(plate: Self.plate(in: rect))
        }
        if isChosen(digest, in: block) {
            NSColor.unemphasizedSelectedTextBackgroundColor.withAlphaComponent(0.5).setFill()
            context.fill(plate: Self.plate(in: rect))
        }
        let caption = caption(for: digest, in: layout, diff, isLinkHovered: hover?.isLink == true)
        Chevron.draw(isFolded: !digest.isOpen, in: self, top: rect.midY - Metrics.header / 2, context)
        let center = metrics.numberEdge(diff.digits) + 10 + metrics.advance / 2
        KindMark.draw(caption.symbol, caption.tint, at: NSPoint(x: center, y: rect.midY))
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let baseline = rect.minY + FileHeader.baseline(of: Self.detailFont, in: rect.height)
        for piece in caption.pieces { draw(piece.line, at: NSPoint(x: piece.x, y: baseline), in: context) }
    }

    // A selection that runs across folded lines takes them along, so their row shows it.
    private func isChosen(_ digest: Digest, in block: Block) -> Bool {
        guard !digest.isOpen, let selection, selection.block == block.id, !selection.span.isEmpty else { return false }
        return selection.span.lowerBound.line < digest.place && selection.span.upperBound.line > digest.place
    }

    // The edge along the lines of a group says how far it goes.
    func drawRail(for group: ReadingGroup, in rect: NSRect) {
        (group.isAutomatic ? Theme.rail : Theme.attention.withAlphaComponent(0.55)).setFill()
        NSRect(x: rect.minX + Self.rail, y: rect.minY, width: 2, height: rect.height).fill()
    }

    // Spaces and tabs that changed are what there is to see in a line that is only spelled in another way.
    func drawSpacing(of line: Line, _ pieces: [Fragment], at origin: NSPoint, _ ink: Ink, _ context: CGContext) {
        guard !line.marks.isEmpty else { return }
        let units = Array(line.text.utf16)
        context.setFillColor(ink.faint)
        for mark in line.marks {
            for index in mark.clamped(to: 0..<units.count) where units[index] == 32 || units[index] == 9 {
                guard let row = pieces.lastIndex(where: { $0.start <= index }) else { continue }
                let piece = pieces[row]
                let left = CTLineGetOffsetForStringIndex(piece.text, index, nil)
                let right = CTLineGetOffsetForStringIndex(piece.text, index + 1, nil)
                let middle = origin.y + (CGFloat(row) + 0.5) * metrics.lineHeight
                let x = origin.x + piece.inset
                if units[index] == 32 {
                    context.fillEllipse(in: CGRect(x: x + (left + right) / 2 - 1, y: middle - 1, width: 2, height: 2))
                } else {
                    context.fill(CGRect(x: x + left + 2, y: middle - 0.5, width: max(right - left - 5, 2), height: 1))
                    context.move(to: CGPoint(x: x + right - 6, y: middle - 3))
                    context.addLine(to: CGPoint(x: x + right - 2, y: middle))
                    context.addLine(to: CGPoint(x: x + right - 6, y: middle + 3))
                    context.fillPath()
                }
            }
        }
    }

    func drawVeil(over row: Layout.Row, of block: Block, in rect: NSRect) {
        guard let unveiling, unveiling.block == block.id else { return }
        let line: Int? =
            switch row {
            case .line(let index): index
            case .pair(let left, let right): left ?? right
            default: nil
            }
        guard let line, unveiling.lines.contains(where: { $0.contains(line) }) else { return }
        Theme.surface.withAlphaComponent(unveiling.veil.value).setFill()
        rect.fill(using: .sourceOver)
    }

    // MARK: The pointer

    func hit(_ digest: Digest, in block: Block, _ layout: Layout, _ diff: Diff, x: CGFloat) -> Hit {
        let link = caption(for: digest, in: layout, diff).link
        return .digest(block, digest, isLink: link?.contains(x) == true)
    }

    // The rail of an open group folds it from any of its lines.
    func railHit(_ line: Int, in block: Block, _ layout: Layout, x: CGFloat) -> Hit? {
        guard x >= 0, x < Self.rail * 2 + 2, let group = layout.group(of: line) else { return nil }
        return .digest(block, Digest(groups: [group.id], place: line), isLink: false)
    }

    func hover(_ digest: Hover?) {
        guard digest != hoveredDigest else { return }
        hoveredDigest = digest
        toolTip = digest.flatMap { hover in
            guard let layout = blocks.first(where: { $0.id == hover.block })?.layout(metrics) else { return nil }
            let details = layout.groups(of: hover.digest).map { "\($0.title). \($0.detail)" }
            return Set(details).sorted().joined(separator: "\n")
        }
        needsDisplay = true
    }

    func follow(_ digest: Digest, in block: Block) {
        guard let index = blocks.firstIndex(where: { $0 === block }), let diff = block.diff,
            let layout = block.layout(metrics)
        else { return }
        guard let other = counterpart(of: digest, in: layout, diff) else {
            for range in digest.unchanged { reveal(range, in: block, all: digest.unchanged.count > 1) }
            return
        }
        let kind = diff.lines[other.lowerBound].kind
        guard let row = layout.row(naming: digest.groups[0], near: other.lowerBound) else { return }
        reviewLocation = ReviewLocation(
            diff: diff.id, first: other.lowerBound, last: other.upperBound - 1, side: kind == .removed ? .left : .right,
            ranges: Dictionary(uniqueKeysWithValues: other.map { ($0, 0..<diff.lines[$0].text.utf16.count) }))
        scroll(toY: tops[index] + layout.top(of: row) - Metrics.header, isAnimated: true)
        needsDisplay = true
    }

    // Opens or folds the groups of a row. The row stays under the pointer, so the same click undoes it.
    func toggle(_ digest: Digest, in block: Block, isWide: Bool = false) {
        guard let index = blocks.firstIndex(where: { $0 === block }), let diff = block.diff,
            let layout = block.layout(metrics), let first = digest.groups.first
        else { return }
        let old = layout.row(naming: first, near: digest.place).map { layout.top(of: $0) }
        let kinds = Set(layout.groups(of: digest).map(\.kind))
        let groups = diff.groups.filter { isWide ? kinds.contains($0.kind) : digest.groups.contains($0.id) }
        let isOpening = !digest.isOpen
        let place = position()
        let top = visible.minY
        block.fold(groups.map(\.id), !isOpening)
        if isOpening { unveil(groups.flatMap(\.ranges), in: block) }
        hover(nil)
        relayout(keeping: place)
        guard let old, let layout = block.layout(metrics), let row = layout.row(naming: first, near: digest.place)
        else { return }
        // A group that is folded from its middle has its title out of sight above.
        let origin = tops[index] + Metrics.header
        scroll(toY: origin + layout.top(of: row) - max(origin + old - top, Metrics.header))
    }

    func append(_ digest: Digest, in block: Block, to menu: NSMenu) {
        guard let layout = block.layout(metrics) else { return }
        let kinds = ReadingGroup.Kind.all.filter { kind in layout.groups(of: digest).contains { $0.kind == kind } }
        let verb = digest.isOpen ? "Fold" : "Show"
        // The file can change while the menu is open, and its groups with it.
        let revision = block.diff?.id
        let toggle = { [weak self] (isWide: Bool) in
            if block.diff?.id == revision { self?.toggle(digest, in: block, isWide: isWide) }
        }
        menu.append("\(verb) These Lines") { toggle(false) }
        if (block.diff?.groups.count { kinds.contains($0.kind) } ?? 0) > digest.groups.count {
            let names = kinds.map(\.title.capitalized).joined(separator: " and ")
            menu.append("\(verb) All \(names) in This File") { toggle(true) }
        }
        if let onRule {
            menu.addItem(.separator())
            for kind in kinds {
                if metrics.style.rules[kind] != .all, layout.groups(of: digest).contains(where: { !$0.isAutomatic }) {
                    menu.append("Always Fold \(kind.title.capitalized)") { onRule(kind, .all) }
                }
                menu.append("Never Fold \(kind.title.capitalized)") { onRule(kind, .show) }
            }
        }
        menu.addItem(.separator())
    }

    // The first row in sight that can be opened or folded.
    func toggleNearest() {
        let area = NSRect(
            x: 0, y: visible.minY + Metrics.header, width: metrics.width,
            height: max(visible.height - Metrics.header, 0))
        for index in blocks(in: area) where !blocks[index].isCollapsed {
            guard let layout = blocks[index].layout(metrics), !layout.rows.isEmpty else { continue }
            let origin = tops[index] + Metrics.header
            for row in layout.row(at: area.minY - origin)..<layout.rows.count {
                let y = origin + layout.top(of: row)
                guard y < area.maxY else { break }
                if case .digest(let digest) = layout.rows[row], y >= area.minY - 1 {
                    return toggle(digest, in: blocks[index])
                }
                if case .fact(let fact) = layout.rows[row], y >= area.minY - 1, let name = layout.brief?.rows[fact],
                    layout.brief?.opens(name) == true
                {
                    return press(Fact(block: blocks[index].id, row: name), in: blocks[index])
                }
            }
        }
    }

    // Goes to the next place of a kind, and from the last one back to the first.
    func showNext(_ kind: ReadingGroup.Kind) {
        endSelectionDrag()
        guard !blocks.isEmpty else { return }
        let start = block(at: destination)
        for step in 0...blocks.count {
            let index = (start + step) % blocks.count
            let block = blocks[index]
            guard !block.isRendered, viewed?.contains(block) != true,
                block.diff?.groups.contains(where: { $0.kind == kind }) == true
            else { continue }
            if block.isCollapsed {
                (block.isCollapsed, block.isHeld) = (false, true)
                relayout(keeping: position())
            }
            guard let layout = block.layout(metrics) else { continue }
            for (row, item) in layout.rows.enumerated() {
                guard case .digest(let digest) = item, layout.groups(of: digest).contains(where: { $0.kind == kind })
                else { continue }
                let y = tops[index] + layout.top(of: row)
                if step > 0 || y > destination + 1 { return scroll(toY: y, isAnimated: true) }
            }
        }
    }

    // MARK: Appearing

    func unveil(_ lines: [Range<Int>], in block: Block) {
        guard !Motion.isReduced, window?.occlusionState.contains(.visible) == true else { return }
        unveiling = Unveiling(block: block.id, lines: lines)
        veilTicker.start()
    }

    func advanceVeil(by time: Double) -> Bool {
        unveiling?.veil.advance(by: time)
        if unveiling?.veil.isSettled != false { unveiling = nil }
        needsDisplay = true
        return unveiling != nil
    }

    // MARK: Counting

    // Files arrive one after another. What they add up to is told once in a while, not for each of them.
    func reckon(after delay: Duration = .zero) {
        if delay == .zero { reckoner?.cancel() } else if reckoner != nil { return }
        reckoner = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            reckoner = nil
            book?.reckon(metrics.style.rules, counting: counted)
        }
    }
}

extension Digest {
    func title(_ groups: [ReadingGroup]) -> String {
        guard groups.count > 1, let first = groups.first else { return groups.first?.title ?? "" }
        let places = " in \(groups.count) places"
        if Set(groups.map(\.title)).count == 1 { return first.title + places }
        let kinds = ReadingGroup.Kind.all.filter { kind in groups.contains { $0.kind == kind } }.map(\.title)
        let names = kinds.enumerated().map { $0 == 0 ? $1 : $1.lowercased() }
        return names.dropLast().joined(separator: ", ") + (names.count > 1 ? " and " : "") + (names.last ?? "") + places
    }

    func detail(_ groups: [ReadingGroup]) -> String? {
        let details = Set(groups.map(\.detail))
        return details.count == 1 ? details.first : nil
    }
}

// The sign of a change that is only mechanical, where other lines have a plus or a minus.
@MainActor enum KindMark {
    private struct Key: Hashable {
        let symbol: String
        let tint: NSColor
        let appearance: NSAppearance.Name
    }

    private static var images: [Key: NSImage] = [:]

    static func draw(_ symbol: String, _ tint: NSColor, at center: NSPoint) {
        let key = Key(symbol: symbol, tint: tint, appearance: NSAppearance.currentDrawing().name)
        guard let image = images[key] ?? make(key) else { return }
        images[key] = image
        let origin = NSPoint(
            x: (center.x - image.size.width / 2).rounded(), y: (center.y - image.size.height / 2).rounded())
        image.draw(
            in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver, fraction: 1,
            respectFlipped: true, hints: nil)
    }

    private static func make(_ key: Key) -> NSImage? {
        let tint = NSColor(cgColor: key.tint.cgColor) ?? key.tint
        return NSImage(systemSymbolName: key.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium).applying(.init(paletteColors: [tint])))
    }
}
