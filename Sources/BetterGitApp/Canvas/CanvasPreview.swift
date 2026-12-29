import AppKit
import BetterGitCore
import SwiftUI

// Names the view that shows one row of a file as it looks.
enum PlateKey: Hashable {
    case prose(ObjectIdentifier)
    case picture(block: ObjectIdentifier, exhibit: Int)
    case spread(booklet: Int, index: Int)
}

extension Canvas {
    enum Slot {
        case thread(Int)
        case annotation(Int)
    }

    // The comments and notes that stand in a part of a file, whichever way it is shown.
    func slots(of block: Block, from top: CGFloat, to bottom: CGFloat) -> (
        inset: CGFloat, slots: [(item: Slot, top: CGFloat, height: CGFloat)]
    ) {
        var slots: [(item: Slot, top: CGFloat, height: CGFloat)] = []
        if let sheet = block.sheet(metrics) {
            guard !sheet.rows.isEmpty else { return (0, []) }
            for row in sheet.row(at: top)...sheet.row(at: bottom) {
                let height = sheet.tops[row + 1] - sheet.tops[row]
                switch sheet.rows[row] {
                case .thread(let index): slots.append((.thread(index), sheet.tops[row], height))
                case .annotation(let index): slots.append((.annotation(index), sheet.tops[row], height))
                default: continue
                }
            }
            return (metrics.width > 560 ? 60 : 24, slots)
        }
        guard let layout = block.layout(metrics), let diff = block.diff, !layout.rows.isEmpty else { return (0, []) }
        for row in layout.row(at: top)...layout.row(at: bottom) {
            switch layout.rows[row] {
            case .thread(let index): slots.append((.thread(index), layout.top(of: row), layout.height(of: row)))
            case .annotation(let index): slots.append((.annotation(index), layout.top(of: row), layout.height(of: row)))
            case .line, .pair, .gap, .digest, .hunk, .fact: continue
            }
        }
        return (metrics.gutter(diff.digits), slots)
    }

    // Puts up the views of the rows near sight and takes down those that went out of it.
    func placePlates(near visible: NSRect) {
        guard let book else { return }
        let nearby = visible.insetBy(dx: 0, dy: -visible.height)
        var used = Set<PlateKey>()
        for index in blocks(in: nearby) where !blocks[index].isCollapsed && blocks[index].isRendered {
            let block = blocks[index]
            guard let preview = block.preview else {
                book.page(owning: block)?.develop(block)
                continue
            }
            guard !isRough || abs(tops[index + 1] - tops[index] - block.height(metrics)) < Metrics.spacing + 1,
                let sheet = block.sheet(metrics), !sheet.rows.isEmpty
            else { continue }
            let origin = tops[index] + Metrics.header
            for row in sheet.row(at: nearby.minY - origin)...sheet.row(at: nearby.maxY - origin) {
                let frame = NSRect(
                    x: 0, y: origin + sheet.tops[row], width: metrics.width,
                    height: sheet.tops[row + 1] - sheet.tops[row])
                func put(_ key: PlateKey, _ frame: NSRect, _ make: () -> NSView) {
                    used.insert(key)
                    let view = plates[key] ?? make()
                    if plates[key] == nil {
                        plates[key] = view
                        // Headers and comments stay above, for the eye and for the pointer.
                        addSubview(view, positioned: .below, relativeTo: nil)
                    }
                    if view.frame != frame { view.frame = frame }
                }
                switch sheet.rows[row] {
                case .prose(let galley): put(.prose(ObjectIdentifier(galley)), frame) { makeProse(galley, in: block) }
                case .pair(let left, let right):
                    var half = frame
                    half.size.width = metrics.columnWidth
                    if let left { put(.prose(ObjectIdentifier(left)), half) { makeProse(left, in: block) } }
                    half.origin.x = metrics.columnWidth + 1
                    half.size.width = metrics.width - metrics.columnWidth - 1
                    if let right { put(.prose(ObjectIdentifier(right)), half) { makeProse(right, in: block) } }
                case .picture:
                    guard case .picture(let exhibit) = preview, let makeExhibit else { continue }
                    let key = PlateKey.picture(block: ObjectIdentifier(block), exhibit: exhibit.id)
                    put(key, frame) { ExhibitHost(exhibit, makeExhibit) }
                case .spread(let page):
                    guard case .paper(let booklet) = preview else { continue }
                    put(.spread(booklet: booklet.id, index: page), frame) {
                        let view = SpreadView(booklet, page)
                        view.highlight(search)
                        return view
                    }
                case .remark, .gap, .thread, .annotation: continue
                }
            }
        }
        for (key, view) in plates where !used.contains(key) {
            if view === window?.firstResponder { window?.makeFirstResponder(self) }
            view.removeFromSuperview()
            plates[key] = nil
        }
    }

