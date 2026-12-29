import AppKit
import BetterGitCore

// The rows that say what a change means: how they are drawn, what they open, and the places they lead to.
extension Canvas {
    // A row by what it is about, which stays the same while others open around it.
    struct Fact: Hashable {
        let block: String
        let row: Brief.Row
        // The place in a file that the pointer is on.
        var link: Int?
    }

    private static let edge: CGFloat = 36
    // Code that is gone to comes to stand a little under the header of its file.
    private static let lead: CGFloat = 56

    // MARK: Drawing

    func draw(fact index: Int, of block: Block, _ brief: Brief, in rect: NSRect, _ context: CGContext) {
        let (row, setting, fonts) = (brief.rows[index], brief.settings[index], brief.fonts)
        if row == .edge, brief.isFollowed {
            Theme.line.setFill()
            NSRect(x: rect.minX, y: rect.maxY - 1, width: rect.width, height: 1).fill()
            return
        }
        let hover = hoveredFact.flatMap { $0.block == block.id && $0.row == row ? $0 : nil }
        let plate = NSRect(x: Self.edge, y: rect.minY + 1, width: rect.width - Self.edge - 12, height: rect.height - 2)
        if setting.isCritical { fill(plate, Theme.removedRow) }
        if hover != nil { fill(plate, Theme.plate) }

        let middle = rect.minY + setting.top + fonts.line / 2
        if case .item(let entry) = row, brief.opens(row) {
            // Scenarios say that there is more to them. Elsewhere the pointer brings it up.
            let isOpen = brief.opened.contains(entry)
            if isOpen || hover != nil || brief.source.report.kind == .tests {
                Chevron.draw(isFolded: !isOpen, in: self, top: middle - Metrics.header / 2, context)
            }
        }
        if case .group(let group) = row, brief.opens(row) {
            Chevron.draw(isFolded: brief.isFolded(group), in: self, top: middle - Metrics.header / 2, context)
        }
        if let sign = setting.sign {
            KindMark.draw(sign.symbol, color(of: sign.tone), at: NSPoint(x: 46, y: middle))
        }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        func top(of line: Int) -> CGFloat { rect.minY + setting.top + CGFloat(line) * fonts.line }
        for band in setting.bands {
            let isRemoved = band.kind == .removed
            let area = NSRect(
                x: Brief.left - 6, y: top(of: band.lines.lowerBound), width: brief.right - Brief.left + 14,
                height: CGFloat(band.lines.count) * fonts.line)
            fill(area, isRemoved ? Theme.removedRow : Theme.addedRow, radius: 4)
            let sign = label(isRemoved ? "−" : "+", font: fonts.code, color: isRemoved ? Theme.removed : Theme.added)
            draw(sign, at: NSPoint(x: Brief.left, y: area.minY + fonts.baseline), in: context)
        }
        for piece in setting.pieces {
            let isPointed = piece.link != nil && piece.link == hover?.link
            let line = label(piece.text, font: fonts[piece.face], color: isPointed ? Theme.text : color(of: piece.tone))
            let y = top(of: piece.line)
            if !piece.marks.isEmpty {
                let isRemoved = setting.bands.contains { $0.kind == .removed && $0.lines.contains(piece.line) }
                for mark in piece.marks {
                    let start = CTLineGetOffsetForStringIndex(line, mark.lowerBound, nil)
                    let end = CTLineGetOffsetForStringIndex(line, mark.upperBound, nil)
                    let area = NSRect(x: piece.x + start, y: y, width: end - start, height: fonts.line)
                    fill(area.insetBy(dx: -0.5, dy: 1.5), isRemoved ? Theme.removedMark : Theme.addedMark, radius: 3)
                }
            }
            draw(line, at: NSPoint(x: piece.x, y: y + fonts.baseline), in: context)
        }
    }

    private func fill(_ area: NSRect, _ color: NSColor, radius: CGFloat = 6) {
        color.setFill()
        NSBezierPath(roundedRect: area, xRadius: radius, yRadius: radius).fill()
    }

    private func color(of tone: Brief.Tone) -> NSColor {
        switch tone {
        case .text: Theme.text
        case .secondary: Theme.secondary
        case .faint: Theme.faint
        case .added: Theme.added
        case .removed: Theme.removed
        case .warning: Theme.warning
        case .attention: Theme.attention
        }
    }

    // MARK: The pointer

