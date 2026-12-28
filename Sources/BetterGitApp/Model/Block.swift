import BetterGitCore
import Foundation

@MainActor
final class Block: Identifiable {
    enum Face { case rendered, source }

    enum Content: Sendable {
        case loading
        case ready(Diff)
        case note(String)
        case cover
        case band(Part)
    }

    nonisolated let id: String
    nonisolated let path: String
    nonisolated let owner: String
    let categories: Set<BetterGitCore.Category>
    let part: Part
    private(set) var change: Change?
    private(set) var content = Content.loading
    let kind: PreviewKind?
    private(set) var preview: Preview?
    // The face that was chosen by hand. Without one it follows the preference.
    private(set) var face: Face?
    var rendersDocuments = true
    var isDeveloping = false
    // When the reader first saw that there is nothing to show yet.
    var awaited: TimeInterval?
    private var unfolded = IndexSet() { didSet { isUnfolded = !hasGaps } }
    private var isUnfolded = false
    private var sheet: Sheet?
    private var sheetMetrics: Metrics?
    private(set) var isFoldable = false
    private(set) var threads: [ReviewThread] = []
    private(set) var anchors: [Int: [Int]] = [:]
    private(set) var revealed = IndexSet()
    private var segments: [ReviewSegment] = []
    private(set) var annotations: [InlineAnnotation] = []
    // Whether a note is folded that was neither folded nor opened by hand, and those that were.
    var foldsNotes = false { didSet { if foldsNotes != oldValue { refoldNotes() } } }
    private var noteChoices: [ReviewSegment.Place: Bool] = [:]
    private var annotationAnchors: [Int: [Int]] = [:]
    private var annotationHeights: [ReviewSegment.Place: CGFloat] = [:]
    private(set) var threadHeights: [String: CGFloat] = [:]
    var isCollapsed = false
    // Opened by hand, so it stays open although it was viewed.
    var isHeld = false
    var isRequested = false
    var stamp: Date?
    // The two sides the change was read from.
    var origin = ""
    var extent: CGFloat = 132

    // The groups that were folded or opened by hand, and which of the two it was.
    private var choices: [Int: Bool] = [:]
    private var tallied: (rules: Rules, tally: Tally)?
    private var layout: Layout?
    private var metrics: Metrics?
    private var signature: (diff: Int, mark: String)?

    // What a tool wrote opens folded, and so do the tests that come after code: the code is read first.
    init(_ change: Change, owner: String, isAfterCode: Bool = false) {
        path = change.path
        self.owner = owner
        id = "\(owner)\n\(change.path)"
        self.change = change
        kind = PreviewKind.detect(change.path)
        categories = change.categories
        part = Part(categories)
        isCollapsed = part >= .generated || (part == .tests && isAfterCode)
    }

    // The title that a part of the change opens with.
    init(band part: Part, owner: String) {
        path = ""
        self.owner = owner
        // No path in Git starts with a slash, so no file takes this name.
        id = "\(owner)\n/\(part)"
        content = .band(part)
        kind = nil
        categories = []
        self.part = part
    }

    init(path: String, owner: String, content: Content) {
        self.path = path
        self.owner = owner
        id = path.isEmpty ? owner : "\(owner)\n\(path)"
        self.content = content
        kind = content.isCover ? nil : PreviewKind.detect(path)
        categories = []
        part = .code
    }

    var diff: Diff? { if case .ready(let diff) = content { diff } else { nil } }
    var isPending: Bool {
        if case .loading = content { return true }
        return isRendered && preview == nil
    }
    var isCover: Bool { content.isCover }
    var band: Part? { if case .band(let part) = content { part } else { nil } }
    var isFile: Bool { !isCover && band == nil }
    var folder: String { (path as NSString).deletingLastPathComponent }

    var expected: Int {
        guard let change, !isCollapsed else { return 0 }
        return min(change.additions + change.deletions, 2000) + 2 * Layout.context + 2
    }

    func update(_ change: Change) { self.change = change }

    // Text can be read as it is written. Anything else is only shown as it looks.
    private var isLook: Bool {
        switch content {
        case .note: change?.binary ?? true
        case .loading, .ready, .cover, .band: false
        }
    }

    private var isShowable: Bool {
        guard kind != nil, isFile else { return false }
        if case .failed? = preview { return false }
        return diff != nil || isLook
    }