    func clearPlates() {
        for view in plates.values { view.removeFromSuperview() }
        plates = [:]
    }

    private func makeProse(_ galley: Galley, in block: Block) -> NSView {
        let view = ProseView(galley)
        view.onLink = { [weak self, weak block] address in
            guard let self, let block else { return }
            onLink?(address, block)
        }
        view.onFocus = { [weak self, weak view] in
            guard let self else { return }
            clearRenderedSelection(except: view)
            selection = nil
            needsDisplay = true
        }
        view.highlight(search)
        return view
    }

    func highlightPlates() {
        for view in plates.values {
            (view as? ProseView)?.highlight(search)
            (view as? SpreadView)?.highlight(search)
        }
    }

    func drawSheet(of block: Block, at top: CGFloat, in dirtyRect: NSRect, _ context: CGContext) {
        guard let preview = block.preview else { return drawBones(of: block, at: top) }
        guard let sheet = block.sheet(metrics), !sheet.rows.isEmpty else { return }
        let inset: CGFloat = metrics.width > 560 ? 60 : 24
        for row in sheet.row(at: dirtyRect.minY - top)...sheet.row(at: dirtyRect.maxY - top) {
            let rect = NSRect(
                x: 0, y: top + sheet.tops[row], width: metrics.width, height: sheet.tops[row + 1] - sheet.tops[row])
            switch sheet.rows[row] {
            case .gap(let range):
                let isHovered = hoveredGap?.block == block.id && hoveredGap?.range == range
                var (noun, scope): (String, String?) = ("unchanged paragraph", nil)
                if case .prose(let script) = preview { scope = script.scope(of: range.upperBound) }
                if case .paper = preview { noun = "unchanged page" }
                drawSeparator(
                    in: rect, isHovered: isHovered, title: Subject.count(range.count, noun), scope: scope,
                    gutter: inset,
                    edge: inset - 6, context)
            case .remark:
                let remark: String? =
                    switch preview {
                    case .picture(let exhibit): exhibit.remark
                    case .paper(let booklet): booklet.remark
                    case .prose, .failed: nil
                    }
                draw(
                    label(remark ?? "", font: .systemFont(ofSize: 13), color: Theme.warning),
                    at: NSPoint(x: 24, y: rect.midY + 4), in: context)
            case .pair(let left, let right):
                Theme.raised.setFill()
                if left == nil {
                    NSRect(x: 0, y: rect.minY, width: metrics.columnWidth, height: rect.height).fill()
                }
                if right == nil {
                    NSRect(x: metrics.columnWidth, y: rect.minY, width: metrics.columnWidth, height: rect.height).fill()
                }
                Theme.line.setFill()
                NSRect(x: metrics.columnWidth, y: rect.minY, width: 1, height: rect.height).fill()
            case .prose, .picture, .spread, .thread, .annotation: continue
            }
        }
    }

