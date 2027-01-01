import AppKit
import BetterGitCore

extension Canvas {
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        Theme.surface.setFill()
        dirtyRect.fill()
        guard metrics.width > 0 else { return }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        isDrawing = true
        defer { isDrawing = false }
        let now = ProcessInfo.processInfo.systemUptime
        for index in blocks(in: dirtyRect) {
            let block = blocks[index]
            if block.seen == nil, block.isCollapsed || !block.isPending { block.seen = now }
            guard !block.isCollapsed else { continue }
            let top = tops[index] + Metrics.header
            if block.isRendered {
                drawSheet(of: block, at: top, in: dirtyRect, context)
                continue
            }
            switch block.content {
            case .loading, .cover: continue
            case .band(let part): draw(part, under: index, context)
            case .note(let text):
                let line = label(block.notice ?? text, font: .systemFont(ofSize: 13), color: Theme.secondary)
                draw(line, at: NSPoint(x: 38, y: top + 36), in: context)
            case .ready(let diff):
                guard let layout = block.layout(metrics) else { continue }
                var row = layout.row(at: dirtyRect.minY - top)
                while row < layout.rows.count, top + layout.top(of: row) < dirtyRect.maxY {
                    let rect = NSRect(
                        x: 0, y: top + layout.top(of: row), width: metrics.width, height: layout.height(of: row))
                    draw(layout.rows[row], of: block, layout, diff, in: rect, context)
                    drawVeil(over: layout.rows[row], of: block, in: rect)
                    row += 1
                }
            }
        }
    }

    // The title of a part says what follows and how much of it there is, set like the headers of the files under it.
    private func draw(_ part: Part, under index: Int, _ context: CGContext) {
        let files = files(under: index)
        let top = tops[index + 1] - Metrics.header
        Chevron.draw(isFolded: files.allSatisfy(\.isCollapsed), in: self, top: top, context)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let baseline = top + FileHeader.baseline(of: FileHeader.nameFont, in: Metrics.header)
        let title = label(part.title, font: FileHeader.nameFont, color: Theme.text)
        draw(title, at: NSPoint(x: 38, y: baseline), in: context)
        let count = label(Subject.count(files.count, "file"), font: FileHeader.titleFont, color: Theme.secondary)
        draw(
            count, at: NSPoint(x: 38 + CTLineGetTypographicBounds(title, nil, nil, nil) + 10, y: baseline),
            in: context)

        var (additions, deletions, threads) = (0, 0, 0)
        for file in files {
            additions += file.change?.additions ?? 0
            deletions += file.change?.deletions ?? 0
            threads += file.openThreads
        }
        var pieces: [(text: String, color: NSColor, gap: CGFloat)] = []
        if deletions > 0 { pieces.append(("−\(deletions.formatted())", Theme.removed, 8)) }
        if additions > 0 { pieces.append(("+\(additions.formatted())", Theme.added, 14)) }
        if threads > 0 { pieces.append((Subject.count(threads, "open thread"), Theme.attention, 14)) }
        // The figures stand where those of the headers do.
        var right = metrics.width - (files.contains(where: \.hasFaces) ? 112 : 82)
        for piece in pieces {
            let line = label(piece.text, font: FileHeader.countFont, color: piece.color)
            right -= CTLineGetTypographicBounds(line, nil, nil, nil)
            draw(line, at: NSPoint(x: right, y: baseline), in: context)
            right -= piece.gap
        }
    }

    private func draw(
        _ row: Layout.Row, of block: Block, _ layout: Layout, _ diff: Diff, in rect: NSRect, _ context: CGContext
    ) {
        func draw(_ line: Int?, _ side: Side?, in rect: NSRect) {
            let group = line.flatMap(layout.group)
            self.draw(line, side: side, of: block, diff, group, in: rect, context)
            if let group { drawRail(for: group, in: rect) }
        }
        switch row {
        case .line(let index): draw(index, nil, in: rect)
        case .digest(let digest): self.draw(digest, of: block, layout, diff, in: rect, context)
        case .pair(let left, let right):
            var half = rect
            half.size.width = metrics.columnWidth
            draw(left, .left, in: half)
            half.origin.x = metrics.columnWidth
            draw(right, .right, in: half)
            Theme.line.setFill()
            NSRect(x: metrics.columnWidth, y: rect.minY, width: 1, height: rect.height).fill()
        case .gap(let range):
            let isHovered = hoveredGap?.block == block.id && hoveredGap?.range == range
            drawSeparator(
                in: rect, isHovered: isHovered, title: "\(range.count) unchanged lines",
                scope: diff.scope(of: range.upperBound), diff, context)
        case .hunk(let index):
            drawSeparator(
                in: rect, isHovered: false, title: "Lines not loaded", scope: diff.scope(of: index), diff, context)
        case .fact(let index):
            if let brief = layout.brief { self.draw(fact: index, of: block, brief, in: rect, context) }
        case .thread, .annotation: break
        }
    }

    private func drawSeparator(
        in rect: NSRect, isHovered: Bool, title: String, scope: String?, _ diff: Diff, _ context: CGContext
    ) {
        drawSeparator(
            in: rect, isHovered: isHovered, title: title, scope: scope, gutter: metrics.gutter(diff.digits),
            edge: metrics.numberEdge(diff.digits), context)
    }

    // What a row that stands for lines fills. It starts where the edge along an open group does.
    static func plate(in row: NSRect) -> NSRect { row.insetBy(dx: 6, dy: 3) }

    func drawSeparator(
        in rect: NSRect, isHovered: Bool, title: String, scope: String?, gutter: CGFloat, edge: CGFloat,
        _ context: CGContext
    ) {
        (isHovered ? Theme.hover : Theme.raised).setFill()
        context.fill(plate: Self.plate(in: rect))
        let baseline = rect.midY + 4
        let dots = label("⋯", font: .systemFont(ofSize: 14, weight: .semibold), color: Theme.secondary)
        draw(dots, at: NSPoint(x: edge - CTLineGetTypographicBounds(dots, nil, nil, nil), y: baseline), in: context)
        let text = label(title, font: .systemFont(ofSize: 12.5), color: isHovered ? Theme.text : Theme.secondary)
        draw(text, at: NSPoint(x: gutter, y: baseline), in: context)
        guard let scope else { return }
        let start = gutter + CTLineGetTypographicBounds(text, nil, nil, nil) + 16
        let limit = Int((rect.width - start - Metrics.trailing) / metrics.numberAdvance)
        guard limit > 8 else { return }
        let hint = label(
            scope.count > limit ? scope.prefix(limit - 1) + "…" : scope, font: metrics.numberFont, color: Theme.faint)
        draw(hint, at: NSPoint(x: start, y: baseline), in: context)
    }

    private func draw(
        _ index: Int?, side: Side?, of block: Block, _ diff: Diff, _ group: ReadingGroup?, in rect: NSRect,
        _ context: CGContext
    ) {
        guard let index else {
            Theme.raised.setFill()
            rect.fill()
            return
        }
        let line = diff.lines[index]
        let ink = ink()
        let tint: (row: CGColor, mark: NSColor, ink: CGColor, sign: CTLine)? =
            switch line.kind {
            case .context: nil
            case .added: (ink.addedRow, Theme.addedMark, ink.added, ink.plus)
            case .removed: (ink.removedRow, Theme.removedMark, ink.removed, ink.minus)
            }
        if let tint {
            context.setFillColor(ink.row(line.kind, in: group) ?? tint.row)
            context.fill(rect)
        }
        let baseline = rect.minY + metrics.baseline
        let number = side == .left || line.kind == .removed ? line.old : line.new
        let edge = rect.minX + metrics.numberEdge(diff.digits)
        context.setFillColor(tint?.ink ?? ink.faint)
        draw(number, endingAt: edge, baseline: baseline, ink, in: context)
        if let tint { draw(tint.sign, at: NSPoint(x: edge + 10, y: baseline), in: context) }

        let origin = NSPoint(x: rect.minX + metrics.gutter(diff.digits), y: rect.minY)
        let pieces = pieces(diff, index)
        if let tint { for mark in line.marks { fill(mark, tint.mark, pieces, origin) } }
        for note in block.annotations
        where (side == nil || side == note.segment.side) && !block.isFolded(note.segment) {
            if let range = note.location.ranges[index] {
                fill(range, Theme.attention.withAlphaComponent(0.12), pieces, origin)
            }
        }
        if let target = reviewLocation, target.diff == diff.id, side == nil || side == target.side,
            let range = target.ranges[index]
        {
            fill(range, Theme.attention.withAlphaComponent(0.30), pieces, origin)
        }
        if let matches = search.matches[diff.id]?[index] {
            for match in matches {
                fill(match, search.isCurrent(diff.id, index, match) ? Theme.currentMatch : Theme.match, pieces, origin)
            }
        }
        if let range = selectedRange(in: block, line: index, of: line, side: side) {
            let isKey = window?.isKeyWindow == true && window?.firstResponder === self
            fill(
                range, isKey ? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor, pieces, origin,
                isFullHeight: true)
        }
        for (row, piece) in pieces.enumerated() {
            draw(
                piece.text, at: NSPoint(x: origin.x + piece.inset, y: baseline + CGFloat(row) * metrics.lineHeight),
                in: context)
        }
        if let group, group.kind == .formatting || group.kind == .blankLines, tint != nil {
            drawSpacing(of: line, pieces, at: origin, ink, context)
        }
    }

    private func fill(
        _ range: Range<Int>, _ color: NSColor, _ pieces: [Fragment], _ origin: NSPoint, isFullHeight: Bool = false
    ) {
        color.setFill()
        for (row, piece) in pieces.enumerated() {
            let extent = CTLineGetStringRange(piece.text)
            let start = max(range.lowerBound, extent.location)
            let end = min(range.upperBound, extent.location + extent.length)
            guard start < end || (range.isEmpty && isFullHeight && row == pieces.count - 1) else { continue }
            let left = CTLineGetOffsetForStringIndex(piece.text, start, nil)
            let right = max(CTLineGetOffsetForStringIndex(piece.text, end, nil), left + (range.isEmpty ? 5 : 0))
            let y = origin.y + CGFloat(row) * metrics.lineHeight
            let rect = NSRect(x: origin.x + piece.inset + left, y: y, width: right - left, height: metrics.lineHeight)
            if isFullHeight {
                rect.fill()
            } else {
                NSBezierPath(roundedRect: rect.insetBy(dx: -0.5, dy: 1.5), xRadius: 3, yRadius: 3).fill()
            }
        }
    }

    func draw(_ line: CTLine, at point: NSPoint, in context: CGContext) {
        context.textPosition = point
        CTLineDraw(line, context)
    }

    func label(_ text: some StringProtocol, font: NSFont, color: NSColor) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: String(text), attributes: attributes))
    }

    func pieces(_ diff: Diff, _ index: Int) -> [Fragment] {
        let limit = metrics.columns(diff.digits)
        let key = FragmentKey(diff: diff.id, line: index, limit: limit)
        if let cached = fragments[key] { return cached }
        if fragments.count > 4000 { fragments = [:] }
        var result: [Fragment] = []
        if isDrawing {
            result = typeset(diff, index, limit: limit)
        } else {
            effectiveAppearance.performAsCurrentDrawingAppearance { result = typeset(diff, index, limit: limit) }
        }
        fragments[key] = result
        return result
    }

    // A line number is set from the digits of its font, right to left from where it ends, in the color that is set.
    private func draw(_ number: Int, endingAt edge: CGFloat, baseline: CGFloat, _ ink: Ink, in context: CGContext) {
        var rest = max(number, 0)
        var x = edge
        var count = 0
        withUnsafeTemporaryAllocation(of: CGGlyph.self, capacity: 20) { glyphs in
            withUnsafeTemporaryAllocation(of: CGPoint.self, capacity: 20) { places in
                // Glyphs are placed in the space of the text, which is upside down here and starts where the
                // last line was drawn.
                repeat {
                    x -= ink.digitAdvance
                    glyphs[count] = ink.digits[rest % 10]
                    places[count] = CGPoint(x: x, y: -baseline)
                    count += 1
                    rest /= 10
                } while rest > 0 && count < 20
                context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                if let first = glyphs.baseAddress, let place = places.baseAddress {
                    CTFontDrawGlyphs(ink.digitFont, first, place, count, context)
                }
            }
        }
    }

    // What every line is drawn with, made once for a style and an appearance. It is asked for while the appearance
    // of the canvas is the one that draws.
    func ink() -> Ink {
        if let mixed { return mixed }
        let ink = Ink(metrics)
        mixed = ink
        return ink
    }

    private func typeset(_ diff: Diff, _ index: Int, limit: Int) -> [Fragment] {
        let line = diff.lines[index]
        let ink = ink()
        let text = NSMutableAttributedString(string: line.text, attributes: ink.plain)
        for span in diff.spans[line.spans] where Int(span.end) <= text.length {
            text.addAttribute(
                Ink.color, value: ink.tokens[Int(span.token.rawValue)],
                range: NSRange(location: Int(span.start), length: Int(span.end - span.start)))
        }
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        let wrap = Cells.wrap(line, limit: limit)
        return wrap.starts.enumerated().map { row, start in
            let end = row + 1 < wrap.starts.count ? wrap.starts[row + 1] : text.length
            let piece = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: end - start))
            return Fragment(text: piece, start: start, inset: row == 0 ? 0 : CGFloat(wrap.hang) * metrics.advance)
        }
    }
}

