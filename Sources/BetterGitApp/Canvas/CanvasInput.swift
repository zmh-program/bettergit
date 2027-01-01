import AppKit
import BetterGitCore

extension Canvas {
    enum Hit {
        case band(Block)
        case gap(Block, Range<Int>)
        case digest(Block, Digest, isLink: Bool)
        case fact(Block, Fact)
        case text(Block, Side?, Selection.Caret, isGutter: Bool)
        case other
    }

    enum Step { case chapter, file, edit, thread, note, match }

    private static let lead: CGFloat = 88

    func hit(_ point: NSPoint) -> Hit {
        guard !blocks.isEmpty, point.y >= tops[0] else { return .other }
        let index = block(at: point.y)
        let block = blocks[index]
        if block.band != nil { return point.y >= tops[index + 1] - Metrics.header ? .band(block) : .other }
        let y = point.y - tops[index] - Metrics.header
        if block.isRendered, !block.isCollapsed, y >= 0, let sheet = block.sheet(metrics), y < sheet.height,
            !sheet.rows.isEmpty
        {
            if case .gap(let range) = sheet.rows[sheet.row(at: y)] { return .gap(block, range) }
            return .other
        }
        guard y >= 0, !block.isCollapsed, let diff = block.diff, let layout = block.layout(metrics), y < layout.height
        else { return .other }
        let row = layout.row(at: y)
        let isRight = metrics.style.isSplit && point.x >= metrics.columnWidth
        let line: Int?
        switch layout.rows[row] {
        case .gap(let range): return .gap(block, range)
        case .digest(let digest): return hit(digest, in: block, layout, diff, x: point.x)
        case .fact(let index): return hit(fact: index, in: block, layout, x: point.x)
        case .hunk, .thread, .annotation: return .other
        case .line(let index): line = index
        case .pair(let left, let right): line = isRight ? right : left
        }
        guard let line else { return .other }
        let edge = isRight ? metrics.columnWidth : 0
        if let rail = railHit(line, in: block, layout, x: point.x - edge) { return rail }
        let origin = edge + metrics.gutter(diff.digits)
        let caret = Selection.Caret(
            line: line, offset: offset(in: diff, line, x: point.x - origin, y: y - layout.top(of: row)))
        return .text(
            block, metrics.style.isSplit ? (isRight ? .right : .left) : nil, caret, isGutter: point.x < origin - 4)
    }

    private func offset(in diff: Diff, _ line: Int, x: CGFloat, y: CGFloat) -> Int {
        let pieces = pieces(diff, line)
        let piece = pieces[max(0, min(Int(y / metrics.lineHeight), pieces.count - 1))]
        let index = CTLineGetStringIndexForPosition(piece.text, CGPoint(x: max(0, x - piece.inset), y: 0))
        return index == kCFNotFound ? piece.start : index
    }