    var hasFaces: Bool { isShowable && diff != nil }

    var isRendered: Bool {
        isShowable && (isLook || (face ?? (rendersDocuments ? .rendered : .source)) == .rendered)
    }

    func turn() {
        guard hasFaces else { return }
        face = isRendered ? .source : .rendered
        threadHeights = [:]
        annotationHeights = [:]
        layout = nil
        sheet = nil
    }

    // What stands in for a file that cannot be shown.
    var notice: String? {
        if case .failed(let failure)? = preview, isLook { return failure }
        if case .note(let text) = content { return text }
        return nil
    }

    func show(_ preview: Preview?) {
        self.preview = preview
        unfolded = []
        sheet = nil
        isFoldable = hasGaps
    }

    private var hasGaps: Bool {
        let stretches: [Manuscript.Stretch] =
            switch preview {
            case .prose(let script): script.stretches(revealed: unfolded)
            case .paper(let booklet): booklet.stretches(revealed: unfolded)
            case .picture, .failed, nil: []
            }
        return stretches.contains { if case .gap = $0 { true } else { false } }
    }

    func show(_ content: Content, _ preview: Preview?) {
        show(content)
        show(preview)
    }

    func show(_ content: Content) {
        self.content = content
        revealed = []
        choices = [:]
        annotationHeights = [:]
        anchorAnnotations()
        anchor()
    }

    func annotate(_ note: Insight.Note?) {
        let incoming = note?.path == path ? note?.segments ?? [] : []
        guard segments != incoming else { return }
        segments = incoming
        anchorAnnotations()
    }

    private func anchorAnnotations() {
        layout = nil
        tallied = nil
        resheet()
        annotationAnchors = [:]
        annotations = []
        guard let diff else { return }
        for segment in segments {
            guard let target = diff.location(of: segment) else { continue }
            annotationAnchors[target.last, default: []].append(annotations.count)
            annotations.append(InlineAnnotation(segment: segment, location: target))
        }
    }

    // The notes in the order they are read. Until the lines are there to place them on, it is that of their numbers.
    var notes: [ReviewSegment] {
        guard diff != nil else { return segments.sorted { $0.endLine < $1.endLine } }
        return annotationAnchors.keys.sorted().flatMap { annotationAnchors[$0] ?? [] }.map { annotations[$0].segment }
    }

    func isFolded(_ note: ReviewSegment) -> Bool { noteChoices[note.place] ?? foldsNotes }

    func foldAnnotation(_ mark: ReviewSegment, folded: Bool) {
        guard isFolded(mark) != folded, segments.contains(where: { $0.place == mark.place }) else { return }
        noteChoices[mark.place] = folded
        annotationHeights[mark.place] = nil
        layout = nil
        resheet()
    }

    // Leaves it to what was said about all notes again which of them are folded.
    func settleNotes() {
        guard !noteChoices.isEmpty else { return }
        noteChoices = [:]
        refoldNotes()
    }

    private func refoldNotes() {
        annotationHeights = [:]
        layout = nil
        resheet()
    }

    func measureAnnotation(_ mark: ReviewSegment, height: CGFloat) -> Bool {
        guard abs((annotationHeights[mark.place] ?? 0) - height) > 0.5 else { return false }
        annotationHeights[mark.place] = height
        layout = nil
        resheet()
        return true
    }

    func attach(_ threads: [ReviewThread]) {
        guard threads != self.threads else { return }
        self.threads = threads
        anchor()
    }

    func reveal(_ range: Range<Int>) {
        if isRendered {
            unfolded.insert(integersIn: range)
            return resheet()
        }
        revealed.insert(integersIn: range)
        layout = nil
    }

    func fold(_ groups: [Int], _ isFolded: Bool) {
        for group in groups { choices[group] = isFolded }
        layout = nil
    }

    // Leaves it to the rules again what is folded.
    func settleFolds() {
        guard !choices.isEmpty else { return }
        choices = [:]
        layout = nil
    }

    // Brings lines into sight wherever they are, folded or left out.
    func uncover(_ range: Range<Int>) {
        if let diff, !isRendered {
            fold(diff.groups.filter { $0.ranges.contains { $0.overlaps(range) } }.map(\.id), false)
        }
        reveal(range)
    }

