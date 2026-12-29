import AppKit

struct Style: Equatable {
    var size: CGFloat = 14
    var isSplit = false
    var rendersDocuments = true
    var readsMeaning = true
    var comparison = Contrast.beside
    var rules = Rules()
}

struct Metrics: Equatable {
    static let header: CGFloat = 44
    // The title of a part: a row as tall as a header under some room that sets the part off from what is above.
    static let band: CGFloat = 54
    static let spacing: CGFloat = 20
    static let gap: CGFloat = 34
    static let note: CGFloat = 64
    static let trailing: CGFloat = 20

    let style: Style
    let width: CGFloat
    let font, numberFont: NSFont
    let advance, numberAdvance, lineHeight, baseline: CGFloat

    init(style: Style, width: CGFloat) {
        self.style = style
        self.width = width
        font = .monospacedSystemFont(ofSize: style.size, weight: .regular)
        numberFont = .monospacedDigitSystemFont(ofSize: max(style.size - 2.5, 9), weight: .regular)
        advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        numberAdvance = ("0" as NSString).size(withAttributes: [.font: numberFont]).width
        lineHeight = (style.size * 1.57).rounded()
        baseline = ((lineHeight - font.ascender + font.descender) / 2 + font.ascender).rounded()
    }

    var columnWidth: CGFloat { style.isSplit ? (width / 2).rounded(.down) : width }

    func gutter(_ digits: Int) -> CGFloat { (numberEdge(digits) + 10 + advance + 8).rounded() }
    func numberEdge(_ digits: Int) -> CGFloat { 16 + numberAdvance * CGFloat(max(digits, 3)) }
    func columns(_ digits: Int) -> Int { max(20, Int((columnWidth - gutter(digits) - Self.trailing) / advance)) }

    // Whether everything but what folds is the same.
    func isAlike(_ other: Metrics?) -> Bool {
        guard let other, width == other.width else { return false }
        var style = other.style
        style.rules = self.style.rules
        return style == self.style
    }
}

struct Layout {
    enum Row: Equatable {
        case line(Int)
        case pair(Int?, Int?)
        case gap(Range<Int>)
        case digest(Digest)
        case hunk(Int)
        case thread(Int)
        case annotation(Int)
        // A row of what the change means.
        case fact(Int)
    }

    static let context = 4
    let rows: [Row]
    let brief: Brief?
    private(set) var tops: [CGFloat]
    private let groups: [Int: ReadingGroup]
    private let owners: [Int]

    var height: CGFloat { tops[rows.count] }

    // Threads about the whole file are keyed by -1.
    init(
        _ diff: Diff, metrics: Metrics, revealed: IndexSet, groups: [ReadingGroup] = [], folded: Set<Int> = [],
        annotations: [Int: [Int]] = [:], annotationHeight: (Int) -> CGFloat = { _ in 0 }, threads: [Int: [Int]],
        threadHeight: (Int) -> CGFloat, brief: Brief? = nil
    ) {
        rows = Self.rows(
            diff, isSplit: metrics.style.isSplit, revealed: revealed, groups: groups, folded: folded,
            annotations: annotations, threads: threads, brief: brief)
        self.brief = brief
        self.groups = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        owners = Self.owners(groups, count: diff.lines.count)
        let limit = metrics.columns(diff.digits)
        func height(_ index: Int?) -> CGFloat {
            guard let index, diff.lines[index].columns > limit else { return metrics.lineHeight }
            return CGFloat(Cells.wrap(diff.lines[index], limit: limit).starts.count) * metrics.lineHeight
        }
        tops = []
        tops.reserveCapacity(rows.count + 1)
        var y: CGFloat = 0
        for row in rows {
            tops.append(y)
            switch row {
            case .line(let index): y += height(index)
            case .pair(let left, let right): y += left == right ? height(left) : max(height(left), height(right))
            case .gap, .hunk, .digest: y += Metrics.gap
            case .annotation(let index): y += annotationHeight(index)
            case .thread(let index): y += threadHeight(index)
            case .fact(let index): y += brief?.settings[index].height ?? 0
            }
        }
        tops.append(y)
    }

    static func rows(
        _ diff: Diff, isSplit: Bool, revealed: IndexSet, groups: [ReadingGroup] = [], folded: Set<Int> = [],
        annotations: [Int: [Int]] = [:], threads: [Int: [Int]], brief: Brief? = nil
    ) -> [Row] {
        var composer = Composer(
            diff, isSplit: isSplit, groups: groups, folded: folded, annotations: annotations, threads: threads)
        return composer.compose(revealed: revealed, brief: brief)
    }

    // The group each line belongs to, or -1.
    fileprivate static func owners(_ groups: [ReadingGroup], count: Int) -> [Int] {
        guard !groups.isEmpty else { return [] }
        var owners = [Int](repeating: -1, count: count)
        for group in groups {
            for range in group.ranges { for line in range.clamped(to: 0..<count) { owners[line] = group.id } }
        }
        return owners
    }

    func group(of line: Int) -> ReadingGroup? {
        guard !owners.isEmpty, owners[line] >= 0 else { return nil }
        return groups[owners[line]]
    }

