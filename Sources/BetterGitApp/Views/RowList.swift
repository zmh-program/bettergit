import AppKit
import Observation
import SwiftUI

struct Row: Identifiable, Equatable {
    struct Piece: Hashable {
        var text = ""
        // Stands for a time. It is put into words where it is shown, as those do not hold for long.
        var date: Date?
        var symbol: String?
        var glyph: Glyph?
        var mark: ReaderMark?
        var color = Theme.secondary
        var font = NSFont.systemFont(ofSize: 12.5)
        // Goes where there is no room for it.
        var isOptional = false
        // Stays whole, however little room there is.
        var isFirm = false
        // What takes the place of the text where there is no room for that: a symbol, or fewer characters.
        var substitute: String?
        var short = ""
        var isTile = false
        var emblem: Emblem?
        // Stands for a person. The text is their letter, for when there is no picture of them.
        var face: Face?
        // What the piece says about itself under the pointer.
        var help = ""

        var isText: Bool { symbol == nil && glyph == nil && mark == nil && !isTile && face == nil }
        var canShorten: Bool { isText && !isFirm && !isOptional }
        // A picture is read out as the name it stands for.
        var label: String { mark?.label ?? date?.spoken ?? (face == nil ? text : help) }
        var note: String { date?.full ?? help }

        var compact: Piece {
            if let substitute {
                return Piece(
                    symbol: substitute, color: color, font: .systemFont(ofSize: 10, weight: .semibold), help: help)
            }
            guard !short.isEmpty else { return self }
            var piece = self
            (piece.text, piece.short, piece.help) = (short, "", help.isEmpty ? text : help)
            return piece
        }

        static func avatar(_ name: String, _ face: Face) -> Piece {
            Piece(
                text: face == .missing ? name.prefix(1).uppercased() : "", color: Theme.secondary,
                font: .systemFont(ofSize: 9, weight: .semibold), face: face, help: name)
        }

        // A time says the most about a row after its title, so it is the strongest of the details.
        static func time(_ date: Date) -> Piece {
            Piece(date: date, color: Theme.text, font: .systemFont(ofSize: 12.5, weight: .bold), isFirm: true)
        }
    }

    struct Meter: Hashable {
        struct Part: Hashable {
            var color: NSColor
            var share: CGFloat
        }
        var parts: [Part]
        var label = ""
    }

    let id: String
    var title: Piece
    var truncation = CTLineTruncationType.end
    var lines = 1
    var isStruck = false
    var icon: Piece?
    var iconWidth: CGFloat = 16
    var indent: CGFloat = 0
    // Stands in the upper right corner. An empty one keeps its room, so that a title never wraps anew around it.
    var remark: Remark?
    var details: [Piece] = []
    var trailing: [Piece] = []
    var height: CGFloat = 28
    var isCaption = false
    var isSelectable = true
    // A row that opens a group comes into view together with the rows that follow it.
    var leads = false
    var isMovable = false
    var meter: Meter?
    var help = ""

    var label: String {
        ([title.label, remark?.note ?? ""] + (details + trailing).map(\.label)
            + [icon?.mark?.label ?? "", meter?.label ?? ""])
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    static func caption(_ text: String, above id: String) -> Row {
        Row(
            id: "above:\(id)", title: Piece(text: text, color: Theme.faint, font: .systemFont(ofSize: 12)),
            truncation: .start, height: 30, isCaption: true, isSelectable: false, help: text)
    }

    static func delta(_ additions: Int, _ deletions: Int) -> [Piece] {
        func piece(_ sign: String, _ count: Int, _ color: NSColor) -> Piece {
            Piece(
                text: sign + count.grouped, color: color,
                font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                short: count > 999 ? sign + count.rough : "")
        }
        return [piece("+", additions, Theme.added), piece("−", deletions, Theme.removed)]
            .filter { $0.text.count > 2 || !$0.text.hasSuffix("0") }
    }
}

struct RowList: NSViewRepresentable {
    let key: String
    let rows: [Row]
    let selection: String?
    var marked: Set<String>?
    var inset: CGFloat = 8
    var menu: (String) -> NSMenu? = { _ in nil }
    var onEnd: () -> Void = {}
    var onMove: ((String, String?) -> Void)?
    let onPick: (String, Pick) -> Void

    init(
        key: String, rows: [Row], selection: String?, inset: CGFloat = 8,
        menu: @escaping (String) -> NSMenu? = { _ in nil }, onEnd: @escaping () -> Void = {},
        onSelect: @escaping (String) -> Void
    ) {
        (self.key, self.rows, self.selection, self.inset, self.menu, self.onEnd) = (
            key, rows, selection, inset, menu, onEnd
        )
        onPick = { id, _ in onSelect(id) }
    }

    // Several rows can be chosen at once. The selection is the row chosen last.
    init(
        key: String, rows: [Row], selection: String?, marked: Set<String>,
        menu: @escaping (String) -> NSMenu? = { _ in nil }, onEnd: @escaping () -> Void = {},
        onPick: @escaping (String, Pick) -> Void
    ) {
        (self.key, self.rows, self.selection, self.marked, self.menu, self.onEnd) = (
            key, rows, selection, marked, menu, onEnd
        )
        self.onPick = onPick
    }

    // Lets the rows marked as movable be dragged to another place among them.
    func moving(_ action: @escaping (String, String?) -> Void) -> RowList {
        var list = self
        list.onMove = action
        return list
    }

    // It takes the room it is given. Left to the system, that answer is worked out from the constraints of
    // everything inside, again whenever something around it changes.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ListScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    func makeNSView(context: Context) -> ListScrollView { ListScrollView() }

    func updateNSView(_ view: ListScrollView, context: Context) {
        let list = view.list
        list.inset = inset
        list.makeMenu = menu
        list.onEnd = onEnd
        list.onPick = onPick
        list.onMove = onMove
        list.isMultiple = marked != nil
        list.isEnabled = context.environment.isEnabled
        list.show(rows, key: key, selection: selection, marked: marked ?? [])
    }
}

class PaneScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = FloatingScroller.style }
    }

    init(_ document: NSView) {
        super.init(frame: .zero)
        documentView = document
        hasVerticalScroller = true
        scrollerStyle = .overlay
        horizontalScrollElasticity = .none
        automaticallyAdjustsContentInsets = false
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc func scrolled() {}
}