    // What is being discussed is there to be read, so its group stays open until it is folded by hand.
    private var discussed: IndexSet {
        var lines = IndexSet(anchors.keys.filter { $0 >= 0 })
        for item in annotations { lines.insert(integersIn: item.location.first..<(item.location.last + 1)) }
        return lines
    }

    private func folds(_ group: ReadingGroup, _ rules: Rules, _ discussed: IndexSet) -> Bool {
        rules.folds(group) && !group.ranges.contains { discussed.intersects(integersIn: $0) }
    }

    // What the file asks to be read under the rules, whatever was opened by hand since.
    func tally(_ rules: Rules) -> Tally {
        if let tallied, tallied.rules == rules { return tallied.tally }
        var tally = Tally()
        switch content {
        case .loading: tally.isComplete = false
        // A change that could not be shown here still has to be read somewhere.
        case .note: tally.changed = change.map { $0.additions + $0.deletions } ?? 0
        case .ready, .cover, .band: break
        }
        if let diff, diff.isPatch {
            let discussed = discussed
            tally.changed = diff.edits.total
            for group in diff.groups where rules.names(group) {
                let (removed, added) = diff.changes(in: group.ranges)
                let isFolded = folds(group, rules, discussed)
                if isFolded { tally.folded += removed + added }
                var share = tally.shares[group.kind] ?? Tally.Share()
                share.lines += removed + added
                share.folded += isFolded ? removed + added : 0
                share.places += 1
                tally.shares[group.kind] = share
            }
        }
        tallied = (rules, tally)
        return tally
    }

    func toggleContext() {
        if isRendered {
            unfolded = isFullyRevealed ? [] : IndexSet(integersIn: 0..<count)
            return resheet()
        }
        guard let diff else { return }
        revealed = isFullyRevealed ? [] : IndexSet(integersIn: 0..<diff.lines.count)
        layout = nil
    }

    // The threads in sight that nobody has settled. Until the lines are there to place them on, it is those that
    // belong to this version of the file.
    var openThreads: Int {
        guard diff != nil else { return threads.count { !$0.resolved && !$0.outdated } }
        return anchors.values.joined().count { !threads[$0].resolved }
    }

    var canExpand: Bool { isRendered ? isFoldable : diff?.isPatch == true }

    // How many lines, paragraphs or pages can be folded away.
    var count: Int {
        guard isRendered else { return diff?.lines.count ?? 0 }
        return switch preview {
        case .prose(let script): script.entries.count
        case .paper(let booklet): booklet.spreads.count
        case .picture, .failed, nil: 0
        }
    }

    var isFullyRevealed: Bool {
        if isRendered { return isUnfolded }
        return diff.map { !$0.isPatch || revealed.count >= $0.lines.count } ?? true
    }

    func measured(_ height: CGFloat, for thread: String) -> Bool {
        guard abs((threadHeights[thread] ?? 0) - height) > 0.5 else { return false }
        threadHeights[thread] = height
        layout = nil
        resheet()
        return true
    }

    // The sheet is laid out again with the type that is already set.
    private func resheet() { sheetMetrics = nil }

    func sheet(_ metrics: Metrics) -> Sheet? {
        guard isRendered, let preview else { return nil }
        if let sheet, metrics.isAlike(sheetMetrics) { return sheet }
        if let last = shape, last.width != metrics.width { threadHeights = [:] }
        if let last = shape, !metrics.isAlike(last) { annotationHeights = [:] }
        let result = Sheet(preview, metrics: metrics, revealed: unfolded, attached: attached, like: sheet) { item in
            switch item {
            case .thread(let index): threadHeights[threads[index].id] ?? Self.estimate(threads[index])
            case .annotation(let index): height(ofAnnotation: index)
            }
        }
        sheet = result
        (sheetMetrics, shape) = (metrics, metrics)
        return result
    }

    private var shape: Metrics?

    private func height(ofAnnotation index: Int) -> CGFloat {
        let segment = annotations[index].segment
        return annotationHeights[segment.place] ?? (isFolded(segment) ? 38 : 96)
    }