    // Something that takes longer than a moment to read is announced by its outline.
    private func drawBones(of block: Block, at top: CGFloat) {
        let now = ProcessInfo.processInfo.systemUptime
        let since = block.awaited ?? now
        block.awaited = since
        guard now - since >= 0.2 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2 - (now - since)) { [weak self] in
                self?.needsDisplay = true
            }
            return
        }
        Theme.hover.setFill()
        for (row, share) in [0.62, 0.78, 0.4].enumerated() {
            let width = min(620, metrics.width - 120) * share
            let bone = NSRect(x: 60, y: top + 28 + CGFloat(row) * 28, width: width, height: 11)
            NSBezierPath(roundedRect: bone, xRadius: 4.5, yRadius: 4.5).fill()
        }
    }

    // MARK: Turning between a document and its source

    func turn(_ block: Block) {
        guard block.hasFaces, let index = blocks.firstIndex(where: { $0 === block }) else { return }
        clearReviewLocation()
        var place = position()
        if visible.minY > tops[index], visible.minY < tops[index + 1] {
            // What stands right under the header stays there in the other face.
            let line = readingPlace(in: block).flatMap(block.counterpart(of:))
            place = Position(block: block.id, line: line, offset: line == nil ? 0 : -Metrics.header - Self.lead)
        }
        endSelectionDrag()
        selection = nil
        hoveredGap = nil
        // What is read stays in place, which the match cannot do as well.
        held = nil
        block.turn()
        if block.isCollapsed {
            block.isCollapsed = false
            block.isHeld = true
        }
        if block.isBare, place.block == block.id, let line = place.line, let layout = block.layout(metrics),
            layout.row(of: line) == nil
        {
            // A line that waits inside an entry is found there.
            let entry = block.entry(at: line).flatMap { layout.row(of: Brief.Row.item($0)) }
            place = Position(block: block.id, offset: entry.map { max(0, layout.top(of: $0) - Self.lead) } ?? 0)
        }
        relayout(keeping: place)
        if !search.query.isEmpty { runSearch() }
    }

    // The first line or paragraph that is not covered by the header of its file.
    func readingPlace(in block: Block) -> Int? {
        guard let index = blocks.firstIndex(where: { $0 === block }), !block.isCollapsed else { return nil }
        let y = max(0, visible.minY + Self.lead + 1 - tops[index])
        if block.isRendered { return block.sheet(metrics)?.entry(at: y)?.entry }
        guard let layout = block.layout(metrics), !layout.rows.isEmpty else { return nil }
        let row = layout.row(at: y)
        if case .gap(let range) = layout.rows[row] { return range.lowerBound }
        if case .digest(let digest) = layout.rows[row] { return digest.place }
        if case .fact(let index) = layout.rows[row], case .item(let entry)? = layout.brief?.rows[index],
            let lines = block.lines(ofEntry: entry)
        {
            return lines.lowerBound
        }
        return (row..<layout.rows.count).lazy.compactMap { layout.line(in: $0) }.first
    }

    private static let lead: CGFloat = 12

    func turnCurrent() {
        guard !blocks.isEmpty else { return }
        let top = block(at: max(visible.minY + 1, tops[0]))
        guard let block = blocks[top...].first(where: { $0.isFile }), block.hasFaces else { return }
        turn(block)
    }

    // MARK: Going through a document

    func renderedStops(_ step: Step, in block: Block) -> [(id: String, y: CGFloat)] {
        guard !block.isCollapsed, let index = blocks.firstIndex(where: { $0 === block }),
            let sheet = block.sheet(metrics)
        else { return [] }
        let origin = tops[index] + Metrics.header
        if step == .thread {
            return sheet.rows.enumerated().compactMap { row, kind in
                guard case .thread(let item) = kind else { return nil }
                return (block.threads[item].id, origin + sheet.tops[row])
            }
        }
        let starts: [Int] =
            switch block.preview {
            case .prose(let script): script.edits
            case .paper(let booklet): booklet.spreads.indices.filter { booklet.spreads[$0].isChanged }
            case .picture, .failed, nil: []
            }
        guard !starts.isEmpty else { return [("", origin)] }
        return starts.compactMap { entry in sheet.y(of: entry).map { ("", origin + $0) } }
    }

    func reveal(entry: Int, in block: Block) {
        guard let sheet = block.sheet(metrics),
            sheet.rows.contains(where: { if case .gap(let range) = $0 { range.contains(entry) } else { false } })
        else { return }
        block.reveal(max(0, entry - 2)..<min(block.count, entry + 3))
    }

    func showRendered(_ entry: Int, in block: Block) {
        reveal(entry: entry, in: block)
        relayout(keeping: position())
        guard let index = blocks.firstIndex(where: { $0 === block }), let y = block.sheet(metrics)?.y(of: entry) else {
            return
        }
        let target = tops[index] + Metrics.header + y
        guard target < visible.minY + Metrics.header || target > visible.maxY - metrics.lineHeight * 3 else { return }
        scroll(toY: target - visible.height / 3)
    }

    func show(heading name: String, in block: Block) {
        guard case .prose(let script)? = block.preview, block.isRendered else { return }
        let wanted = (name.removingPercentEncoding ?? name).lowercased()
        let entry = script.entries.indices.first { index in
            guard let leaf = script.leaf(index), case .heading = leaf.kind else { return false }
            return Self.anchor(of: leaf.plain) == wanted
        }
        guard let entry else { return }
        block.reveal(entry..<(entry + 1))
        relayout(keeping: position())
        guard let index = blocks.firstIndex(where: { $0 === block }), let y = block.sheet(metrics)?.y(of: entry) else {
            return
        }
        scroll(toY: tops[index] + y - 8)
    }

    static func anchor(of heading: String) -> String {
        String(
            heading.lowercased().compactMap {
                $0 == " " ? "-" : $0.isLetter || $0.isNumber || "-_".contains($0) ? $0 : nil
            })
    }

    // MARK: Words chosen in a document

    var renderedView: ProseView? {
        plates.values.lazy.compactMap { $0 as? ProseView }.first { $0.selectedRange().length > 0 }
    }

    func clearRenderedSelection(except kept: NSView? = nil) {
        for case let view as ProseView in plates.values where view !== kept && view.selectedRange().length > 0 {
            view.setSelectedRange(NSRange(location: view.selectedRange().location, length: 0))
        }
    }

    // The chosen words with the lines of the source they were made from.
    func renderedQuote() -> (location: String, text: String)? {
        guard let view = renderedView,
            let block = blocks.first(where: {
                $0.sheet(metrics)?.rows.contains { $0.galleys.contains { $0 === view.galley } } == true
            })
        else { return nil }
        let script = view.galley.script
        let entries = view.galley.entries(in: view.selectedRange())
        var lines = entries.compactMap { script.leaf($0, side: view.galley.key.side ?? .right)?.lines }
        if lines.isEmpty { lines = entries.compactMap { script.leaf($0)?.lines } }
        let text = view.galley.words(in: view.selectedRange()).string
        guard let first = lines.map(\.lowerBound).min(), let last = lines.map(\.upperBound).max() else {
            return (block.path, text)
        }
        return (first == last ? "\(block.path):\(first)" : "\(block.path):\(first)-\(last)", text)
    }
}

// Shows an exhibit at the size the canvas gives it.
private final class ExhibitHost: NSView {
    private let exhibit: Exhibit
    private let make: (Exhibit, CGFloat) -> AnyView
    private var host: NSHostingView<AnyView>?

    init(_ exhibit: Exhibit, _ make: @escaping (Exhibit, CGFloat) -> AnyView) {
        (self.exhibit, self.make) = (exhibit, make)
        super.init(frame: .zero)
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        let isWider = size.width != frame.width
        super.setFrameSize(size)
        if isWider || host == nil {
            let content = make(exhibit, size.width)
            if let host {
                host.rootView = content
            } else {
                let host = NSHostingView(rootView: content)
                host.sizingOptions = []
                addSubview(host)
                self.host = host
            }
        }
        host?.frame = bounds
    }
}