final class ListScrollView: PaneScrollView {
    let list = ListView(frame: .zero)

    init() {
        super.init(list)
        drawsBackground = false
    }

    override func tile() {
        super.tile()
        list.fit()
    }

    override func scrolled() {
        list.followPointer()
        list.checkEnd()
    }
}

final class ListView: NSView, NSViewToolTipOwner {
    private static let padding: CGFloat = 10
    private static let tile: CGFloat = 20
    private static let glyph: CGFloat = 16
    private static let avatar: CGFloat = 16
    private static let meter: CGFloat = 16
    private static let corner: CGFloat = 22
    // As much of a name as it takes to tell it from the others, and as little as is worth showing.
    private static let legible: CGFloat = 40
    private static let least: CGFloat = 24
    private static let lifted = NSColor(light: 0xFFFFFF, dark: 0x3A3A3E)
    // How far the pointer goes before a press is a drag.
    private static let slop: CGFloat = 4
    // How near its place a row in the air is before it sinks back into the list.
    private static let clearance: CGFloat = 12
    private static let reading: CGFloat = 66
    private static let figures = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)

    private(set) var rows: [Row] = []
    private var tops: [CGFloat] = [0]
    private var key: String?
    private var selection: String?
    private var selected: Int?
    private var owesReveal = false
    private var marked: Set<String> = []
    private var offsets: [String: CGFloat] = [:]
    // How long the titles are that may take two lines.
    private var lengths: [String: CGFloat] = [:]
    private var size = NSSize.zero
    private var hovered: Int?
    private var isAtEnd = false
    private var elements: [String: RowElement] = [:]
    private var areElementsCurrent = false
    private var lines: [Row.Piece: CTLine] = [:]
    private var images: [Row.Piece: NSImage] = [:]
    // Whether the times drawn last still hold, or the list waits to be drawn again.
    private(set) var isFollowingTime = false

    var timekeeper = Timekeeper.shared
    var inset: CGFloat = 8
    var isEnabled = true {
        didSet {
            if !isEnabled {
                cancelOperation(nil)
                if window?.firstResponder === self { window?.makeFirstResponder(nil) }
            }
        }
    }
    var isMultiple = false
    var makeMenu: (String) -> NSMenu? = { _ in nil }
    var onEnd: () -> Void = {}
    var onPick: (String, Pick) -> Void = { _, _ in }
    // Rows that can move are dragged to a place among their neighbours: in front of another row, or at the end.
    var onMove: ((String, String?) -> Void)?
    var isDragging: Bool { drag != nil }

    private struct Drag {
        let id: String
        let index: Int
        let grip: CGFloat
        let run: ClosedRange<Int>
        var y: CGFloat
        var gap: Int
        var scroll: DragScroll
        // How far the row still is from the hand: what the pointer went before it was clear that this is a drag.
        var lag: Spring
        var isMove: Bool { gap != index && gap != index + 1 }
    }

    private struct Press {
        let id: String
        // Where the pointer went down, in the window. The list can move beneath it.
        let point: NSPoint
        let pick: Pick
    }

    private var press: Press?
    private var drag: Drag?
    // The row drawn above the others: the one in hand, and after that the one on its way to its place.
    private var carried: String?
    // How far rows are from their own place: the ones that make room, and the one that lands.
    private var slides: [String: Spring] = [:]
    // How far the carried row is raised above the list, from 0 to 1.
    private var raise = Spring(value: 0, target: 0, response: 0.22, tolerance: 0.002)
    private var trail: [(time: TimeInterval, y: CGFloat)] = []
    private lazy var scrollTicker = Ticker(self) { [weak self] in self?.advanceDragScroll(by: $0) ?? false }
    private lazy var ticker = Ticker(self) { [weak self] in self?.advance(by: $0) ?? false }

    var pressed: String? { drag == nil ? press?.id : nil }
    // A row that leaves its place faster than it rises is as raised as it is far, so its card covers what it passes.
    var lift: CGFloat {
        guard let index = carried.flatMap({ id in rows.firstIndex { $0.id == id } }) else { return raise.value }
        return max(raise.value, min(1, abs(place(of: index).minY - frame(of: index).minY) / Self.clearance))
    }
    var isAnimating: Bool {
        !raise.isSettled || drag?.lag.isSettled == false || slides.values.contains { !$0.isSettled }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self))
        setAccessibilityRole(.list)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var visible: NSRect { enclosingScrollView?.documentVisibleRect ?? bounds }

    func show(_ rows: [Row], key: String, selection: String?, marked: Set<String> = []) {
        let isOther = key != self.key
        if isOther {
            if let current = self.key { offsets[current] = visible.minY }
            self.key = key
        }
        if rows != self.rows {
            // Rows that only say something else stay as they are: pressed, in the hand, or on their way. When the
            // list itself is another one, the row in hand is let go, and rows that were moving go on from where
            // they are seen.
            let isSame =
                !isOther && rows.count == self.rows.count
                && zip(rows, self.rows).allSatisfy { $0.id == $1.id && $0.isMovable == $1.isMovable }
            var seen: [String: CGFloat] = [:]
            if isOther {
                press = nil
                endDrag()
            } else if !isSame {
                if drag != nil || !rows.contains(where: { $0.id == press?.id && $0.isMovable }) { press = nil }
                land(isCancelled: true)
                if !slides.isEmpty {
                    for index in self.rows.indices { seen[self.rows[index].id] = place(of: index).minY }
                }
            }
            let anchor =
                isOther || visible.minY <= 0
                ? nil : index(at: visible.minY).map { (id: self.rows[$0].id, offset: visible.minY - tops[$0]) }
            self.rows = rows
            measure()
            if !isSame, !isOther { resume(from: seen) }
            if let anchor, let index = rows.firstIndex(where: { $0.id == anchor.id }) {
                scroll(toY: tops[index] + anchor.offset)
            }
        }
        if isOther { scroll(toY: offsets[key] ?? 0) }
        let isMoved = selection != self.selection
        self.selection = selection
        if marked != self.marked {
            self.marked = marked
            needsDisplay = true
        }
        mark(
            selection.flatMap { id in
                selected.flatMap { rows.indices.contains($0) && rows[$0].id == id ? $0 : nil }
                    ?? rows.firstIndex { $0.id == id }
            })
        // A row that was chosen before its list was read comes into view when it arrives. One that was seen and
        // returns, as when a folder is closed and opened again, leaves the place alone.
        if isMoved || isOther { owesReveal = true }
        if owesReveal, selected != nil {
            owesReveal = false
            revealSelection()
        }
    }

    private func resume(from seen: [String: CGFloat]) {
        var moving: [String: Spring] = [:]
        for (index, row) in rows.enumerated() {
            guard let top = seen[row.id] else { continue }
            var spring = slides[row.id] ?? Spring(value: 0, target: 0)
            (spring.value, spring.target) = (top - tops[index], 0)
            if !spring.isSettled { moving[row.id] = spring }
        }
        slides = moving
        if let carried, !rows.contains(where: { $0.id == carried }) { endDrag() }
        if let press { hold(press.id) }
        if !slides.isEmpty { animate() }
    }

    private func revealSelection() {
        guard let selected else { return }
        var frame = frame(of: selected).insetBy(dx: 0, dy: -6)
        if rows[selected].leads { frame.size.height = min(visible.height, 280) }
        scrollToVisible(frame)
    }

    func fit() {
        guard let content = enclosingScrollView?.contentSize, content != size else { return }
        let isFirst = size.width == 0
        size = content
        measure()
        if isFirst { revealSelection() }
    }

    private func measure() {
        areElementsCurrent = false
        hovered = nil
        removeAllToolTips()
        guard size.width > 0 else {
            tops = Array(repeating: 0, count: rows.count + 1)
            return
        }
        var y: CGFloat = 0
        tops = []
        tops.reserveCapacity(rows.count + 1)
        for row in rows {
            tops.append(y)
            y += height(of: row)
        }
        tops.append(y)
        setFrameSize(NSSize(width: size.width, height: max(y + 12, size.height)))
        needsDisplay = true
        isAtEnd = false
        checkEnd()
    }

    private func height(of row: Row) -> CGFloat {
        guard !row.details.isEmpty else { return row.height }
        let meter: CGFloat = row.meter == nil ? 0 : Self.meter
        guard row.lines > 1 else { return 56 + meter }
        let length = lengths[row.title.text] ?? width(row.title)
        lengths[row.title.text] = length
        return (length > textWidth(of: row) ? 73 : 56) + meter
    }

    private func textWidth(of row: Row) -> CGFloat {
        size.width - 2 * (inset + Self.padding) - row.indent - (row.icon == nil ? 0 : row.iconWidth + 8)
            - (row.remark == nil ? 0 : Self.corner)
    }

    func checkEnd() {
        let isEnd = !rows.isEmpty && size.height > 0 && visible.maxY > tops[rows.count - 1]
        guard isEnd != isAtEnd else { return }
        isAtEnd = isEnd
        if isEnd {
            RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated { self?.onEnd() } }
        }
    }

    private func mark(_ index: Int?) {
        guard index != selected else { return }
        for changed in [selected, index].compactMap({ $0 }) where rows.indices.contains(changed) {
            setNeedsDisplay(frame(of: changed))
        }
        selected = index
    }

    private func scroll(toY y: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        scroll.contentView.setBoundsOrigin(
            NSPoint(x: 0, y: max(0, min(y, frame.height - scroll.contentView.bounds.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func frame(of index: Int) -> NSRect {
        NSRect(x: 0, y: tops[index], width: bounds.width, height: tops[index + 1] - tops[index])
    }

    private func index(at y: CGFloat) -> Int? {
        guard y >= 0, let last = tops.last, y < last else { return nil }
        var low = 0
        var high = rows.count - 1
        while low < high {
            let middle = (low + high) / 2
            if tops[middle + 1] <= y { low = middle + 1 } else { high = middle }
        }
        return low
    }

    // The row that is seen at a height, which is the one a click is meant for. A row in the hand or on its way lies
    // on the ones in their places, as it is drawn. Where none is seen yet, it is the row that belongs there.
    private func index(seenAt y: CGFloat) -> Int? {
        guard drag != nil || !slides.isEmpty else { return index(at: y) }
        if let index = carried.flatMap({ id in rows.firstIndex { $0.id == id } }), isSeen(index, at: y) { return index }
        return rows.indices.last { isSeen($0, at: y) } ?? index(at: y)
    }

    private func isSeen(_ index: Int, at y: CGFloat) -> Bool {
        let place = place(of: index)
        return place.minY <= y && y < place.maxY
    }

    // Whether a press at a height is still on a row, whatever passes over it meanwhile.
    private func isUnder(_ row: Int, at y: CGFloat) -> Bool { isSeen(row, at: y) || index(seenAt: y) == row }

    private func item(under event: NSEvent) -> Int? {
        index(seenAt: convert(event.locationInWindow, from: nil).y).flatMap { rows[$0].isCaption ? nil : $0 }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelOperation(nil)
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        if let newWindow {
            center.addObserver(
                self, selector: #selector(cancelOperation(_:)), name: NSWindow.didResignKeyNotification,
                object: newWindow)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        // A release that never arrived leaves nothing in the hand.
        cancelOperation(nil)
        window?.makeFirstResponder(self)
        guard let index = item(under: event) else { return }
        let flags = event.modifierFlags
        let pick: Pick =
            !isMultiple ? .one : flags.contains(.command) ? .toggle : flags.contains(.shift) ? .extend : .one
        let row = rows[index]
        // A row that can be moved is chosen when it is let go, so that dragging it away does not open it.
        guard onMove != nil, row.isMovable else { return onPick(row.id, pick) }
        press = Press(id: row.id, point: event.locationInWindow, pick: pick)
        if isSeen(index, at: convert(event.locationInWindow, from: nil).y) { hold(row.id) }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard drag != nil || take(with: event) else { return }
        drag?.scroll.point = event.locationInWindow
        trail.append((event.timestamp, convert(event.locationInWindow, from: nil).y))
        if trail.count > 8 { trail.removeFirst() }
        followPointer()
        scrollTicker.start()
    }

    // A press becomes a drag once the pointer itself has gone a few points. The list moving beneath a pointer at
    // rest is no drag.
    private func take(with event: NSEvent) -> Bool {
        guard let press, abs(event.locationInWindow.y - press.point.y) > Self.slop,
            let index = rows.firstIndex(where: { $0.id == press.id })
        else { return false }
        let held = convert(press.point, from: nil).y
        guard isUnder(index, at: held) else {
            cancelOperation(nil)
            return false
        }
        var (first, last) = (index, index)
        while first > 0, rows[first - 1].isMovable { first -= 1 }
        while last < rows.count - 1, rows[last + 1].isMovable { last += 1 }
        // The row is taken from where it is seen, which may still be on its way to its place, at the point it was
        // pressed at. What the pointer has gone since is made up for in a moment instead of at once, so the row
        // neither jumps nor stays behind the hand.
        let place = place(of: index)
        let grip = min(max(held - place.minY, 0), place.height)
        let y = convert(event.locationInWindow, from: nil).y
        slides[press.id] = nil
        drag = Drag(
            id: press.id, index: index, grip: grip, run: first...last, y: y, gap: index,
            scroll: DragScroll(event.locationInWindow),
            lag: Spring(value: place.minY - (y - grip), target: 0, response: 0.2))
        (carried, trail) = (press.id, [])
        raise.target = 1
        return true
    }

    // A row that is pressed on its way stops under the pointer, and goes on when it is let go.
    private func hold(_ id: String) {
        guard var spring = slides[id] else { return }
        (spring.target, spring.velocity) = (spring.value, 0)
        slides[id] = spring
    }

    private func letGo(_ id: String) {
        guard let spring = slides[id], spring.target != 0 else { return }
        slides[id]?.target = 0
        animate()
    }

    @discardableResult func advanceDragScroll(by time: Double) -> Bool {
        guard let run = drag?.run,
            let next = drag?.scroll.next(
                in: self, by: time, from: tops[run.lowerBound], to: tops[run.upperBound + 1])
        else { return false }
        if next != visible.minY { scroll(toY: next) }
        return drag != nil
    }

    func followPointer() {
        guard var moved = drag else { return followPress() }
        let y = convert(moved.scroll.point, from: nil).y
        moved.y = y
        moved.gap = moved.run.first { (tops[$0] + tops[$0 + 1]) / 2 > y } ?? moved.run.upperBound + 1
        drag = moved
        for index in moved.run where index != moved.index {
            let goal = shift(of: index, for: moved)
            if goal != 0 || slides[rows[index].id] != nil {
                slides[rows[index].id, default: Spring(value: 0, target: 0)].target = goal
            }
        }
        animate()
    }

    // A row that the list carries away from under a pointer at rest is no longer pressed.
    private func followPress() {
        guard let press, let index = rows.firstIndex(where: { $0.id == press.id }) else { return }
        if !isUnder(index, at: convert(press.point, from: nil).y) { cancelOperation(nil) }
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = press
        press = nil
        let point = convert(event.locationInWindow, from: nil)
        if drag != nil {
            drag?.scroll.point = event.locationInWindow
            followPointer()
            land(isCancelled: point.x < 0 || point.x >= bounds.width, speed: speed(at: event.timestamp))
            return
        }
        guard let pressed else { return }
        needsDisplay = true
        let row = rows.firstIndex { $0.id == pressed.id }
        let isMeant = isEnabled && visible.contains(point) && row.map { isUnder($0, at: point.y) } == true
        letGo(pressed.id)
        if isMeant { onPick(pressed.id, pressed.pick) }
    }

    override func cancelOperation(_ sender: Any?) {
        if let press {
            needsDisplay = true
            letGo(press.id)
        }
        press = nil
        land(isCancelled: true)
    }

    // The row takes its new place in the list at once, so nothing jumps back while the owner of the list catches up.
    // What is seen stays where it is and glides the rest of the way.
    private func land(isCancelled: Bool = false, speed: CGFloat = 0) {
        guard let drag else { return }
        scrollTicker.stop()
        let seen = Dictionary(
            drag.run.map { (rows[$0].id, place(of: $0).minY) }, uniquingKeysWith: { first, _ in first })
        self.drag = nil
        let isMoved = drag.isMove && !isCancelled
        let next = drag.gap <= drag.run.upperBound ? rows[drag.gap].id : nil
        if isMoved {
            let row = rows.remove(at: drag.index)
            rows.insert(row, at: drag.gap > drag.index ? drag.gap - 1 : drag.gap)
            measure()
            selected = selection.flatMap { id in rows.firstIndex { $0.id == id } }
        }
        for (index, row) in rows.enumerated() {
            guard let top = seen[row.id] else { continue }
            var spring = slides[row.id] ?? Spring(value: 0, target: 0)
            (spring.value, spring.target) = (top - tops[index], 0)
            // The row that was let go keeps the speed of the hand and may pass its place a little.
            if row.id == drag.id {
                (spring.velocity, spring.response, spring.damping) = (speed + drag.lag.velocity, 0.3, 0.86)
            }
            slides[row.id] = spring.isSettled ? nil : spring
        }
        sink()
        animate()
        if isMoved { onMove?(drag.id, next) }
    }

    // How fast the hand was moving when it let go, in points a second. A hand that rested first lets go at rest.
    private func speed(at time: TimeInterval) -> CGFloat {
        guard let last = trail.last, time - last.time < 0.08,
            let first = trail.first(where: { last.time - $0.time < 0.1 }), last.time > first.time
        else { return 0 }
        return max(-1600, min(1600, (last.y - first.y) / CGFloat(last.time - first.time)))
    }

    private func endDrag() {
        scrollTicker.stop()
        ticker.stop()
        (drag, carried, slides) = (nil, nil, [:])
        (raise.value, raise.target, raise.velocity) = (0, 0, 0)
        needsDisplay = true
    }

    private func shift(of index: Int, for drag: Drag) -> CGFloat {
        let height = tops[drag.index + 1] - tops[drag.index]
        if index > drag.index, index < drag.gap { return -height }
        return index >= drag.gap && index < drag.index ? height : 0
    }

    // Movement follows the frames of the display. Where motion is unwanted, everything is in its place at once.
    private func animate() {
        needsDisplay = true
        if Motion.isReduced { advance(by: 10) } else { ticker.start() }
    }

    @discardableResult func advance(by time: Double) -> Bool {
        drag?.lag.advance(by: time)
        for id in Array(slides.keys) {
            slides[id]?.advance(by: time)
            if let spring = slides[id], spring.isSettled, spring.target == 0 { slides[id] = nil }
        }
        sink()
        raise.advance(by: time)
        if drag == nil, raise.isSettled, carried.map({ slides[$0] == nil }) ?? false { carried = nil }
        needsDisplay = true
        return isAnimating
    }

    // A row in the air lies on the ones it passes, so it stays raised on its card until it is nearly in its place.
    private func sink() {
        guard drag == nil, raise.target != 0 else { return }
        if abs(carried.flatMap { slides[$0]?.value } ?? 0) <= Self.clearance { raise.target = 0 }
    }

    // Where a row is seen: in the hand, on its way, or in its place. Past the rows it can sit among, the row in
    // hand follows less and less.
    private func place(of index: Int) -> NSRect {
        let frame = frame(of: index)
        guard let drag, drag.index == index else {
            return frame.offsetBy(dx: 0, dy: slides[rows[index].id]?.value ?? 0)
        }
        let (low, high) = (tops[drag.run.lowerBound], tops[drag.run.upperBound + 1] - frame.height)
        let free = drag.y - drag.grip + drag.lag.value
        let top =
            free < low ? low + Motion.resisted(free - low) : free > high ? high + Motion.resisted(free - high) : free
        return NSRect(x: 0, y: top, width: frame.width, height: frame.height)
    }

    func top(of id: String) -> CGFloat { rows.firstIndex { $0.id == id }.map { place(of: $0).minY } ?? 0 }

    override func menu(for event: NSEvent) -> NSMenu? {
        index(seenAt: convert(event.locationInWindow, from: nil).y).flatMap { makeMenu(rows[$0].id) }
    }

    override func keyDown(with event: NSEvent) {
        if drag != nil { return event.keyCode == 53 ? cancelOperation(nil) : () }
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty, let key = event.specialKey else {
            return super.keyDown(with: event)
        }
        let target: Int?
        switch key {
        case .downArrow: target = rows[(selected.map { $0 + 1 } ?? 0)...].firstIndex(where: \.isSelectable)
        case .upArrow: target = rows[..<(selected ?? rows.count)].lastIndex(where: \.isSelectable)
        case .home: target = rows.firstIndex(where: \.isSelectable)
        case .end: target = rows.lastIndex(where: \.isSelectable)
        default: return super.keyDown(with: event)
        }
        if let target { onPick(rows[target].id, isMultiple && event.modifierFlags.contains(.shift) ? .extend : .one) }
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        cancelOperation(nil)
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func mouseMoved(with event: NSEvent) {
        let index = item(under: event)
        guard index != hovered else { return }
        hovered = index
        removeAllToolTips()
        if let index { for area in tipAreas(of: index) { addToolTip(area, owner: self, userData: nil) } }
    }

    override func mouseExited(with event: NSEvent) { hovered = nil }

    func view(
        _ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard let index = index(at: point.y) else { return "" }
        return spans(inRow: index).first { $0.frame.contains(point) }?.note ?? rows[index].help
    }

    // What has something of its own to say gets its own area. Around those, the row speaks.
    func tipAreas(of index: Int) -> [NSRect] {
        let whole = frame(of: index)
        var areas = spans(inRow: index).map(\.frame)
        guard !rows[index].help.isEmpty else { return areas }
        var top = whole.minY
        for (y, line) in Dictionary(grouping: areas, by: \.minY).sorted(by: { $0.key < $1.key }) {
            areas.append(NSRect(x: whole.minX, y: top, width: whole.width, height: y - top))
            var left = whole.minX
            for span in line {
                areas.append(NSRect(x: left, y: y, width: span.minX - left, height: span.height))
                left = span.maxX
            }
            areas.append(NSRect(x: left, y: y, width: whole.maxX - left, height: line[0].height))
            top = y + line[0].height
        }
        areas.append(NSRect(x: whole.minX, y: top, width: whole.width, height: whole.maxY - top))
        return areas.filter { $0.width > 0 && $0.height > 0 }
    }

    // What explains itself, and where it stands: the remark in the corner, and the pieces on the lower line of a row.
    private func spans(inRow index: Int) -> [(note: String, frame: NSRect)] {
        let row = rows[index]
        guard !row.details.isEmpty, size.width > 0 else { return [] }
        var frame = frame(of: index).insetBy(dx: inset + Self.padding, dy: 0)
        if row.meter != nil { frame.size.height -= Self.meter }
        let foot = foot(of: row, in: frame)
        let corner = NSRect(x: frame.maxX - Self.corner, y: frame.minY + 8, width: Self.corner, height: 20)
        let below = (foot.details + foot.trailing).map {
            ($0.piece.note, NSRect(x: $0.x, y: frame.maxY - 27, width: $0.room, height: 20))
        }
        return ([(row.remark?.note ?? "", corner)] + below).filter { !$0.0.isEmpty }
    }

    // A piece where it stands on the lower line of a row.
    struct Spot {
        let piece: Row.Piece
        let x, room: CGFloat
        var end: CGFloat { x + room }
    }

    // The lower line of a row: the details after the icon, and at the far end what trails the row. The details never
    // reach that. Where there is not enough room, what says the least gives way first, and only as far as it has to.
    // Words turn into symbols, the number goes, counts are rounded, and a name loses its end, or goes when next to
    // nothing would be left of it. The time stays whole.
    func foot(of row: Row, in frame: NSRect) -> (details: [Spot], trailing: [Spot]) {
        var left = frame.minX + row.indent + (row.icon == nil ? 0 : row.iconWidth + 8)
        var right = frame.maxX
        let limit = right - left
        var (details, trailing) = (row.details.map(worded), row.trailing)
        func length(_ pieces: [Row.Piece], _ gap: CGFloat) -> CGFloat {
            pieces.reduce(0) { $0 + width($1) } + gap * CGFloat(max(pieces.count - 1, 0))
        }
        // How much room is missing when the name is cut to a width.
        func lack(_ cut: CGFloat = .infinity) -> CGFloat {
            let name = details.first(where: \.canShorten).map(width) ?? 0
            return length(details, 7) + (trailing.isEmpty ? 0 : 10 + length(trailing, 6)) - limit - max(0, name - cut)
        }
        if lack() > 0 { details = details.map(\.compact) }
        if lack(Self.legible) > 0 { details.removeAll(where: \.isOptional) }
        if lack(Self.legible) > 0 { trailing = trailing.map(\.compact) }
        if lack(Self.least) > 0, let name = details.firstIndex(where: \.canShorten) { details.remove(at: name) }
        while lack(Self.least) > 0, let last = details.lastIndex(where: { !$0.isFirm }) { details.remove(at: last) }

        let excess = max(0, lack())
        let name = details.firstIndex(where: \.canShorten)
        let spots = details.enumerated().map { index, piece in
            let room = width(piece) - (index == name ? excess : 0)
            defer { left += room + 7 }
            return Spot(piece: piece, x: left, room: room)
        }
        let ends = trailing.reversed().map { piece in
            let room = width(piece)
            defer { right -= room + 6 }
            return Spot(piece: piece, x: right - room, room: room)
        }
        return (spots, ends.reversed())
    }

    // Only the rows in view are put into words, however long the list is. It is drawn again when one of their times is
    // about to read differently.
    private func worded(_ piece: Row.Piece) -> Row.Piece {
        guard let date = piece.date else { return piece }
        if !isFollowingTime {
            isFollowingTime = true
            withObservationTracking {
                _ = timekeeper.turns
            } onChange: { [weak self] in
                MainActor.assumeIsolated {
                    self?.isFollowingTime = false
                    self?.needsDisplay = true
                }
            }
        }
        var piece = piece
        piece.text = timekeeper.moment(of: date).text
        return piece
    }

    override func accessibilityChildren() -> [Any]? {
        if areElementsCurrent { return rows.compactMap { elements[$0.id] } }
        var current: [String: RowElement] = [:]
        for (index, row) in rows.enumerated() {
            let element = elements[row.id] ?? RowElement(self, row)
            element.row = row
            element.setAccessibilityParent(self)
            // The parent space of an accessibility element starts at the bottom, even in a flipped view.
            var frame = frame(of: index)
            frame.origin.y = bounds.height - frame.maxY
            element.setAccessibilityFrameInParentSpace(frame)
            element.setAccessibilityRole(row.isCaption ? .staticText : .button)
            current[row.id] = element
        }
        elements = current
        areElementsCurrent = true
        return rows.compactMap { elements[$0.id] }
    }

    fileprivate func press(_ id: String) -> Bool {
        guard rows.contains(where: { $0.id == id && !$0.isCaption }) else { return false }
        onPick(id, .one)
        return true
    }

    fileprivate func showMenu(_ id: String) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == id }), let menu = makeMenu(id) else { return false }
        let frame = frame(of: index)
        // The menu tracks the pointer until it closes, which must not hold up the answer to the assistive client.
        DispatchQueue.main.async { [weak self] in
            menu.popUp(positioning: nil, at: NSPoint(x: frame.minX + 12, y: frame.maxY), in: self)
        }
        return true
    }

    private func isChosen(_ index: Int) -> Bool {
        rows.indices.contains(index) && (marked.isEmpty ? index == selected : marked.contains(rows[index].id))
    }

    private final class RowElement: NSAccessibilityElement {
        private weak var list: ListView?
        var row: Row
        private var id: String { row.id }

        init(_ list: ListView, _ row: Row) {
            self.list = list
            self.row = row
        }

        // Put together when it is asked for, so that the time in it is right.
        override func accessibilityLabel() -> String? { row.label }

        override func isAccessibilitySelected() -> Bool {
            MainActor.assumeIsolated { [list, id] in
                list.map { $0.marked.isEmpty ? $0.selection == id : $0.marked.contains(id) } ?? false
            }
        }

        override func accessibilityPerformPress() -> Bool {
            MainActor.assumeIsolated { [list, id] in list?.press(id) ?? false }
        }

        override func accessibilityPerformShowMenu() -> Bool {
            MainActor.assumeIsolated { [list, id] in list?.showMenu(id) ?? false }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        lines = [:]
        images = [:]
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, size.width > 0,
            let first = index(at: max(dirtyRect.minY, 0))
        else { return }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        // Rows on the move can be seen away from their place, so none of them is left out by where it belongs.
        let isShifting = drag != nil || !slides.isEmpty
        for index in (isShifting ? 0 : first)..<rows.count where rows[index].id != carried {
            var frame = place(of: index)
            if isShifting {
                guard frame.intersects(dirtyRect) else { continue }
                frame.origin.y = pixel(frame.minY)
            } else if frame.minY >= dirtyRect.maxY {
                break
            }
            if isChosen(index) {
                fill(frame, as: .chosen, joined: (isChosen(index - 1), isChosen(index + 1)), context)
            } else if rows[index].id == pressed {
                fill(frame, as: .pressed, context)
            }
            draw(rows[index], in: frame.insetBy(dx: inset + Self.padding, dy: 0), context)
        }
        if let index = carried.flatMap({ id in rows.firstIndex { $0.id == id } }) { drawCarried(index, context) }
    }

    private enum Backing {
        case chosen, pressed
    }

    // Neighbouring rows chosen together read as one shape.
    private func fill(
        _ frame: NSRect, as backing: Backing, joined: (above: Bool, below: Bool) = (false, false), _ context: CGContext
    ) {
        let (above, below) = joined
        var area = frame.insetBy(dx: inset, dy: 0)
        area.origin.y += above ? 0 : 0.5
        area.size.height -= (above ? 0 : 0.5) + (below ? 0 : 0.5)
        let isFocused = window?.firstResponder === self
        NSColor.labelColor.withAlphaComponent(backing == .pressed ? 0.07 : isFocused ? 0.11 : 0.07).setFill()
        let radii = RectangleCornerRadii(
            topLeading: above ? 0 : 8, bottomLeading: below ? 0 : 8, bottomTrailing: below ? 0 : 8,
            topTrailing: above ? 0 : 8)
        context.addPath(Path(roundedRect: area, cornerRadii: radii, style: .continuous).cgPath)
        context.fillPath()
    }

    // The carried row rises from the list as it is taken and sinks back as it lands. In the hand it follows the
    // pointer, and the others leave open the place where it would land.
    private func drawCarried(_ index: Int, _ context: CGContext) {
        var frame = place(of: index)
        frame.origin.y = pixel(frame.minY)
        let height = lift
        if isChosen(index) {
            fill(frame, as: .chosen, context)
        } else if rows[index].id == pressed {
            fill(frame, as: .pressed, context)
        }
        let card = frame.insetBy(dx: inset, dy: 0)
        let shape = Path(roundedRect: card, cornerRadius: 8, style: .continuous).cgPath
        context.saveGState()
        let grown = 1 + 0.02 * height
        context.translateBy(x: card.midX, y: card.midY)
        context.scaleBy(x: grown, y: grown)
        context.translateBy(x: -card.midX, y: -card.midY)
        if height > 0 {
            context.saveGState()
            context.setShadow(
                offset: CGSize(width: 0, height: -2 * height), blur: 12 * height,
                color: NSColor.black.withAlphaComponent(0.24 * height).cgColor)
            Self.lifted.withAlphaComponent(height).setFill()
            context.addPath(shape)
            context.fillPath()
            context.restoreGState()
            NSColor.labelColor.withAlphaComponent(0.1 * height).setStroke()
            context.addPath(shape)
            context.strokePath()
        }
        draw(rows[index], in: card.insetBy(dx: Self.padding, dy: 0), context)
        context.restoreGState()
    }

    private func draw(_ row: Row, in area: NSRect, _ context: CGContext) {
        var frame = area
        if let meter = row.meter, !row.details.isEmpty {
            frame.size.height -= Self.meter
            draw(meter, in: area, indent: row.indent + (row.icon == nil ? 0 : row.iconWidth + 8), context)
        }
        let isTall = !row.details.isEmpty
        let center = isTall ? frame.minY + 18 : row.isCaption ? frame.maxY - 11 : frame.midY
        let baseline = pixel(center + row.title.font.capHeight / 2)
        var left = frame.minX + row.indent
        if let icon = row.icon {
            draw(icon, at: left + (row.iconWidth - width(icon)) / 2, baseline: baseline, center: center, context)
            left += row.iconWidth + 8
        }
        var right = frame.maxX
        if !isTall, !row.trailing.isEmpty {
            for piece in row.trailing.reversed() {
                right -= width(piece)
                draw(piece, at: right, baseline: baseline, center: center, context)
                right -= 6
            }
            right -= 4
        }
        if isTall, let remark = row.remark {
            if let picture = remark.picture {
                let place = NSPoint(x: right - picture.size.width, y: pixel(center - picture.size.height / 2))
                picture.draw(in: NSRect(origin: place, size: picture.size))
            }
            right -= Self.corner
        }

        let limit = right - left
        let title = line(row.title)
        if CTLineGetTypographicBounds(title, nil, nil, nil) <= limit {
            draw(title, x: left, baseline, context)
        } else if row.lines > 1, isTall {
            let text = attributed(row.title)
            let typesetter = CTTypesetterCreateWithAttributedString(text)
            let count = CTTypesetterSuggestLineBreak(typesetter, 0, limit)
            draw(CTTypesetterCreateLine(typesetter, CFRange(location: 0, length: count)), x: left, baseline, context)
            let rest = CTTypesetterCreateLine(typesetter, CFRange(location: count, length: text.length - count))
            draw(
                truncated(rest, to: frame.maxX - left, row.truncation, row.title), x: left, baseline + 17, context)
        } else {
            draw(truncated(title, to: limit, row.truncation, row.title), x: left, baseline, context)
        }
        if row.isStruck {
            Theme.faint.setFill()
            NSRect(
                x: left, y: pixel(baseline - row.title.font.xHeight / 2), width: min(width(row.title), limit), height: 1
            ).fill()
        }
        guard isTall else { return }

        let below = pixel(frame.maxY - 17 + NSFont.systemFont(ofSize: 12.5).capHeight / 2)
        let foot = foot(of: row, in: frame)
        for spot in foot.details + foot.trailing {
            let piece = spot.piece
            if spot.room < width(piece) {
                let end: CTLineTruncationType = piece.text.contains("/") ? .middle : .end
                draw(truncated(line(piece), to: spot.room, end, piece), x: spot.x, below, context)
            } else {
                draw(piece, at: spot.x, baseline: below, center: frame.maxY - 17, context)
            }
        }
    }

    // A person is a round picture. Without one it is their letter, and an empty round while that is not known, so
    // that no letter shows up only to give way to the picture.
    private func draw(_ face: Face, of piece: Row.Piece, in round: NSRect, _ context: CGContext) {
        context.saveGState()
        context.addEllipse(in: round)
        context.clip()
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        round.fill()
        if case .image(let image) = face {
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: round)
        } else if !piece.text.isEmpty {
            let letter = line(piece)
            let width = CTLineGetTypographicBounds(letter, nil, nil, nil)
            draw(letter, x: pixel(round.midX - width / 2), pixel(round.midY + piece.font.capHeight / 2), context)
        }
        context.restoreGState()
        // A hairline keeps a picture apart from a pane of its own colour.
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        context.setLineWidth(0.5)
        context.strokeEllipse(in: round.insetBy(dx: 0.25, dy: 0.25))
    }

    // The parts fill a track from the left, each as wide as its share of the largest row. The total stands beside it.
    private func draw(_ meter: Row.Meter, in area: NSRect, indent: CGFloat, _ context: CGContext) {
        let center = area.maxY - 15
        if !meter.label.isEmpty {
            let label = Row.Piece(text: meter.label, color: Theme.secondary, font: Self.figures)
            draw(
                line(label), x: pixel(area.maxX - width(label)), pixel(center + Self.figures.capHeight / 2), context)
        }
        let track = NSRect(
            x: area.minX + indent, y: center - 2, width: area.width - indent - Self.reading, height: 4)
        context.saveGState()
        context.addPath(CGPath(roundedRect: track, cornerWidth: 2, cornerHeight: 2, transform: nil))
        context.clip()
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        track.fill()
        var left = track.minX
        for part in meter.parts where part.share > 0 {
            let width = max(2, track.width * part.share)
            part.color.setFill()
            NSRect(x: left, y: track.minY, width: width - 1, height: track.height).fill()
            left += width
        }
        context.restoreGState()
    }

    private func draw(_ emblem: Emblem, in tile: NSRect, _ context: CGContext) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let isBacked = emblem.tone == (isDark ? .dark : .light)
        context.saveGState()
        context.addPath(Path(roundedRect: tile, cornerRadius: 5, style: .continuous).cgPath)
        context.clip()
        if isBacked {
            (isDark ? NSColor(white: 1, alpha: 0.92) : NSColor(white: 0.13, alpha: 1)).setFill()
            tile.fill()
        }
        let room = isBacked ? tile.insetBy(dx: 2.5, dy: 2.5) : tile
        let size = emblem.image.size
        let scale = min(room.width / size.width, room.height / size.height)
        let fitted = NSSize(width: size.width * scale, height: size.height * scale)
        NSGraphicsContext.current?.imageInterpolation = .high
        emblem.image.draw(
            in: NSRect(
                x: room.midX - fitted.width / 2, y: room.midY - fitted.height / 2, width: fitted.width,
                height: fitted.height))
        // A hairline keeps a logo apart from a pane of its own colour.
        NSColor.labelColor.withAlphaComponent(0.14).setStroke()
        context.addPath(Path(roundedRect: tile, cornerRadius: 5, style: .continuous).cgPath)
        context.strokePath()
        context.restoreGState()
    }

    private func draw(_ piece: Row.Piece, at x: CGFloat, baseline: CGFloat, center: CGFloat, _ context: CGContext) {
        if let face = piece.face {
            let round = NSRect(x: pixel(x), y: pixel(center - Self.avatar / 2), width: Self.avatar, height: Self.avatar)
            return draw(face, of: piece, in: round, context)
        }
        if piece.isTile {
            let tile = NSRect(x: x, y: pixel(center - Self.tile / 2), width: Self.tile, height: Self.tile)
            if let emblem = piece.emblem { return draw(emblem, in: tile, context) }
            NSColor.labelColor.withAlphaComponent(0.09).setFill()
            context.addPath(Path(roundedRect: tile, cornerRadius: 5, style: .continuous).cgPath)
            context.fillPath()
            let letter = line(piece)
            let width = CTLineGetTypographicBounds(letter, nil, nil, nil)
            return draw(letter, x: pixel(tile.midX - width / 2), pixel(center + piece.font.capHeight / 2), context)
        }
        if let mark = piece.mark {
            let box = NSRect(x: pixel(x), y: pixel(center - Self.glyph / 2), width: Self.glyph, height: Self.glyph)
            return mark.draw(in: box, context)
        }
        if let glyph = piece.glyph {
            let box = NSRect(x: pixel(x), y: pixel(center - Self.glyph / 2), width: Self.glyph, height: Self.glyph)
            return glyph.draw(in: box, color: piece.color, context)
        }
        guard piece.symbol != nil else { return draw(line(piece), x: x, baseline, context) }
        guard let image = image(piece) else { return }
        image.draw(
            in: NSRect(
                x: x, y: pixel(center - image.size.height / 2), width: image.size.width, height: image.size.height))
    }

    private func draw(_ line: CTLine, x: CGFloat, _ baseline: CGFloat, _ context: CGContext) {
        context.textPosition = NSPoint(x: x, y: baseline)
        CTLineDraw(line, context)
    }

    private func pixel(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }

    private func width(_ piece: Row.Piece) -> CGFloat {
        if piece.face != nil { return Self.avatar }
        if piece.isTile { return Self.tile }
        if piece.glyph != nil || piece.mark != nil { return Self.glyph }
        return piece.symbol == nil
            ? CTLineGetTypographicBounds(line(piece), nil, nil, nil) : image(piece)?.size.width ?? 0
    }

    private func image(_ piece: Row.Piece) -> NSImage? {
        if let image = images[piece] { return image }
        guard let symbol = piece.symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        else { return nil }
        let traits = piece.font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: CGFloat]
        let style = NSImage.SymbolConfiguration(pointSize: piece.font.pointSize, weight: .init(traits?[.weight] ?? 0))
        let styled = image.withSymbolConfiguration(style.applying(.init(paletteColors: [piece.color])))
        images[piece] = styled
        return styled
    }

    private func attributed(_ piece: Row.Piece) -> NSAttributedString {
        NSAttributedString(
            string: piece.text,
            attributes: [
                .font: piece.font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): piece.color.cgColor,
            ])
    }

    private func line(_ piece: Row.Piece) -> CTLine {
        if let line = lines[piece] { return line }
        if lines.count > 4000 { lines = [:] }
        var text = NSAttributedString()
        effectiveAppearance.performAsCurrentDrawingAppearance { text = attributed(piece) }
        let line = CTLineCreateWithAttributedString(text)
        lines[piece] = line
        return line
    }

    private func truncated(_ line: CTLine, to width: CGFloat, _ type: CTLineTruncationType, _ piece: Row.Piece)
        -> CTLine
    {
        var dots = piece
        dots.text = "…"
        return CTLineCreateTruncatedLine(line, width, type, self.line(dots)) ?? line
    }
}
