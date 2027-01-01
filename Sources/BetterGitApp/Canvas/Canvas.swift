import AppKit
import BetterGitCore
import SwiftUI

@MainActor
final class Canvas: NSView {
    struct Position {
        var block: String?
        var line: Int?
        var offset: CGFloat = 0
        // Where the view was when this was its position.
        var top: CGFloat?
    }

    struct Fragment {
        let text: CTLine
        let start: Int
        let inset: CGFloat
    }

    struct FragmentKey: Hashable {
        let diff, line, limit: Int
    }

    private(set) var book: Book?
    private(set) var blocks: [Block] = []
    private(set) var metrics = Metrics(style: Style(), width: 0)
    private(set) var tops: [CGFloat] = [0]
    private var sieve = Sieve()
    private var quiet: Set<BetterGitCore.Category> = []
    private(set) var notes: [String: Insight.Note] = [:]
    // Notes that came while the code was shown and were not in sight yet.
    private var arrivals: Set<NoteID> = []
    // What was last said about all notes at once. Those that are still to come follow it.
    private var foldsNotes = false
    private var covers: [String: Host] = [:]
    private var isPastTitle = false
    private var headers: [String: FileHeader] = [:]
    private var spareHeaders: [FileHeader] = []
    private var annotationHosts: [AnnotationKey: Host] = [:]
    private var threadHosts: [String: Host] = [:]
    var plates: [PlateKey: NSView] = [:]
    private var positions: [Reading: Position] = [:]
    private var isScheduled = false
    private var pending = Position()
    // Where the view stood when the code was last arranged, and the version of the file that its line is counted in.
    private var rest: (place: Position, diff: Int?)?
    // The files that were told that they are in sight.
    private var noticed: [Block] = []
    private var viewport: CGFloat = 0
    // Shaping every file again takes longer than a frame in a large change. While the width changes, only what is
    // in sight gets its new shape. The rest follows in small steps once the width has come to rest.
    private(set) var isRough = false
    private var refiner: Task<Void, Never>?
    private var stocker: Task<Void, Never>?
    var viewed: Viewed?
    private var glide: Spring?
    private var glided: CGFloat = 0
    // How little of a glide is left when it counts as having arrived.
    private static let arrival: CGFloat = 8
    var pressMonitor: Any?
    // The place a glide ends at, which stays the same one while the code around it grows.
    private var goal = Position()
    private lazy var ticker = Ticker(self) { [weak self] in self?.glide(by: $0) ?? false }
    var fragments: [FragmentKey: [Fragment]] = [:]
    var mixed: Ink?
    var isDrawing = false
    var pendingSegment: (String, ReviewSegment)?
    var reviewLocation: ReviewLocation?
    // A place that is gone to as soon as its file is there.
    var pendingPlace: (block: String, place: SemanticLocation)?
    var selection: Selection?
    var onExplain: ((Passage) -> Void)?
    var selectionDrag: SelectionDrag?
    lazy var selectionTicker = Ticker(self) { [weak self] in self?.advanceSelection(by: $0) ?? false }
    var hoveredGap: (block: String, range: Range<Int>)?
    var hoveredDigest: Hover?
    var hoveredFact: Fact?
    var factElements: [Fact: NSAccessibilityElement] = [:]
    var unveiling: Unveiling?
    lazy var veilTicker = Ticker(self) { [weak self] in self?.advanceVeil(by: $0) ?? false }
    var reckoner: Task<Void, Never>?
    // The files whose lines count, whichever of them are in view.
    var counted: Sieve { Sieve(categories: quiet, folders: sieve.folders) }
    var search = Search()
    var searchTask: Task<Void, Never>?
    // Where the current match came to stand when the code was last laid out.
    private var matchTop: CGFloat?
    // How far the view starts from a match that is in it, and where the view was then.
    var held: (offset: CGFloat, top: CGFloat)?
    // The version of each file that places in its lines were taken from.
    private var revisions: [String: Int] = [:]