    func groups(of digest: Digest) -> [ReadingGroup] { digest.groups.compactMap { groups[$0] } }

    func row(at y: CGFloat) -> Int {
        var low = 0
        var high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if tops[middle + 1] <= y { low = middle + 1 } else { high = middle }
        }
        return min(low, max(rows.count - 1, 0))
    }

    func row(of line: Int) -> Int? {
        rows.firstIndex {
            switch $0 {
            case .line(let index): index == line
            case .pair(let left, let right): left == line || right == line
            case .gap(let range): range.contains(line)
            case .digest(let digest): digest.covers(line)
            case .hunk, .thread, .annotation, .fact: false
            }
        }
    }

    func row(of fact: Brief.Row) -> Int? {
        guard let brief else { return nil }
        return rows.firstIndex { if case .fact(let index) = $0 { brief.rows[index] == fact } else { false } }
    }

    // The row that names a group. One that moved is named at both ends, so the end nearest to a line is meant.
    func row(naming group: Int, near line: Int) -> Int? {
        var best: (row: Int, distance: Int)?
        for (row, kind) in rows.enumerated() {
            guard case .digest(let digest) = kind, digest.groups.contains(group) else { continue }
            let distance = digest.covers(line) ? 0 : abs(digest.place - line)
            if distance < best?.distance ?? .max { best = (row, distance) }
        }
        return best?.row
    }

    func top(of row: Int) -> CGFloat { tops[row] }
    func height(of row: Int) -> CGFloat { tops[row + 1] - tops[row] }
}

// Puts the lines of a diff in rows. What was passed over since the last line in sight gathers in one row, however
// many places it comes from.
private struct Composer {
    private struct Run {
        var groups: [Int] = []
        var folded: [Range<Int>] = []
        var unchanged: [Range<Int>] = []
        var attached: [Int] = []
    }

    private let diff: Diff
    private let isSplit: Bool
    private let groups: [Int: ReadingGroup]
    private let owners: [Int]
    private let folded: [Bool]
    private let annotations, threads: [Int: [Int]]
    private var rows: [Layout.Row] = []
    private var run = Run()
    private var attached: Set<Int> = []
    // The open groups that already have their title above the lines that are being added.
    private var titled: Set<Int> = []

    init(
        _ diff: Diff, isSplit: Bool, groups: [ReadingGroup], folded: Set<Int>, annotations: [Int: [Int]],
        threads: [Int: [Int]]
    ) {
        (self.diff, self.isSplit, self.annotations, self.threads) = (diff, isSplit, annotations, threads)
        self.groups = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let owners = Layout.owners(groups, count: diff.lines.count)
        self.owners = owners
        self.folded = folded.isEmpty ? [] : owners.map { $0 >= 0 && folded.contains($0) }
    }

    mutating func compose(revealed: IndexSet, brief: Brief?) -> [Layout.Row] {
        let shown = visibility(revealed: revealed)
        rows.reserveCapacity(min(diff.lines.count, 4096))
        attach(-1)
        guard let brief else {
            add(diff.lines.indices, shown)
            return rows
        }
        guard !brief.isFollowed else {
            rows.append(contentsOf: brief.rows.indices.map(Layout.Row.fact))
            add(diff.lines.indices, shown)
            return rows
        }
        // Lines wait inside the entries they belong to. What is said about them does not wait with them.
        let said = Set(annotations.keys).union(threads.keys).filter { $0 >= 0 }.sorted()
        for (index, row) in brief.rows.enumerated() {
            if row == .edge { for line in said { attach(line) } }
            rows.append(.fact(index))
            guard case .item(let item) = row, let lines = brief.lines[safe: item] ?? nil else { continue }
            if brief.opened.contains(item) {
                add(lines, shown)
            } else {
                for line in said where lines.contains(line) { attach(line) }
            }
        }
        return rows
    }

    private mutating func add(_ lines: Range<Int>, _ shown: [Bool]) {
        var (index, edit, hunk) = (lines.lowerBound, 0, 0)
        titled = []
        while index < lines.upperBound {
            while hunk < diff.hunks.count, diff.hunks[hunk] < index { hunk += 1 }
            if hunk < diff.hunks.count, diff.hunks[hunk] == index {
                close()
                titled = []
                rows.append(.hunk(index))
            }
            while edit < diff.edits.count, diff.edits[edit].upperBound <= index { edit += 1 }
            if edit < diff.edits.count, diff.edits[edit].contains(index) {
                let part = diff.edits[edit].clamped(to: lines)
                add(part)
                index = part.upperBound
                continue
            }
            if isFolded(index) {
                fold(index)
            } else if shown[index] {
                add(index, index)
            } else {
                if owner(of: index) == nil { titled = [] }
                run.unchanged.extend(to: index)
            }
            index += 1
        }
        close()
    }

    private func isFolded(_ line: Int) -> Bool { !folded.isEmpty && folded[line] }
    private func owner(of line: Int) -> Int? { owners.isEmpty || owners[line] < 0 ? nil : owners[line] }