    func hit(fact index: Int, in block: Block, _ layout: Layout, x: CGFloat) -> Hit {
        guard let brief = layout.brief, brief.rows[index] != .edge else { return .other }
        let piece = brief.settings[index].pieces.first { piece in
            piece.link != nil && x >= piece.x - 4 && x < piece.x + piece.width + 4
        }
        return .fact(block, Fact(block: block.id, row: brief.rows[index], link: piece?.link))
    }

    func hover(fact: Fact?) {
        guard fact != hoveredFact else { return }
        hoveredFact = fact
        needsDisplay = true
    }

    func deed(of fact: Fact, in block: Block) -> Brief.Deed? {
        guard let brief = block.layout(metrics)?.brief, brief.rows.contains(fact.row) else { return nil }
        return brief.deed(fact.row, link: fact.link)
    }

    // What opens does so below its row, which stays under the pointer, so the same press undoes it.
    func press(_ fact: Fact, in block: Block, isWide: Bool = false) {
        guard let deed = deed(of: fact, in: block), let before = block.layout(metrics),
            let row = before.row(of: fact.row)
        else { return }
        let place = position()
        let top = visible.minY - before.top(of: row)
        switch deed {
        case .place(let place): return go(to: place, from: block)
        case .lines(let lines): return show(lines, in: block)
        case .group(let group): block.toggle(group: group)
        case .list(let list): block.extend(list)
        case .item(let entry):
            if isWide { block.toggleContext() } else { block.toggle(entry: entry) }
            if before.brief?.opened.contains(entry) != true, let lines = block.lines(ofEntry: entry) {
                unveil([lines], in: block)
            }
        }
        relayout(keeping: place)
        // Lines that opened or closed above it have moved it.
        guard let after = block.layout(metrics), let new = after.row(of: fact.row) else { return }
        let target = top + after.top(of: new)
        if abs(visible.minY - target) > 0.5 { scroll(toY: target) }
    }

    func append(_ fact: Fact, in block: Block, to menu: NSMenu) {
        guard let brief = block.layout(metrics)?.brief, brief.rows.contains(fact.row) else { return }
        // The file can change while the menu is open, and its entries with it.
        let source = brief.source.id
        let isCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return block.layout(metrics)?.brief?.source.id == source
        }
        if case .item(let entry) = fact.row {
            if brief.opens(fact.row), let lines = brief.lines[entry] {
                menu.append(brief.opened.contains(entry) ? "Fold These Lines" : "Show These Lines") { [weak self] in
                    if isCurrent() { self?.press(fact, in: block) }
                }
                menu.append("Show in Source") { [weak self] in
                    guard isCurrent() else { return }
                    self?.turn(block)
                    self?.show(lines, in: block)
                }
            }
            menu.append("Copy Text") { NSPasteboard.general.copy(brief.words(fact.row)) }
        }
        if let title = title(of: brief.deed(fact.row, link: fact.link)) {
            menu.append(title) { [weak self] in
                if isCurrent() { self?.press(fact, in: block) }
            }
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
    }

    private func title(of deed: Brief.Deed?) -> String? {
        switch deed {
        case .place(let place):
            "Go to \((place.path as NSString).lastPathComponent), Line \(place.line)"
                + (place.side == .left ? " in the Old Version" : "")
        case .lines: "Go to Code"
        case .group: "Open or Fold"
        case .list: "Show All"
        case .item, nil: nil
        }
    }

    // MARK: Going to a place

    // A place is looked for in the change it was named in first. Files that are not part of it, and lines that its
    // hunks leave out, are opened by the browser in the version the place is in.
    func go(to place: SemanticLocation, from block: Block) {
        guard let index = blocks.firstIndex(where: { $0.owner == block.owner && $0.isNamed(place.path, place.side) }),
            blocks[index].isPending || lines(at: place, in: blocks[index]) != nil
        else {
            onPlace?(place, block)
            return
        }
        clearReviewLocation()
        let target = blocks[index]
        if target.isCollapsed {
            (target.isCollapsed, target.isHeld) = (false, true)
            relayout(keeping: position())
        }
        expect(place, in: target.id)
        // Until its lines are there the file is what there is to see.
        if pendingPlace != nil { scroll(toY: tops[index]) }
    }

    // Goes there now, or as soon as the lines are there.
    func expect(_ place: SemanticLocation, in id: String) {
        pendingPlace = (id, place)
        resolvePlace()
    }