struct Ink {
    static let color = NSAttributedString.Key(kCTForegroundColorAttributeName as String)

    let faint, added, removed, addedRow, removedRow, addedHush, removedHush, movedRow: CGColor
    let tokens: [CGColor]
    let plain: [NSAttributedString.Key: Any]
    let plus, minus: CTLine
    let digits: [CGGlyph]
    let digitFont: CTFont
    let digitAdvance: CGFloat

    // Code that moved is neither new nor gone, and what is only spelled in another way stands back.
    func row(_ kind: Line.Kind, in group: ReadingGroup?) -> CGColor? {
        guard let group else { return nil }
        if group.kind == .relocation { return movedRow }
        guard group.isAutomatic else { return nil }
        return kind == .added ? addedHush : removedHush
    }

    @MainActor init(_ metrics: Metrics) {
        (faint, added, removed) = (Theme.faint.cgColor, Theme.added.cgColor, Theme.removed.cgColor)
        (addedRow, removedRow) = (Theme.addedRow.cgColor, Theme.removedRow.cgColor)
        (addedHush, removedHush) = (Theme.addedHush.cgColor, Theme.removedHush.cgColor)
        movedRow = Theme.movedRow.cgColor
        tokens = Token.allCases.map { Theme.color($0).cgColor }
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        paragraph.defaultTabInterval = metrics.advance * CGFloat(Cells.tab)
        plain = [.font: metrics.font, .paragraphStyle: paragraph, Self.color: Theme.text.cgColor]
        // The signs and the digits take the color that is set when they are drawn.
        let inked: [NSAttributedString.Key: Any] = [
            .font: metrics.font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        plus = CTLineCreateWithAttributedString(NSAttributedString(string: "+", attributes: inked))
        minus = CTLineCreateWithAttributedString(NSAttributedString(string: "−", attributes: inked))
        // Shaping gives the digits their equal width, which the plain glyphs of the font do not have.
        let shaped = CTLineCreateWithAttributedString(
            NSAttributedString(string: "0123456789", attributes: [.font: metrics.numberFont]))
        var glyphs: [CGGlyph] = []
        var font = metrics.numberFont as CTFont
        for run in CTLineGetGlyphRuns(shaped) as? [CTRun] ?? [] {
            var part = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(), &part)
            glyphs += part
            if let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] {
                font = used as! CTFont
            }
        }
        digits = glyphs.count == 10 ? glyphs : [CGGlyph](repeating: glyphs.first ?? 0, count: 10)
        digitFont = font
        digitAdvance = metrics.numberAdvance
    }
}