    // Comments and notes point at lines of the source. Here they stand under what those lines became.
    private var attached: [Int: [Sheet.Attachment]] {
        guard case .prose(let script)? = preview, let diff else {
            let notes = annotationAnchors.keys.sorted().flatMap { annotationAnchors[$0] ?? [] }.map(
                Sheet.Attachment.annotation)
            let talks = anchors.keys.sorted().flatMap { anchors[$0] ?? [] }.map(Sheet.Attachment.thread)
            return notes.isEmpty && talks.isEmpty ? [:] : [0: notes + talks]
        }
        var result: [Int: [Sheet.Attachment]] = [:]
        func entry(_ line: Int) -> Int {
            guard line >= 0, let source = diff.lines[safe: line] else { return -1 }
            let side: Side = source.kind == .removed ? .left : .right
            return script.entry(at: side == .left ? source.old : source.new, side) ?? -1
        }
        for (line, items) in annotationAnchors.sorted(by: { $0.key < $1.key }) {
            result[entry(line), default: []] += items.map(Sheet.Attachment.annotation)
        }
        for (line, items) in anchors.sorted(by: { $0.key < $1.key }) {
            result[entry(line), default: []] += items.map(Sheet.Attachment.thread)
        }
        return result
    }

    // The place in one face that stands for a place in the other.
    func counterpart(of place: Int) -> Int? {
        guard case .prose(let script)? = preview, let diff else { return nil }
        if isRendered {
            guard script.entries.indices.contains(place) else { return nil }
            if let line = script.leaf(place, side: .right)?.lines?.lowerBound {
                return diff.lines.firstIndex { $0.new == line && $0.kind != .removed }
            }
            guard let line = script.leaf(place, side: .left)?.lines?.lowerBound else { return nil }
            return diff.lines.firstIndex { $0.old == line && $0.kind != .added }
        }
        guard let line = diff.lines[safe: place] else { return nil }
        return line.kind == .removed ? script.entry(at: line.old, .left) : script.entry(at: line.new, .right)
    }

    // Names the version of what is shown, as a match in its text does.
    var revision: Int? {
        guard isRendered else { return diff?.id }
        return switch preview {
        case .prose(let script): script.id
        case .paper(let booklet): booklet.id
        case .picture, .failed, nil: nil
        }
    }

    var text: Search.Text? {
        guard isRendered else { return diff.map { Search.Text(block: id, id: $0.id, lines: $0.lines.map(\.text)) } }
        return switch preview {
        case .prose(let script):
            Search.Text(block: id, id: script.id, lines: script.entries.indices.map(script.words))
        case .paper(let booklet): Search.Text(block: id, id: booklet.id, lines: booklet.texts)
        case .picture, .failed, nil: nil
        }
    }

    func layout(_ metrics: Metrics) -> Layout? {
        guard !isRendered else { return nil }
        if let layout, isShaped(metrics) { return layout }
        guard let diff else { return nil }
        if self.metrics?.width != metrics.width { threadHeights = [:] }
        if !metrics.isAlike(self.metrics) { annotationHeights = [:] }
        var shown = revealed
        for item in annotations {
            shown.insert(integersIn: item.location.first..<(item.location.last + 1))
        }
        let rules = metrics.style.rules
        let groups = diff.groups.filter(rules.names)
        var folded: Set<Int> = []
        if !groups.isEmpty {
            let discussed = discussed
            for group in groups {
                if choices[group.id] ?? folds(group, rules, discussed) {
                    folded.insert(group.id)
                } else if choices[group.id] == false {
                    // Opened by hand, a group shows all of its lines, the unchanged ones among them as well.
                    for range in group.ranges { shown.insert(integersIn: range) }
                }
            }
        }
        let result = Layout(
            diff, metrics: metrics, revealed: shown, groups: groups, folded: folded, annotations: annotationAnchors,
            annotationHeight: height(ofAnnotation:), threads: anchors,
            threadHeight: { index in
                let thread = threads[index]
                return threadHeights[thread.id] ?? Self.estimate(thread)
            })
        self.metrics = metrics
        layout = result
        return result
    }