    func resolvePlace() {
        guard metrics.width > 0, let (id, place) = pendingPlace,
            let index = blocks.firstIndex(where: { $0.id == id }), !blocks[index].isPending
        else { return }
        let block = blocks[index]
        pendingPlace = nil
        guard let lines = lines(at: place, in: block) else {
            // A file by itself has no other place to look in.
            guard block.change != nil, onPlace != nil else { return scroll(toY: tops[index]) }
            // The view this may be called from is still being brought up to date.
            DispatchQueue.main.async { [weak self] in self?.onPlace?(place, block) }
            return
        }
        if block.isRendered { block.turn() }
        show(lines, in: block)
    }

    // The lines of a place whose beginning is there to go to.
    private func lines(at place: SemanticLocation, in block: Block) -> Range<Int>? {
        guard let diff = block.diff else { return nil }
        let index = Diff.Index(diff)
        guard index.lines(at: SemanticLocation(place.path, place.side, place.line)) != nil else { return nil }
        return index.lines(at: place)
    }

    // Brings lines up in the code and marks them until the reader goes on. Of a long stretch its first line will do.
    func show(_ lines: Range<Int>, in block: Block) {
        guard let index = blocks.firstIndex(where: { $0 === block }), let diff = block.diff,
            diff.lines.indices.contains(lines.lowerBound), lines.upperBound <= diff.lines.count, !lines.isEmpty
        else { return }
        let marked = lines.count > 12 ? lines.lowerBound..<(lines.lowerBound + 1) : lines
        block.uncover(marked)
        relayout(keeping: position())
        let last = marked.upperBound - 1
        let side: Side = diff.lines[last].kind == .removed ? .left : .right
        reviewLocation = ReviewLocation(
            diff: diff.id, first: marked.lowerBound, last: last, side: side,
            ranges: Dictionary(uniqueKeysWithValues: marked.map { ($0, 0..<diff.lines[$0].text.utf16.count) }))
        needsDisplay = true
        func start() -> CGFloat {
            guard let layout = block.layout(metrics), let row = layout.row(of: marked.lowerBound) else {
                return tops[index]
            }
            return tops[index] + layout.top(of: row) - Self.lead
        }
        // The eye can follow a short way. A long one would only rush past.
        scroll(toY: start(), isAnimated: abs(start() - visible.minY) < visible.height)
        guard !isGliding else { return }
        // The comments and notes on the way have their true height once they are near.
        arrange()
        scroll(toY: start())
    }

    // MARK: For those who hear it

    override func accessibilityChildren() -> [Any]? {
        var current: [Fact: NSAccessibilityElement] = [:]
        var shown: [Any] = []
        for index in blocks(in: visible) where !blocks[index].isCollapsed && blocks[index].isBrief {
            let block = blocks[index]
            guard let layout = block.layout(metrics), let brief = layout.brief else { continue }
            let origin = tops[index] + Metrics.header
            for (row, kind) in layout.rows.enumerated() {
                guard case .fact(let number) = kind, origin + layout.top(of: row + 1) > visible.minY else { continue }
                let y = origin + layout.top(of: row)
                guard y < visible.maxY else { break }
                let words = brief.words(brief.rows[number])
                guard !words.isEmpty else { continue }
                let fact = Fact(block: block.id, row: brief.rows[number])
                let element = factElements[fact] ?? FactElement(self, block, fact)
                element.setAccessibilityParent(self)
                // The parent space of an accessibility element starts at the bottom, even in a flipped view.
                let height = layout.height(of: row)
                element.setAccessibilityFrameInParentSpace(
                    NSRect(x: 0, y: bounds.height - y - height, width: metrics.width, height: height))
                let deed = brief.deed(fact.row)
                element.setAccessibilityRole(deed == nil ? .staticText : .button)
                element.setAccessibilityLabel(words)
                if case .item(let entry)? = deed { element.setAccessibilityExpanded(brief.opened.contains(entry)) }
                if case .group(let group)? = deed { element.setAccessibilityExpanded(!brief.isFolded(group)) }
                current[fact] = element
                shown.append(element)
            }
        }
        factElements = current
        return shown + (super.accessibilityChildren() ?? [])
    }

    private final class FactElement: NSAccessibilityElement {
        private weak var canvas: Canvas?
        private weak var block: Block?
        private let fact: Fact

        init(_ canvas: Canvas, _ block: Block, _ fact: Fact) {
            self.canvas = canvas
            self.block = block
            self.fact = fact
        }

        override func accessibilityPerformPress() -> Bool {
            MainActor.assumeIsolated { [canvas, block, fact] in
                guard let canvas, let block, canvas.deed(of: fact, in: block) != nil else { return false }
                canvas.press(fact, in: block)
                return true
            }
        }
    }
}