    override func mouseDown(with event: NSEvent) {
        clearReviewLocation()
        endSelectionDrag()
        clearRenderedSelection()
        let isCatch = catchGlide()
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let target = hit(point)
        // Code that is caught on its way takes the caret where it stops. It opens and folds nothing.
        if isCatch {
            guard case .text = target else { return }
        }
        switch target {
        case .band(let band): toggle(part: band)
        case .gap(let block, let range):
            reveal(range, in: block, all: event.modifierFlags.contains(.option))
        case .digest(let block, let digest, let isLink):
            if isLink {
                follow(digest, in: block)
            } else {
                toggle(digest, in: block, isWide: event.modifierFlags.contains(.option))
            }
        case .fact(let block, let fact):
            press(fact, in: block, isWide: event.modifierFlags.contains(.option))
        case .text(let block, let side, let caret, let isGutter):
            guard let diff = block.diff else { return }
            let clicks = isGutter ? 3 : event.clickCount
            if event.modifierFlags.contains(.shift), let current = selection, current.block == block.id,
                current.side == side
            {
                selection?.head = caret..<caret
            } else {
                let unit = unit(at: caret, clicks: clicks, in: diff)
                selection = Selection(block: block.id, side: side, anchor: unit, head: unit)
            }
            needsDisplay = true
            selectionDrag = SelectionDrag(
                block: block, diff: diff, clicks: clicks, scroll: DragScroll(event.locationInWindow))
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(endSelectionDrag), name: NSWindow.didResignKeyNotification, object: window
                )
            }
        case .other:
            selection = nil
            needsDisplay = true
        }
    }

    struct SelectionDrag {
        let block: Block
        let diff: Diff
        let clicks: Int
        var scroll: DragScroll
    }

    override func mouseDragged(with event: NSEvent) {
        guard selectionDrag != nil else { return }
        selectionDrag?.scroll.point = event.locationInWindow
        updateSelectionHead()
        if selectionDrag != nil, window != nil { selectionTicker.start() }
    }

    // The pointer can be let go further on than it was last seen moving.
    override func mouseUp(with event: NSEvent) {
        if selectionDrag != nil {
            selectionDrag?.scroll.point = event.locationInWindow
            updateSelectionHead()
        }
        endSelectionDrag()
    }

    override func cancelOperation(_ sender: Any?) {
        endSelectionDrag()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        endSelectionDrag()
        pressMonitor.map(NSEvent.removeMonitor)
        pressMonitor = nil
        super.viewWillMove(toWindow: newWindow)
    }

    // A selection belongs to one side of a split diff, and to both where the sides are one. It keeps its lines when
    // the sides part or join: together they are all that lies between its ends, apart what the side of its last line
    // holds of that.
    func carrySelection() {
        guard let chosen = selection else { return }
        var side: Side?
        if metrics.style.isSplit {
            let line = blocks.first { $0.id == chosen.block }?.diff?.lines[safe: chosen.head.lowerBound.line]
            side = line?.kind == .removed ? .left : .right
        }
        selection = Selection(block: chosen.block, side: side, anchor: chosen.anchor, head: chosen.head)
    }

    @objc func endSelectionDrag() {
        guard selectionDrag != nil else { return }
        selectionTicker.stop()
        selectionDrag = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
    }

    // The pointer stays in window coordinates. A wheel or trackpad can move the code beneath it without a drag event.
    func updateSelectionHead() {
        guard let drag = selectionDrag, let selection, selection.block == drag.block.id,
            !drag.block.isCollapsed, drag.block.diff === drag.diff,
            let caret = nearest(to: convert(drag.scroll.point, from: nil), in: drag.block, drag.diff, selection.side)
        else { return endSelectionDrag() }
        let head = unit(at: caret, clicks: drag.clicks, in: drag.diff)
        guard head != selection.head else { return }
        self.selection?.head = head
        needsDisplay = true
    }

    @discardableResult func advanceSelection(by time: Double) -> Bool {
        guard let drag = selectionDrag, let index = blocks.firstIndex(where: { $0 === drag.block }),
            !drag.block.isCollapsed, drag.block.diff === drag.diff, let layout = drag.block.layout(metrics)
        else { return false }
        let top = tops[index]
        guard
            let next = selectionDrag?.scroll.next(
                in: self, by: time, from: top, to: top + Metrics.header + layout.height, pinned: Metrics.header)
        else { return false }
        if next != visible.minY { scroll(toY: next) }
        return selectionDrag != nil
    }

    private func nearest(to point: NSPoint, in block: Block, _ diff: Diff, _ side: Side?) -> Selection.Caret? {
        guard let index = blocks.firstIndex(where: { $0 === block }), let layout = block.layout(metrics) else {
            return nil
        }
        let top = visible.minY
        let pointer = top > tops[index] ? max(point.y, top + Metrics.header) : point.y
        let y = pointer - tops[index] - Metrics.header
        func line(_ row: Int) -> Int? {
            if case .pair(let left, let right) = layout.rows[row] { return side == .left ? left : right }
            return layout.line(in: row)
        }
        let row = layout.row(at: max(0, min(y, layout.height - 1)))
        guard !layout.rows.isEmpty else { return nil }
        let found =
            stride(from: row, through: 0, by: -1).first { line($0) != nil }
            ?? ((row + 1)..<layout.rows.count).first { line($0) != nil }
        guard let found, let target = line(found) else { return nil }
        if found < row { return .init(line: target, offset: diff.lines[target].text.utf16.count) }
        if found > row || y < 0 { return .init(line: target, offset: 0) }
        if y >= layout.height { return .init(line: target, offset: diff.lines[target].text.utf16.count) }
        let origin = (side == .right ? metrics.columnWidth : 0) + metrics.gutter(diff.digits)
        return .init(line: target, offset: offset(in: diff, target, x: point.x - origin, y: y - layout.top(of: found)))
    }

    private func unit(at caret: Selection.Caret, clicks: Int, in diff: Diff) -> Range<Selection.Caret> {
        let text = diff.lines[caret.line].text
        if clicks >= 3 {
            return .init(line: caret.line, offset: 0)..<(.init(line: caret.line, offset: text.utf16.count))
        }
        guard clicks == 2, !text.isEmpty else { return caret..<caret }
        let range = NSAttributedString(string: text).doubleClick(at: min(caret.offset, text.utf16.count - 1))
        return .init(line: caret.line, offset: range.location)..<(.init(line: caret.line, offset: NSMaxRange(range)))
    }

    func selectedRange(in block: Block, line index: Int, of line: Line, side: Side?) -> Range<Int>? {
        guard let selection, selection.block == block.id, selection.side == side else { return nil }
        return selection.range(on: index, length: line.text.utf16.count)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let superview, hitTest(superview.convert(point, from: self)) === self else { return leave() }
        switch hit(point) {
        case .gap(let block, let range):
            NSCursor.pointingHand.set()
            hover(nil as Hover?)
            hover(fact: nil)
            hover(gap: (block.id, range))
        case .digest(let block, let digest, let isLink):
            NSCursor.pointingHand.set()
            hover(gap: nil)
            hover(fact: nil)
            hover(Hover(block: block.id, digest: digest, isLink: isLink))
        case .fact(let block, let fact):
            let leads = deed(of: fact, in: block) != nil
            (leads ? NSCursor.pointingHand : .arrow).set()
            hover(gap: nil)
            hover(nil as Hover?)
            hover(fact: leads ? fact : nil)
        case .text(_, _, _, let isGutter):
            (isGutter ? NSCursor.arrow : .iBeam).set()
            leave()
        case .band, .other:
            NSCursor.arrow.set()
            leave()
        }
    }

    override func mouseExited(with event: NSEvent) { leave() }

    private func leave() {
        hover(gap: nil)
        hover(nil as Hover?)
        hover(fact: nil)
    }

    private func hover(gap: (block: String, range: Range<Int>)?) {
        guard gap?.block != hoveredGap?.block || gap?.range != hoveredGap?.range else { return }
        hoveredGap = gap
        needsDisplay = true
    }

    func reveal(_ range: Range<Int>, in block: Block, all: Bool) {
        let step = block.isRendered ? 12 : 30
        let place = position()
        if all || range.count <= 2 * step {
            block.reveal(range)
        } else {
            let count = block.count
            if range.lowerBound > 0 { block.reveal(range.lowerBound..<(range.lowerBound + step)) }
            if range.upperBound < count { block.reveal((range.upperBound - step)..<range.upperBound) }
        }
        hoveredGap = nil
        relayout(keeping: place)
    }

    func perform(_ action: FileHeader.Action, on block: Block) {
        guard let page = book?.page(owning: block) else { return }
        let location = page.subject.repo.location(of: block.path, in: page.subject)
        switch action {
        case .toggle: toggle(block)
        case .expand:
            let place = position()
            if block.isCollapsed { block.isCollapsed = false }
            block.toggleContext()
            relayout(keeping: place)
        case .copyPath:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(block.path, forType: .string)
        case .view: setViewed(viewed?.contains(block) != true, block)
        case .turn: turn(block)
        case .open: NSWorkspace.shared.open(location)
        case .reveal: NSWorkspace.shared.activateFileViewerSelecting([location])
        }
    }

    private func toggle(_ block: Block) {
        guard let index = blocks.firstIndex(where: { $0 === block }) else { return }
        let isPinned = visible.minY > tops[index]
        let place = position()
        block.isCollapsed.toggle()
        block.isHeld = !block.isCollapsed
        relayout(keeping: isPinned ? Position(block: block.id) : place)
    }

    // The files that stand under the title of a part.
    func files(under index: Int) -> ArraySlice<Block> {
        guard let part = blocks[safe: index]?.band else { return [] }
        return blocks[(index + 1)...].prefix { $0.isFile && $0.part == part }
    }

    // The title of a part folds its files, and opens them when all of them are folded.
    func toggle(part band: Block) {
        guard let index = blocks.firstIndex(where: { $0 === band }) else { return }
        let files = files(under: index)
        let isFolding = files.contains { !$0.isCollapsed }
        let place = position()
        for file in files {
            file.isCollapsed = isFolding
            file.isHeld = !isFolding
        }
        relayout(keeping: place)
    }

    // A viewed file folds away. Unread again, it opens.
    private func setViewed(_ isViewed: Bool, _ block: Block) {
        guard let viewed, block.mark != nil, let index = blocks.firstIndex(where: { $0 === block }) else { return }
        viewed.set(isViewed, block)
        let isPinned = visible.minY > tops[index]
        let place = position()
        block.isCollapsed = isViewed
        block.isHeld = false
        relayout(keeping: isPinned ? Position(block: block.id) : place)
    }

    // The files that count and hold nothing to read, as long as they are not marked yet.
    var spared: [Block] {
        guard let viewed else { return [] }
        let categories = counted.categories
        return blocks.filter { block in
            block.isFile && block.mark != nil && block.categories.isDisjoint(with: categories)
                && !viewed.contains(block) && block.tally(metrics.style.rules).isSpared
        }
    }

    func markSpared() {
        let files = spared
        guard let viewed, !files.isEmpty else { return }
        let place = position()
        for block in files {
            viewed.set(true, block)
            (block.isCollapsed, block.isHeld) = (true, false)
        }
        relayout(keeping: place)
    }

    // Marks the file under the eye and brings up the one after it, so pressing again goes on through the files.
    func toggleViewed() {
        endSelectionDrag()
        guard !blocks.isEmpty, let viewed else { return }
        let top = block(at: max(visible.minY + 1, tops[0]))
        guard let index = blocks.indices[top...].first(where: { blocks[$0].isFile }), blocks[index].mark != nil
        else { return }
        let isViewed = !viewed.contains(blocks[index])
        setViewed(isViewed, blocks[index])
        guard isViewed, let next = blocks.indices[(index + 1)...].first(where: { blocks[$0].isFile }) else { return }
        scroll(toY: tops[next])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard !catchGlide(), !blocks.isEmpty, point.y >= tops[0] else { return nil }
        let block = blocks[block(at: point.y)]
        guard block.isFile, let page = book?.page(owning: block) else { return nil }
        let menu = NSMenu()
        if case .digest(_, let digest, _) = hit(point) { append(digest, in: block, to: menu) }
        if case .fact(_, let fact) = hit(point) { append(fact, in: block, to: menu) }
        // What is selected in another file is not what this menu is about.
        if let selection, !selection.span.isEmpty, selection.block == block.id {
            menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "Copy with Location", action: #selector(copyQuote(_:)), keyEquivalent: "")
            menu.addItem(withTitle: "Copy Location", action: #selector(copyLocation(_:)), keyEquivalent: "")
            menu.append("Explain Selection") { [weak self] in self?.explain() }
            menu.addItem(.separator())
        }
        if canExplain(block, in: page) { menu.append("Explain File") { [weak self] in self?.explain(block) } }
        if block.mark != nil, let viewed {
            menu.append(viewed.contains(block) ? "Mark as Unread" : "Mark as Viewed") { [weak self] in
                self?.perform(.view, on: block)
            }
        }
        menu.append("Copy Path") { [weak self] in self?.perform(.copyPath, on: block) }
        if block.hasFaces {
            let other = block.hasMeaning ? "Show Semantic Diff" : "Show Rendered"
            menu.append(block.isRendered || block.isBrief ? "Show Source" : other) { [weak self] in
                self?.perform(.turn, on: block)
            }
        }
        if block.canExpand {
            let titles = block.isBare ? ("Fold All Lines", "Show All Lines") : ("Show Changes Only", "Show Full File")
            menu.append(block.isFullyRevealed ? titles.0 : titles.1) { [weak self] in
                self?.perform(.expand, on: block)
            }
        }
        guard FileManager.default.fileExists(atPath: page.subject.repo.location(of: block.path, in: page.subject).path)
        else { return menu }
        menu.addItem(.separator())
        menu.append("Open in Default Editor") { [weak self] in self?.perform(.open, on: block) }
        menu.appendTools(
            Tool.installed().filter { !$0.isTerminal },
            for: page.subject.repo.location(of: block.path, in: page.subject))
        menu.append("Reveal in Finder") { [weak self] in self?.perform(.reveal, on: block) }
        return menu
    }

    func explain() {
        if let selection, !selection.span.isEmpty, let index = blocks.firstIndex(where: { $0.id == selection.block }),
            let diff = blocks[index].diff, let page = book?.page(owning: blocks[index])
        {
            let block = blocks[index]
            let layout = block.layout(metrics)
            let last = min(selection.span.upperBound.line, diff.lines.count - 1)
            let origin = tops[index] + Metrics.header
            let top = layout.flatMap { layout in layout.row(of: selection.span.lowerBound.line).map { layout.tops[$0] }
            }
            let bottom = layout.flatMap { layout in layout.row(of: last).map { layout.tops[$0 + 1] } }
            let low = min(max(origin + (top ?? 0), visible.minY + Metrics.header), visible.maxY - metrics.lineHeight)
            let high = min(origin + (bottom ?? 0), visible.maxY)
            let place = NSRect(x: 60, y: low, width: 240, height: max(high - low, metrics.lineHeight))
            onExplain?(
                Passage(
                    page: page, path: block.path, text: selection.text(in: diff),
                    title: selection.location(in: diff, path: block.path), place: place))
            return
        }
        let current = position().block
        if let block = blocks.first(where: { $0.id == current && $0.isFile }) ?? blocks.first(where: \.isFile) {
            explain(block)
        }
    }

    // A file in a change is asked about as that change made it. A lone file is asked about as it reads.
    func explain(_ block: Block) {
        guard let page = book?.page(owning: block), canExplain(block, in: page),
            let index = blocks.firstIndex(where: { $0 === block })
        else { return }
        let header = NSRect(x: 38, y: max(tops[index], visible.minY), width: 200, height: Metrics.header)
        onExplain?(
            Passage(page: page, path: block.path, text: text(of: block, in: page), title: block.path, place: header))
    }

    private func text(of block: Block, in page: Page) -> String? {
        guard page.subject.file != nil else { return nil }
        if block.diff == nil, case .prose(let script)? = block.preview {
            return script.new.map(\.plain).joined(separator: "\n")
        }
        return block.diff?.lines.map(\.text).joined(separator: "\n")
    }

    private func canExplain(_ block: Block, in page: Page) -> Bool {
        page.explanation(of: block.path, text: text(of: block, in: page), in: .original) != nil
    }

    @objc func copy(_ sender: Any?) {
        guard let selection, let diff = blocks.first(where: { $0.id == selection.block })?.diff else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selection.text(in: diff), forType: .string)
    }

    @objc func copyQuote(_ sender: Any?) {
        if let quote = renderedQuote() { NSPasteboard.general.copy("\(quote.location)\n```\n\(quote.text)\n```") }
        share { $0.quote(in: $1, path: $2) }
    }

    @objc func copyLocation(_ sender: Any?) {
        if let quote = renderedQuote() { NSPasteboard.general.copy(quote.location) }
        share { $0.location(in: $1, path: $2) }
    }

    private func share(_ text: (Selection, Diff, String) -> String) {
        guard renderedView == nil else { return }
        guard let selection, !selection.span.isEmpty, let block = blocks.first(where: { $0.id == selection.block }),
            let diff = block.diff
        else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(selection, diff, block.path), forType: .string)
    }

    // All of the file that holds the selection, while any of that file is in sight. Once the reader has gone on, all
    // of the file that is read now.
    override func selectAll(_ sender: Any?) {
        endSelectionDrag()
        let held = blocks.firstIndex { $0.id == selection?.block }.flatMap { index in
            tops[index + 1] > visible.minY + Metrics.header && tops[index] < visible.maxY ? blocks[index] : nil
        }
        guard let block = held ?? blocks.first(where: { $0.id == book?.current }), let diff = block.diff,
            let last = diff.lines.last
        else { return }
        let side: Side? = metrics.style.isSplit ? (held == nil ? nil : selection?.side) ?? .right : nil
        let all =
            Selection.Caret(
                line: 0, offset: 0)..<Selection.Caret(line: diff.lines.count - 1, offset: last.text.utf16.count)
        selection = Selection(block: block.id, side: side, anchor: all, head: all)
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        guard isReading else { return false }
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        endSelectionDrag()
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        let isCommand = event.modifierFlags.contains(.command)
        switch event.specialKey {
        case .downArrow?:
            isCommand ? scroll(toY: .greatestFiniteMagnitude) : scroll(toY: visible.minY + metrics.lineHeight * 3)
        case .upArrow?: isCommand ? scroll(toY: 0) : scroll(toY: visible.minY - metrics.lineHeight * 3)
        case .pageDown?: turnPage(1)
        case .pageUp?: turnPage(-1)
        case .home?: scroll(toY: 0)
        case .end?: scroll(toY: .greatestFiniteMagnitude)
        default: super.keyDown(with: event)
        }
    }

    func turnPage(_ direction: CGFloat) {
        scroll(
            toY: destination + direction * (visible.height - Metrics.header - metrics.lineHeight * 2), isAnimated: true
        )
    }

    func show(block id: String) {
        clearReviewLocation()
        endSelectionDrag()
        guard let index = blocks.firstIndex(where: { $0.id == id }) else { return }
        scroll(toY: tops[index])
    }

    // A file picked by its name is there to be read, so it opens unless it folded because it was viewed.
    func open(block id: String) {
        if let block = blocks.first(where: { $0.id == id }), block.isCollapsed, viewed?.contains(block) != true {
            block.isCollapsed = false
            block.isHeld = true
            relayout(keeping: position())
        }
        show(block: id)
    }

    func show(thread: ReviewThread) {
        endSelectionDrag()
        let files = blocks.filter { $0.isFile && $0.path == thread.path }
        guard let block = files.first(where: { $0.threads.contains(thread) }) ?? files.first else { return }
        if block.isCollapsed {
            block.isCollapsed = false
            relayout(keeping: position())
        }
        guard let y = stops(.thread, in: block).first(where: { $0.id == thread.id })?.y else {
            return show(block: block.id)
        }
        scroll(toY: y - Self.lead - Metrics.header)
        arrange()
        if let y = stops(.thread, in: block).first(where: { $0.id == thread.id })?.y {
            scroll(toY: y - Self.lead - Metrics.header)
        }
    }

    // Going to another place lets go of the selection that the pointer holds. It ends where it was, instead of
    // reaching after a pointer that now stands over other code.
    func step(_ step: Step, _ direction: Int) {
        endSelectionDrag()
        if step == .match { return stepMatch(direction) }
        if step == .note { return stepNote(direction) }
        if step == .file || step == .chapter {
            // A part comes up with its title, which its first file stands right under.
            let starts = blocks.indices.filter { index in
                step == .chapter ? blocks[index].isCover : index == 0 || blocks[index - 1].band == nil
            }
            .map { tops[$0] }
            let y = visible.minY
            let target = direction > 0 ? starts.first { $0 > y + 1 } : starts.last { $0 < y - 1 } ?? 0
            if let target { scroll(toY: target) }
            return
        }
        guard !blocks.isEmpty else { return }
        var reference = visible.minY + Metrics.header + Self.lead
        let start = block(at: max(reference, tops[0]))
        var index = start
        while blocks.indices.contains(index) {
            // A folded file that is being discussed opens for its comments. Going back, the file under the eye
            // has nothing above the place that is left.
            let block = blocks[index]
            if step == .thread, block.isCollapsed, block.openThreads > 0, direction > 0 || index != start {
                block.isCollapsed = false
                block.isHeld = true
                relayout(keeping: position())
                reference = visible.minY + Metrics.header + Self.lead
            }
            let ys = stops(step, in: block).map(\.y)
            if let y = direction > 0 ? ys.first(where: { $0 > reference + 1 }) : ys.last(where: { $0 < reference - 1 })
            {
                scroll(toY: y - Self.lead - Metrics.header)
                return
            }
            index += direction
        }
    }

    private func stops(_ step: Step, in block: Block) -> [(id: String, y: CGFloat)] {
        if block.isRendered { return renderedStops(step, in: block) }
        guard !block.isCollapsed, let index = blocks.firstIndex(where: { $0 === block }), let diff = block.diff,
            let layout = block.layout(metrics)
        else { return [] }
        // Every edit is a stop at the first of its lines that is in sight. One that folded as a whole is none.
        var edit = 0
        return layout.rows.enumerated().compactMap { row, kind in
            let y = tops[index] + Metrics.header + layout.top(of: row)
            let line: Int?
            switch kind {
            case .thread(let item): return step == .thread ? (block.threads[item].id, y) : nil
            case .line(let index): line = index
            case .pair(let left, let right): line = left ?? right
            // What the change means is read before its lines.
            case .fact(let index): return step == .edit && index == 0 ? ("", y) : nil
            case .gap, .digest, .hunk, .annotation: return nil
            }
            guard step == .edit, let line, diff.lines[line].kind != .context else { return nil }
            while edit < diff.edits.count, diff.edits[edit].upperBound <= line { edit += 1 }
            guard edit < diff.edits.count, diff.edits[edit].lowerBound <= line else { return nil }
            edit += 1
            return ("", y)
        }
    }

    func find(_ query: String) {
        search = Search(query: query)
        needsDisplay = true
        highlightPlates()
        runSearch()
    }

    func runSearch() {
        let query = search.query
        let files = blocks.compactMap(\.text)
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            var result = await Search.run(query, in: files)
            guard let self, !Task.isCancelled, search.query == query else { return }
            let last = match
            result.current = last == nil ? nearestMatch(in: result) : successor(in: result)
            search = result
            needsDisplay = true
            highlightPlates()
            onSearch?(result)
            guard let match else { return }
            guard let last else { return showMatch() }
            // Whatever else was loaded leaves the match as it is, folded by hand or out of view.
            guard match != last else { return }
            openMatch()
            relayout(keeping: (match.block == last.block ? heldPlace : nil) ?? position())
        }
    }

    var match: Search.Match? { search.current.flatMap { search.results[safe: $0] } }

    // The file of the current match, while it holds the version that was searched.
    private var matchIndex: Int? {
        guard let match, let index = blocks.firstIndex(where: { $0.id == match.block }) else { return nil }
        return blocks[index].revision == match.diff ? index : nil
    }

    // Leaves the current match where it is in the view while the code around it changes.
    var heldPlace: Position? {
        guard let held, held.top == visible.minY, let match, let index = matchIndex, !blocks[index].isCollapsed
        else { return nil }
        return Position(block: match.block, line: match.line, offset: held.offset)
    }

    // Folded away, the match is nowhere in view. Nothing is known about a file that has changed since the search.
    func topOfMatch() -> CGFloat? {
        guard let match else { return nil }
        guard let index = matchIndex else {
            return blocks.contains { $0.id == match.block } ? nil : .infinity
        }
        let block = blocks[index]
        // What a rough pass has left for later is out of sight.
        guard !block.isCollapsed, !(isRough && block.isStale(metrics)) else { return .infinity }
        let origin = tops[index] + Metrics.header
        if block.isRendered { return origin + (block.sheet(metrics)?.y(of: match.line) ?? .infinity) }
        guard let layout = block.layout(metrics), let row = layout.row(of: match.line), layout.line(in: row) != nil
        else { return .infinity }
        return origin + layout.top(of: row)
    }

    func isInSight(_ y: CGFloat) -> Bool {
        y >= visible.minY + Metrics.header && y <= visible.maxY - metrics.lineHeight * 2
    }

    private func nearestMatch(in search: Search) -> Int? {
        guard !search.results.isEmpty else { return nil }
        let order = Dictionary(blocks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = blocks.isEmpty ? 0 : block(at: visible.minY + Metrics.header)
        return search.results.firstIndex { order[$0.block] ?? 0 >= current } ?? 0
    }

    // The current match keeps its turn within its file, whatever arrives around it or replaces the lines it was in.
    private func successor(in result: Search) -> Int? {
        guard let current = search.current, let match else { return nil }
        let turn = search.results[..<current].count { $0.block == match.block }
        let own = result.results.indices.filter { result.results[$0].block == match.block }
        if let last = own.last { return own[safe: turn] ?? last }
        let order = Dictionary(blocks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let home = order[match.block] ?? 0
        return result.results.firstIndex { order[$0.block] ?? 0 > home } ?? result.results.indices.last
    }

    private func stepMatch(_ direction: Int) {
        guard let current = search.current, !search.results.isEmpty else { return }
        search.current = (current + direction + search.results.count) % search.results.count
        needsDisplay = true
        highlightPlates()
        onSearch?(search)
        showMatch()
    }

    // Opens what the current match is folded into, and leaves the view where it is.
    func openMatch() {
        guard let match, let index = matchIndex else { return }
        let block = blocks[index]
        if block.isRendered { return reveal(entry: match.line, in: block) }
        guard let layout = block.layout(metrics) else { return }
        guard let row = layout.row(of: match.line) else { return block.uncover(match.line..<(match.line + 1)) }
        switch layout.rows[row] {
        case .gap: block.reveal(max(0, match.line - 6)..<(match.line + 7))
        case .digest(let digest):
            if digest.unchanged.contains(where: { $0.contains(match.line) }) {
                block.reveal(max(0, match.line - 6)..<(match.line + 7))
            } else {
                block.uncover(match.line..<(match.line + 1))
            }
        default: break
        }
    }

    private func showMatch() {
        guard let match, let index = matchIndex else { return }
        let block = blocks[index]
        if block.isCollapsed { block.isCollapsed = false }
        if block.isRendered { return showRendered(match.line, in: block) }
        openMatch()
        relayout(keeping: position())
        guard let y = topOfMatch(), y.isFinite, !isInSight(y) else { return }
        scroll(toY: y - visible.height / 3)
    }
}

extension NSMenu {
    @MainActor private final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    @MainActor @discardableResult func append(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let action = Action(run)
        let item = NSMenuItem(title: title, action: #selector(Action.fire), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        addItem(item)
        return item
    }
}