    var makeCover: ((Book, Page) -> AnyView)?
    var makeThread: ((Page, ReviewThread) -> AnyView)?
    var onScroll: ((_ isPastTitle: Bool) -> Void)?
    var onSearch: ((Search) -> Void)?
    var makeExhibit: ((Exhibit, CGFloat) -> AnyView)?
    var onLink: ((_ address: String, _ block: Block) -> Void)?
    var onPlace: ((SemanticLocation, _ block: Block) -> Void)?
    var onRule: ((ReadingGroup.Kind, Rules.Level) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self))
        setAccessibilityRole(.group)
        setAccessibilityLabel("Code")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { isReading }
    var visible: NSRect { enclosingScrollView?.documentVisibleRect ?? bounds }

    // Whether the code is what is read. Behind the conversation it is out of reach: it holds nothing, takes no
    // clicks and hears no keys, and it keeps its place for when it is read again.
    var isReading = true {
        didSet {
            guard isReading != oldValue else { return }
            if !isReading {
                endSelectionDrag()
                catchGlide()
                if let held = window?.firstResponder as? NSView, held.isDescendant(of: self) {
                    window?.makeFirstResponder(nil)
                }
            }
            enclosingScrollView?.isHidden = !isReading
            // The keys return to the code unless something else has taken them since.
            if isReading, let window, window.firstResponder === window || window.firstResponder is KeyScrolling.Probe {
                window.makeFirstResponder(self)
            }
        }
    }

    func present(_ book: Book?) {
        guard book !== self.book else { return }
        if let current = self.book {
            positions[current.reading] = position()
            current.suspend()
        }
        for block in noticed { _ = block.come(into: .none) }
        (noticed, rest) = ([], nil)
        glide = nil
        endSelectionDrag()
        self.book = book
        selection = nil
        let awaited = pendingPlace
        clearReviewLocation()
        arrivals = []
        hoveredGap = nil
        hoveredDigest = nil
        hoveredFact = nil
        factElements = [:]
        toolTip = nil
        unveiling = nil
        reckoner?.cancel()
        reckoner = nil
        searchTask?.cancel()
        search = Search()
        held = nil
        fragments = [:]
        for host in annotationHosts.values { host.view.removeFromSuperview() }
        annotationHosts = [:]
        for host in threadHosts.values { host.view.removeFromSuperview() }
        threadHosts = [:]
        for host in covers.values { host.view.removeFromSuperview() }
        clearPlates()
        blocks = book?.flow(sieve) ?? []
        revisions = [:]
        release(blocks)
        blocks.forEach(style)
        blocks.forEach(fold)
        // The place belongs to the book it was meant for, which can take a moment to open.
        if book == nil || blocks.contains(where: { $0.id == awaited?.block }) { pendingPlace = awaited }
        // A book that was last read at another width opens with what is in sight and takes its time for the rest.
        if blocks.contains(where: { $0.isStale(metrics) }) { refineLater() }
        relayout(keeping: book.flatMap { positions[$0.reading] } ?? Position())
        book?.resume { [weak self] in self?.receive($0) }
        resolvePlace()
        reckon()
    }

    private func style(_ block: Block) {
        block.rendersDocuments = metrics.style.rendersDocuments
        block.readsMeaning = metrics.style.readsMeaning
    }

    // The files of the kinds that are named quiet stand back: their headers say so.
    func apply(
        _ style: Style, sieve: Sieve, quiet: Set<BetterGitCore.Category> = [], notes: [String: Insight.Note] = [:]
    ) {
        let isStyled = style != metrics.style
        let isFiltered = sieve != self.sieve
        let newNotes = notes != self.notes
        let newQuiet = quiet != self.quiet
        self.quiet = quiet
        let isReruled = style.rules != metrics.style.rules
        if newQuiet || isReruled || isFiltered || newNotes { reckon() }
        guard isStyled || isFiltered || newNotes else {
            if newQuiet { arrange() }
            return
        }
        if newNotes { receive(notes) }
        if isStyled || isFiltered { endSelectionDrag() }
        holdMatch()
        var place = position()
        self.sieve = sieve
        if isFiltered, let book {
            blocks = book.flow(sieve)
            // A file that comes back into view may have changed while it was left out.
            release(blocks)
            blocks.forEach(self.style)
        }
        let turns = style.rendersDocuments != metrics.style.rendersDocuments
        if isStyled {
            let old = metrics
            metrics = Metrics(style: style, width: metrics.width)
            // Rules change which lines are in sight, not how they are set.
            if !metrics.isAlike(old) { (fragments, mixed) = ([:], nil) }
            if isReruled { for block in blocks { block.settleFolds() } }
            if style.isSplit != old.style.isSplit { carrySelection() }
            hover(nil)
            hoveredFact = nil
            unveiling = nil
            blocks.forEach(self.style)
            if blocks.contains(where: { $0.isRendered && $0.isStale(metrics) }) { refineLater() }
        }
        if isReruled {
            openMatch()
            place = heldPlace ?? place
        }
        if turns || isFiltered, !search.query.isEmpty { runSearch() }
        relayout(keeping: place)
    }

    func fit(_ width: CGFloat) {
        let height = enclosingScrollView?.contentSize.height ?? 0
        guard width > 0, width != metrics.width || height != viewport else { return }
        let place = position()
        viewport = height
        if width != metrics.width {
            if metrics.width > 0, !blocks.isEmpty { refineLater() }
            metrics = Metrics(style: metrics.style, width: width)
        }
        relayout(keeping: place)
    }

    private func refineLater() {
        isRough = true
        refiner?.cancel()
        refiner = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            while !Task.isCancelled, let self, self.isRough, !self.refine() {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    // Shapes blocks out of sight for a few milliseconds. Returns whether all of them are done.
    private func refine() -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.004
        for block in blocks where block.isStale(metrics) {
            block.shaped(metrics)
            if ProcessInfo.processInfo.systemUptime > deadline { return false }
        }
        isRough = false
        relayout(keeping: position())
        return true
    }

    // A block that comes into sight before the rest is done has to have its true height first.
    private func isOutOfShape(in rect: NSRect) -> Bool {
        guard isRough else { return false }
        return blocks(in: rect).contains { index in
            let block = blocks[index]
            return abs(tops[index + 1] - tops[index] - block.height(metrics) - space(after: block)) > 0.5
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        fragments = [:]
        mixed = nil
        needsDisplay = true
        for header in headers.values { header.needsDisplay = true }
    }

    private func receive(_ update: Page.Update) {
        reckon(after: .milliseconds(120))
        holdMatch()
        if case .blocks = update, let book {
            let place = standing
            blocks = book.flow(sieve)
            release(blocks)
            hoveredFact = nil
            blocks.forEach(style)
            blocks.forEach(fold)
            if blocks.contains(where: { $0.isRendered && $0.isStale(metrics) }) { refineLater() }
            relayout(keeping: place)
            if !search.query.isEmpty { runSearch() }
            return
        }
        if case .block(let block) = update {
            release([block])
            if hoveredFact?.block == block.id { hoveredFact = nil }
            fold(block)
            if block.isRendered, block.isStale(metrics) { refineLater() }
        }
        guard !isScheduled else { return }
        isScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    // Agent writes its notes one after another. Where the reader was taken stays marked for as long as its note is
    // there, whatever else comes in around it.
    private func receive(_ notes: [String: Insight.Note]) {
        func ids(_ notes: [String: Insight.Note]) -> Set<NoteID> {
            Set(notes.flatMap { block, note in note.segments.map { NoteID(block: block, place: $0.place) } })
        }
        let present = ids(notes)
        arrivals = arrivals.union(present.subtracting(ids(self.notes))).intersection(present)
        self.notes = notes
        if let (block, segment) = pendingSegment, !present.contains(NoteID(block: block, place: segment.place)) {
            pendingSegment = nil
        }
        if let note = reviewLocation?.note, !present.contains(note) { reviewLocation = nil }
    }

    // Says it of all notes, and of those that are still to come.
    func foldNotes(_ isFolded: Bool, keeping place: Position) {
        foldsNotes = isFolded
        for block in blocks { block.settleNotes() }
        relayout(keeping: place)
    }

    // What is selected or pointed at is known by its place among the lines. In another version of the file that place
    // holds other lines, or none at all.
    private func release(_ blocks: [Block]) {
        for block in blocks {
            let (old, new) = (revisions[block.id], block.diff?.id)
            revisions[block.id] = new
            guard let old, old != new else { continue }
            if selectionDrag?.block.id == block.id { endSelectionDrag() }
            if selection?.block == block.id { selection = nil }
            if hoveredGap?.block == block.id { hoveredGap = nil }
            if hoveredDigest?.block == block.id { hover(nil) }
            if unveiling?.block == block.id { unveiling = nil }
            if reviewLocation?.diff == old { reviewLocation = nil }
            needsDisplay = true
        }
    }

    // A file that was viewed opens folded once its change is known to be the one that was read, unless it was
    // opened by hand since.
    private func fold(_ block: Block) {
        guard let viewed, !block.isCover, !block.isHeld, block.mark != nil else { return }
        viewed.verify(block)
        if viewed.contains(block) { block.isCollapsed = true }
    }

    // Where the reader is, by the line that was in sight last. What a change means can have come in above that line, or
    // gone from there, since the code was laid out.
    private var standing: Position {
        guard let rest, rest.place.top == visible.minY, rest.place.line != nil,
            let block = blocks.first(where: { $0.id == rest.place.block }), !block.isRendered, !block.isCollapsed,
            block.diff?.id == rest.diff, let line = rest.place.line, block.layout(metrics)?.row(of: line) != nil
        else { return position() }
        return rest.place
    }

    private func settle() {
        isScheduled = false
        relayout(keeping: standing)
        resolveSegment()
        resolvePlace()
        if !search.query.isEmpty { runSearch() }
    }

    func relayout(keeping place: Position) {
        guard metrics.width > 0 else {
            pending = place
            tops = Array(repeating: 0, count: blocks.count + 1)
            return
        }
        // Whoever scrolls on has let go of the match.
        if held?.top != visible.minY { held = nil }
        let isOnItsWay = glide != nil && place.top == visible.minY
        var y: CGFloat = 0
        tops = []
        tops.reserveCapacity(blocks.count + 1)
        // In a rough pass the true shape goes to the block before the place that is kept and to about two screens
        // after it.
        let first = isRough ? max(0, (place.block.flatMap { id in blocks.firstIndex { $0.id == id } } ?? 0) - 1) : 0
        var ahead = isRough ? viewport * 3 : .infinity
        var isLeftRough = false
        for (index, block) in blocks.enumerated() {
            tops.append(y)
            block.foldsNotes = foldsNotes
            block.annotate(notes[block.id])
            let isExact = index >= first && ahead > 0
            if !isExact, block.isStale(metrics) { isLeftRough = true }
            let height = block.height(metrics, isExact: isExact)
            if isExact { ahead -= height }
            y += height + space(after: block)
        }
        tops.append(y)
        if isRough, !isLeftRough {
            isRough = false
            refiner?.cancel()
        }
        if y > viewport, let last = blocks.indices.last { y = max(y + 40, tops[last] + viewport) }
        setFrameSize(NSSize(width: metrics.width, height: max(y, viewport)))
        needsDisplay = true
        if isOnItsWay { glideOn(from: place) } else { scroll(toY: self.y(of: place)) }
        held?.top = visible.minY
        matchTop = topOfMatch()
        arrange()
    }

    // Notes where the current match is in the view, before its file or the rules change. Once its file has changed
    // that can no longer be told, so what was noted first counts until the new version is searched.
    private func holdMatch() {
        guard let matchTop else { return }
        held = isInSight(matchTop) ? (visible.minY - matchTop, visible.minY) : nil
    }

    // A cover and the title of a part belong to what follows them. Folded files stand in a row, a line apart.
    private func space(after block: Block) -> CGFloat {
        block.isFile ? (block.isCollapsed ? 1 : Metrics.spacing) : 0
    }

    func clearReviewLocation() {
        pendingSegment = nil
        pendingPlace = nil
        if reviewLocation != nil {
            reviewLocation = nil
            needsDisplay = true
        }
    }

    func position() -> Position {
        guard metrics.width > 0 else { return pending }
        var place = position(at: visible.minY)
        place.top = visible.minY
        return place
    }

    private func position(at top: CGFloat) -> Position {
        guard !blocks.isEmpty, top >= 0 else { return Position(offset: top) }
        let index = block(at: top)
        let block = blocks[index]
        let body = top - tops[index] - Metrics.header
        if block.isRendered, !block.isCollapsed, body > 0, let place = block.sheet(metrics)?.entry(at: body) {
            return Position(block: block.id, line: place.entry, offset: place.offset)
        }
        guard block.isFile, !block.isCollapsed, body > 0, let layout = block.layout(metrics), !layout.rows.isEmpty
        else { return Position(block: block.id, offset: top - tops[index]) }
        var row = layout.row(at: body)
        while row > 0, layout.line(in: row) == nil { row -= 1 }
        guard let line = layout.line(in: row) else { return Position(block: block.id, offset: top - tops[index]) }
        return Position(block: block.id, line: line, offset: body - layout.top(of: row))
    }

    private func y(of place: Position) -> CGFloat {
        guard let id = place.block else { return place.offset }
        guard let index = blocks.firstIndex(where: { $0.id == id }) else { return 0 }
        if blocks[index].isRendered, !blocks[index].isCollapsed, let line = place.line,
            let top = blocks[index].sheet(metrics)?.y(of: line)
        {
            return tops[index] + Metrics.header + top + place.offset
        }
        guard let line = place.line, !blocks[index].isCollapsed, let layout = blocks[index].layout(metrics),
            let row = layout.row(of: line)
        else {
            return tops[index] + min(place.offset, blocks[index].height(metrics))
        }
        return tops[index] + Metrics.header + layout.top(of: row) + place.offset
    }

    func block(at y: CGFloat) -> Int {
        var low = 0
        var high = blocks.count
        while low < high {
            let middle = (low + high) / 2
            if tops[middle + 1] <= y { low = middle + 1 } else { high = middle }
        }
        return min(low, max(blocks.count - 1, 0))
    }

    func blocks(in rect: NSRect) -> Range<Int> {
        guard !blocks.isEmpty, rect.maxY > tops[0], rect.minY < tops[blocks.count] else { return 0..<0 }
        return block(at: rect.minY)..<(block(at: rect.maxY - 0.5) + 1)
    }

    // A glide goes on from where it is and at the speed it has when it is sent somewhere else, so pages turned in
    // a row add up. Scrolling by hand or a jump ends it.
    func scroll(toY y: CGFloat, isAnimated: Bool = false) {
        guard let clip = enclosingScrollView?.contentView else { return }
        let target = reachable(y)
        guard isAnimated, !Motion.isReduced else {
            glide = nil
            return move(to: target)
        }
        var spring = glide ?? Spring(value: clip.bounds.minY, target: target, response: 0.24)
        spring.target = target
        glide = spring
        goal = position(at: target)
        glided = clip.bounds.minY
        ticker.start()
    }

    private func reachable(_ y: CGFloat) -> CGFloat { max(0, min(y, frame.height - visible.height)) }

    // What arrives while the code is on its way can move the place it is headed for, but does not stop it.
    private func glideOn(from place: Position) {
        guard var spring = glide, let top = place.top, let clip = enclosingScrollView?.contentView else { return }
        let y = reachable(self.y(of: place))
        spring.value += y - top
        spring.target = reachable(self.y(of: goal))
        glide = spring
        move(to: y)
        glided = clip.bounds.minY
    }

    private func move(to y: CGFloat) {
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        enclosingScrollView?.reflectScrolledClipView(clip)
    }

    var isGliding: Bool { glide != nil }

    // A press stops the code where it is. Returns whether the code was still well on its way. Then the press is the
    // catch and nothing else, as what passed under the pointer was not aimed at.
    @discardableResult func catchGlide() -> Bool {
        guard let spring = glide else { return false }
        scroll(toY: visible.minY)
        return abs(spring.target - spring.value) > Self.arrival
    }

    // A press on anything that stands in the code catches it as well: the buttons of a header, a comment, a note.
    // The canvas and its headers see their presses themselves.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pressMonitor.map(NSEvent.removeMonitor)
        pressMonitor = nil
        guard window != nil else { return }
        pressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let self, isGliding, let window, event.window === window, let content = window.contentView,
                let target = content.hitTest(
                    content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
                target !== self, !(target is FileHeader), target.isDescendant(of: self), catchGlide()
            else { return event }
            return nil
        }
    }
    // Where the code is headed, which is where it is unless it is on its way.
    var destination: CGFloat { glide?.target ?? visible.minY }

    @discardableResult func glide(by time: Double) -> Bool {
        guard var spring = glide, let clip = enclosingScrollView?.contentView else { return false }
        // The code was moved by something else, such as a hand on the trackpad.
        guard abs(clip.bounds.minY - glided) < 0.01 else {
            glide = nil
            return false
        }
        spring.advance(by: time)
        glide = spring.isSettled ? nil : spring
        move(to: spring.isSettled ? spring.target : (spring.value * 2).rounded() / 2)
        glided = clip.bounds.minY
        return glide != nil
    }

    func arrange() {
        guard metrics.width > 0 else { return }
        let place = position()
        let visible = visible
        rest = (place, blocks[safe: block(at: visible.minY)]?.diff?.id)
        // Hosted views are measured as they come near. A new height moves everything below, so the pass starts over.
        // The same goes for what files held back while they were being read.
        if placeCovers(near: visible) || placeThreads(near: visible) || isOutOfShape(in: visible)
            || noticeFiles(in: visible)
        {
            return relayout(keeping: place)
        }
        placePlates(near: visible)
        // Headers that leave sight are handed to the files that come into it. Taking a view out of the window and
        // putting one in costs more than a frame allows, so those left over hide where they are.
        let inSight = blocks(in: visible).filter { blocks[$0].isFile }
        let used = Set(inSight.map { blocks[$0].id })
        for (id, header) in headers where !used.contains(id) {
            spareHeaders.append(header)
            headers[id] = nil
        }
        for index in inSight {
            let block = blocks[index]
            let header = headers[block.id] ?? spareHeaders.popLast() ?? makeHeader()
            headers[block.id] = header
            let last = tops[index] + block.height(metrics) - Metrics.header
            let y = max(tops[index], min(visible.minY, last))
            let frame = NSRect(x: 0, y: y, width: metrics.width, height: Metrics.header)
            if header.frame != frame { header.frame = frame }
            let isViewed = block.mark == nil ? nil : viewed?.contains(block)
            let isQuiet = !block.categories.isDisjoint(with: quiet)
            header.show(
                block, isPinned: y > tops[index], isViewed: isViewed, isQuiet: isQuiet, note: notes[block.id],
                verdict: block.tally(metrics.style.rules).verdict
            ) { [weak self] action in
                self?.perform(action, on: block)
            }
            if header.isHidden { header.isHidden = false }
        }
        for header in spareHeaders where !header.isHidden { header.isHidden = true }
        if selectionDrag != nil { updateSelectionHead() }
        stock()
        guard let book else { return }
        if let first = file(from: block(at: visible.minY)), let page = book.page(owning: first) {
            page.focus = page.blocks.firstIndex { $0 === first } ?? 0
        }
        let current = file(from: block(at: visible.minY + Metrics.header))
        if book.current != current?.id { book.current = current?.id }
        if let chapter = current.flatMap(book.index(owning:)) { book.attend(chapter) }
        let isPast = visible.minY > 44
        if isPast != isPastTitle {
            isPastTitle = isPast
            // The header works out anew what it shows. Told a frame later, it does not hold up the code that is
            // coming into sight.
            DispatchQueue.main.async { [weak self] in self?.onScroll?(isPast) }
        }
    }

    // Tells the files how much of them is in sight. Returns whether one of them changed its shape for that, which it
    // only does where nothing in sight moves.
    private func noticeFiles(in visible: NSRect) -> Bool {
        let files = blocks(in: visible).filter { blocks[$0].isFile }
        var isReshaped = false
        for block in noticed where !files.contains(where: { blocks[$0] === block }) {
            if block.come(into: .none) { isReshaped = true }
        }
        for index in files {
            let start = tops[index] + Metrics.header
            let sight: Block.Sight = visible.minY > start ? .lines : start < visible.maxY ? .opening : .none
            if blocks[index].come(into: sight) { isReshaped = true }
        }
        noticed = files.map { blocks[$0] }
        return isReshaped
    }

    // Under the title of a part, what is read is its first file.
    private func file(from index: Int) -> Block? {
        guard let block = blocks[safe: index] else { return nil }
        return block.band == nil ? block : blocks[safe: index + 1] ?? block
    }

    private func placeCovers(near visible: NSRect) -> Bool {
        guard let makeCover, let book else { return false }
        let nearby = visible.insetBy(dx: 0, dy: -visible.height)
        var used: Set<String> = []
        var isResized = false
        for index in blocks(in: nearby) where blocks[index].isCover {
            let block = blocks[index]
            guard let page = book.page(owning: block) else { continue }
            used.insert(block.id)
            let host = cover(of: block, page, in: book, makeCover)
            if host.view.superview == nil { addSubview(host.view) }
            if host.view.isHidden { host.view.isHidden = false }
            if host.width != metrics.width { host.measure(metrics.width) }
            if abs(host.height - block.extent) > 0.5 {
                block.extent = host.height
                isResized = true
            }
            let frame = NSRect(x: 0, y: tops[index], width: metrics.width, height: block.extent)
            if host.view.frame != frame { host.view.frame = frame }
        }
        // A cover of this book that leaves sight hides where it is, ready for its return. Covers of other books
        // are out of the canvas already, and only a crowd of them is let go.
        for (id, host) in covers where !used.contains(id) {
            if host.owner === book, covers.count <= 24 {
                if !host.view.isHidden { host.view.isHidden = true }
            } else {
                host.view.removeFromSuperview()
                if covers.count > 24 { covers[id] = nil }
            }
        }
        return isResized
    }

    // A chapter reads differently on its own and within a stack, so its cover belongs to one book.
    private func cover(of block: Block, _ page: Page, in book: Book, _ make: (Book, Page) -> AnyView) -> Host {
        if let host = covers[block.id], host.owner === book { return host }
        covers[block.id]?.view.removeFromSuperview()
        let host = Host(make(book, page)) { [weak self, weak block] height in
            guard let self, let block, let host = covers[block.id], abs(height - block.extent) > 0.5 else { return }
            host.height = height
            guard host.view.superview != nil else { return }
            let place = position()
            block.extent = height
            relayout(keeping: place)
        }
        host.owner = book
        covers[block.id] = host
        return host
    }

    private func placeThreads(near visible: NSRect) -> Bool {
        guard let book else { return false }
        let nearby = visible.insetBy(dx: 0, dy: -visible.height)
        var used: Set<String> = []
        var isResized = false
        var visibleNotes = Set<AnnotationKey>()
        for index in blocks(in: nearby) where !blocks[index].isCollapsed {
            let block = blocks[index]
            guard !block.anchors.isEmpty || !block.annotations.isEmpty, let page = book.page(owning: block) else {
                continue
            }
            let origin = tops[index] + Metrics.header
            let (inset, slots) = slots(of: block, from: nearby.minY - origin, to: nearby.maxY - origin)
            let width = min(metrics.width - inset - Metrics.trailing, 820)
            guard width > 0 else { continue }
            for slot in slots {
                let top = origin + slot.top
                if case .annotation(let item) = slot.item {
                    let segment = block.annotations[item].segment
                    let key = AnnotationKey(
                        block: ObjectIdentifier(block), segment: segment, folded: block.isFolded(segment),
                        size: metrics.style.size, reach: reach(from: segment, in: index))
                    visibleNotes.insert(key)
                    let host = annotationHosts[key] ?? makeAnnotation(key, in: block)
                    annotationHosts[key] = host
                    if host.width != width { host.measure(width) }
                    if block.measureAnnotation(segment, height: host.height) { isResized = true }
                    let frame = NSRect(x: inset, y: top, width: width, height: host.height)
                    if host.view.frame != frame { host.view.frame = frame }
                    continue
                }
                guard case .thread(let item) = slot.item, let makeThread else { continue }
                let thread = block.threads[item]
                used.insert(thread.id)
                let host =
                    threadHosts[thread.id]
                    ?? makeHost(makeThread(page, thread)) { [weak self, weak block] height in
                        guard let self, let block else { return }
                        let place = position()
                        if block.measured(height, for: thread.id) { relayout(keeping: place) }
                    }
                threadHosts[thread.id] = host
                if host.width != width || block.threadHeights[thread.id] == nil {
                    host.measure(width)
                    if block.measured(host.height, for: thread.id) { isResized = true }
                }
                host.view.frame = NSRect(
                    x: inset, y: top, width: width, height: block.threadHeights[thread.id] ?? slot.height)
            }
        }
        for (key, host) in annotationHosts where !visibleNotes.contains(key) {
            host.view.removeFromSuperview()
            annotationHosts[key] = nil
        }
        for (id, host) in threadHosts where !used.contains(id) {
            host.view.removeFromSuperview()
            threadHosts[id] = nil
        }
        return isResized
    }

    private func makeAnnotation(_ key: AnnotationKey, in block: Block) -> Host {
        let isNew = arrivals.remove(NoteID(block: block.id, place: key.segment.place)) != nil
        let content = InlineReview(key: key, path: block.path, isNew: isNew) { [weak self, weak block] isWide in
            guard let self, let block else { return }
            if isWide { return foldNotes(!key.folded, around: key.segment, in: block) }
            let place = position()
            block.foldAnnotation(key.segment, folded: !key.folded)
            relayout(keeping: place)
        } locate: { [weak self, weak block] in
            guard let self, let block else { return }
            follow(key.segment, in: block.id)
        } follow: { [weak self, weak block] in
            guard let self, let block else { return }
            follow(linkOf: key.segment, in: block)
        }
        let host = Host(AnyView(content)) { _ in }
        addSubview(host.view, positioned: .below, relativeTo: nil)
        return host
    }

    private func makeHeader() -> FileHeader {
        let header = FileHeader()
        addSubview(header)
        return header
    }

    // Making a header takes about a millisecond, which a jump to files that need more of them cannot spare. Enough
    // for a window full of folded files are made ahead, one at a time while the code is at rest.
    private func stock() {
        let wanted = Int(viewport / (Metrics.header + 1)) + 2
        guard stocker == nil, headers.count + spareHeaders.count < wanted else { return }
        stocker = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            while !Task.isCancelled, let self, headers.count + spareHeaders.count < wanted {
                let header = makeHeader()
                header.isHidden = true
                spareHeaders.append(header)
                try? await Task.sleep(for: .milliseconds(8))
            }
            self?.stocker = nil
        }
    }

    private func makeHost(_ content: AnyView, onResize: @escaping @MainActor (CGFloat) -> Void) -> Host {
        let host = Host(content, onResize: onResize)
        addSubview(host.view)
        return host
    }
}

@MainActor
final class Host {
    private let controller: NSHostingController<AnyView>
    private(set) var width: CGFloat = 0
    var height: CGFloat = 0
    weak var owner: AnyObject?
    var view: NSView { controller.view }

    init(_ content: AnyView, onResize: @escaping @MainActor (CGFloat) -> Void) {
        let content = content.fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height.rounded(.up)
            } action: { height in
                RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { onResize(height) } }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        controller = NSHostingController(rootView: AnyView(content))
        controller.sizingOptions = []
    }

    func measure(_ width: CGFloat) {
        self.width = width
        height = controller.sizeThatFits(in: NSSize(width: width, height: 0)).height.rounded(.up)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension Layout {
    func line(in row: Int) -> Int? {
        switch rows[row] {
        case .line(let index): index
        case .pair(let left, let right): right ?? left
        case .gap, .digest, .hunk, .thread, .annotation, .fact: nil
        }
    }
}