    // Lines can belong to more than one entry. What is said about them is said once.
    private mutating func attach(_ line: Int) {
        guard annotations[line] != nil || threads[line] != nil, attached.insert(line).inserted else { return }
        if let items = annotations[line] { rows.append(contentsOf: items.map(Layout.Row.annotation)) }
        if let items = threads[line] { rows.append(contentsOf: items.map(Layout.Row.thread)) }
    }

    private mutating func fold(_ line: Int) {
        if let owner = owner(of: line), run.groups.last != owner, !run.groups.contains(owner) {
            run.groups.append(owner)
        }
        run.folded.extend(to: line)
        if annotations[line] != nil || threads[line] != nil { run.attached.append(line) }
    }

    // What is said about folded lines stays in sight under the row that stands for them.
    private mutating func close() {
        guard !run.folded.isEmpty || !run.unchanged.isEmpty else { return }
        let done = run
        run = Run()
        if done.folded.isEmpty {
            rows.append(contentsOf: done.unchanged.map(Layout.Row.gap))
        } else {
            let place = min(done.folded[0].lowerBound, done.unchanged.first?.lowerBound ?? .max)
            rows.append(
                .digest(Digest(groups: done.groups, place: place, folded: done.folded, unchanged: done.unchanged)))
        }
        for line in done.attached { attach(line) }
    }

    private mutating func add(_ left: Int?, _ right: Int?) {
        close()
        let lines = left == right ? [left] : [left, right]
        let owners = lines.compactMap { $0.flatMap(owner) }
        if owners.isEmpty, let line = left ?? right, diff.lines[line].kind == .context { titled = [] }
        var fresh: [Int] = []
        for owner in owners where titled.insert(owner).inserted { fresh.append(owner) }
        if let first = fresh.first, let place = lines.compactMap({ $0 }).first(where: { owner(of: $0) == first }) {
            rows.append(.digest(Digest(groups: fresh, place: place)))
        }
        rows.append(isSplit ? .pair(left, right) : .line(left ?? right ?? 0))
        if let left { attach(left) }
        if let right, right != left { attach(right) }
    }

    // Within an edit the lines worth reading stay next to each other. A group that folds stands above them when it
    // comes first and below them otherwise, so it never parts what went from what came.
    private mutating func add(_ edit: Range<Int>) {
        let pairs: [ReadingPlan.Pair] = isSplit ? pairs(in: edit) : edit.map { ($0, nil) }
        guard edit.contains(where: isFolded) else {
            for (left, right) in pairs { add(left, right) }
            return
        }
        var done: Set<Int> = []
        func pending(_ line: Int?) -> Int? {
            guard let line, isFolded(line), let owner = owner(of: line), !done.contains(owner) else { return nil }
            return owner
        }
        func inSight(_ line: Int?) -> Int? { line.flatMap { isFolded($0) ? nil : $0 } }
        var later: [Int] = []
        var isReading = false
        for (left, right) in pairs {
            for owner in [pending(left), pending(right)].compactMap({ $0 }) where done.insert(owner).inserted {
                if isReading, !isSplit { later.append(owner) } else { fold(owner, in: edit) }
            }
            let sides = (inSight(left), inSight(right))
            guard sides.0 != nil || sides.1 != nil else { continue }
            isReading = true
            add(sides.0, sides.1)
        }
        for owner in later { fold(owner, in: edit) }
    }

    // The lines of an edit are paired as a whole, so a part of it that stands alone is paired anew.
    private func pairs(in edit: Range<Int>) -> [ReadingPlan.Pair] {
        diff.edits.contains(edit) ? diff.pairs(in: edit) : ReadingPlan.pairs(diff.lines, in: edit)
    }

    private mutating func fold(_ owner: Int, in edit: Range<Int>) {
        for range in groups[owner]?.ranges ?? [] { for line in range.clamped(to: edit) { fold(line) } }
    }

    // Lines of an edit that is folded as a whole need no context around them.
    private func visibility(revealed: IndexSet) -> [Bool] {
        let count = diff.lines.count
        guard diff.isPatch else { return Array(repeating: true, count: count) }
        var shown = [Bool](repeating: false, count: count)
        func show(_ range: Range<Int>) {
            for index in range.clamped(to: 0..<count) { shown[index] = true }
        }
        let context = Layout.context
        for edit in diff.edits where folded.isEmpty || edit.contains(where: { !folded[$0] }) {
            show((edit.lowerBound - context)..<(edit.upperBound + context))
        }
        for anchor in Set(threads.keys).union(annotations.keys) where anchor >= 0 && !isFolded(anchor) {
            show((anchor - context)..<(anchor + 2))
        }
        for range in revealed.rangeView { show(range) }
        var index = 0
        while index < count {
            guard !shown[index], !isFolded(index) else {
                index += 1
                continue
            }
            let start = index
            while index < count, !shown[index], !isFolded(index) { index += 1 }
            // A few lines take no more room than the row that would stand for them, unless there is one anyway.
            let isJoined = start > 0 && isFolded(start - 1) || index < count && isFolded(index)
            if index - start <= 4, !isJoined { show(start..<index) }
        }
        return shown
    }
}