    // Says what the file changes. It stays the same while the change does, wherever its lines move to.
    var mark: String? {
        switch content {
        case .loading, .cover, .band: return nil
        case .note:
            // A binary file has no lines to tell what it changes, so its mark holds the bytes of both sides as Git
            // names them. Where Git cannot say, as in a worktree, it holds the two sides that were compared, and the
            // file may have changed again once either of them moves.
            return change.map {
                "\($0.kind) \($0.additions) \($0.deletions)" + ($0.binary ? " \($0.blobPair ?? origin)" : "")
            }
        case .ready(let diff):
            if let signature, signature.diff == diff.id { return signature.mark }
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            func mix(_ byte: UInt8) { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
            for line in diff.lines where line.kind != .context {
                mix(line.kind.rawValue)
                line.text.utf8.forEach(mix)
                mix(10)
            }
            let mark = String(hash, radix: 36)
            signature = (diff.id, mark)
            return mark
        }
    }

    // Rules only change the shape of a file that has something to fold.
    private func isShaped(_ metrics: Metrics) -> Bool {
        self.metrics == metrics || diff?.groups.isEmpty == true && metrics.isAlike(self.metrics)
    }

    // Whether the block still has the shape it had at another width.
    func isStale(_ metrics: Metrics) -> Bool {
        isRendered
            ? preview != nil && (sheet == nil || !metrics.isAlike(sheetMetrics)) : layout != nil && !isShaped(metrics)
    }

    func shaped(_ metrics: Metrics) { if isRendered { _ = sheet(metrics) } else { _ = layout(metrics) } }

    // Out of sight, the height a block had at another width will do until there is time for the true one.
    func height(_ metrics: Metrics, isExact: Bool = true) -> CGFloat {
        if isCover { return extent }
        if band != nil { return Metrics.band }
        if isCollapsed { return Metrics.header }
        if isRendered {
            guard let preview else { return Metrics.header + 220 }
            return Metrics.header + ((isExact ? sheet(metrics) : sheet)?.height ?? Self.estimate(preview, metrics))
        }
        switch content {
        case .loading: return Metrics.header + CGFloat(expected) * metrics.lineHeight
        case .note: return Metrics.header + Metrics.note
        case .ready:
            let isRestyled = self.metrics?.style != metrics.style && !isShaped(metrics)
            let shape = isExact || isRestyled ? layout(metrics) : layout ?? layout(metrics)
            return Metrics.header + (shape?.height ?? 0)
        case .cover: return extent
        case .band: return Metrics.band
        }
    }

    private static func estimate(_ preview: Preview, _ metrics: Metrics) -> CGFloat {
        switch preview {
        case .prose(let script):
            script.stretches(revealed: []).reduce(20) { height, stretch in
                switch stretch {
                case .gap: height + Metrics.gap
                case .shown(let range):
                    range.reduce(height) {
                        $0 + metrics.lineHeight * CGFloat(1 + (script.leaf($1)?.plain.utf16.count ?? 0) / 90) + 12
                    }
                }
            }
        case .picture(let exhibit): Staging(exhibit, width: metrics.width, mode: metrics.style.comparison).height
        case .paper(let booklet):
            booklet.stretches(revealed: []).reduce(0) { height, stretch in
                switch stretch {
                case .gap: height + Metrics.gap
                case .shown(let range):
                    height + CGFloat(range.count) * Spreading(booklet, range.lowerBound, width: metrics.width).height
                }
            }
        case .failed: Metrics.note
        }
    }

    private static func estimate(_ thread: ReviewThread) -> CGFloat {
        if thread.resolved { return 56 }
        return thread.comments.reduce(32) { $0 + 56 + CGFloat($1.body.utf8.count / 80) * 21 }
    }

    private func anchor() {
        layout = nil
        tallied = nil
        resheet()
        anchors = [:]
        guard let diff else {
            let whole = threads.indices.filter {
                !threads[$0].outdated && threads[$0].line == nil && threads[$0].originalLine == nil
            }
            if !whole.isEmpty { anchors[-1] = whole }
            return
        }
        guard !threads.isEmpty else { return }
        for (index, thread) in threads.enumerated() where !thread.outdated {
            guard let line = thread.line else {
                if thread.originalLine == nil { anchors[-1, default: []].append(index) }
                continue
            }
            let position = diff.lines.firstIndex {
                thread.side == .right ? $0.new == line && $0.kind != .removed : $0.old == line && $0.kind != .added
            }
            if let position { anchors[position, default: []].append(index) }
        }
    }
}

extension Block.Content {
    var isCover: Bool { if case .cover = self { true } else { false } }
}
