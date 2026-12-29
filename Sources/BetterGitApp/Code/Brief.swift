import AppKit
import BetterGitCore

// What a change means for its kind of file, set in rows that stand above the lines of the file or in their place.
struct Brief {
    enum Row: Hashable {
        case summary
        case group(Int)
        case item(Int)
        // A file with places that may refer to an item, in one of its two versions.
        case place(item: Int, file: Int)
        case more(List, Int)
        case remark
        case edge
    }

    enum List: Hashable {
        case groups
        case items(Int)
        case places(Int)
    }

    // What a press on a row leads to.
    enum Deed: Equatable {
        case group(Int)
        case item(Int)
        case list(List)
        case lines(Range<Int>)
        case place(SemanticLocation)
    }

    // What was opened by hand. It is kept by name, so it stays open when the file is read again.
    struct Openings {
        var groups: Set<String> = []
        var items: [String: Bool] = [:]
        var lists: Set<String> = []
    }

    enum Face { case plain, strong, title, figure, code, name }
    enum Tone { case text, secondary, faint, added, removed, warning, attention }

    // The rows are set a little smaller than the code and grow with it.
    struct Fonts {
        let plain, strong, title, figure, code, name: NSFont
        let line, baseline, indent: CGFloat

        init(_ size: CGFloat) {
            let size = max(11, size - 1)
            plain = .systemFont(ofSize: size)
            strong = .systemFont(ofSize: size, weight: .medium)
            title = .systemFont(ofSize: size, weight: .semibold)
            figure = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
            code = .monospacedSystemFont(ofSize: size - 0.5, weight: .regular)
            name = .monospacedSystemFont(ofSize: size - 0.5, weight: .medium)
            line = (size * 1.54).rounded()
            baseline = ((line - plain.ascender + plain.descender) / 2 + plain.ascender).rounded()
            indent = Brief.width(of: "00", code).rounded(.up)
        }

        subscript(face: Face) -> NSFont {
            switch face {
            case .plain: plain
            case .strong: strong
            case .title: title
            case .figure: figure
            case .code: code
            case .name: name
            }
        }
    }

    struct Sign: Equatable {
        let symbol: String
        let tone: Tone
    }

    struct Piece {
        let text: String
        let face: Face
        let tone: Tone
        let x, width: CGFloat
        let line: Int
        var marks: [Range<Int>] = []
        // The place of its file that this piece leads to.
        var link: Int?
    }

    // One version of something too long to stand beside the other, set like the lines of a diff.
    struct Band {
        let lines: Range<Int>
        let kind: Line.Kind
    }

    struct Setting {
        var top: CGFloat = 0, bottom: CGFloat = 0, height: CGFloat = 0
        var sign: Sign?
        var pieces: [Piece] = []
        var bands: [Band] = []
        var isCritical = false
    }

    // The words of a row start where the names of files do.
    static let left: CGFloat = 60
    private static let widest: CGFloat = 900
    private static let many = 40
    private static let few = 4

    let source: Source
    let lines: [Range<Int>?]
    let isFollowed: Bool
    let rows: [Row]
    let settings: [Setting]
    let fonts: Fonts
    let right: CGFloat
    private(set) var opened: Set<Int> = []
    private let unfolded: Set<Int>
    private let column: CGFloat
    private let key: Key

    private struct Key: Equatable {
        let source: Int
        let width, size: CGFloat
        let isFollowed: Bool
    }

    // Rows that were set before are used again, so opening one of thousands does not set the others anew.
    init(
        _ source: Source, lines: [Range<Int>?], metrics: Metrics, openings: Openings = Openings(), isFollowed: Bool,
        discussed: IndexSet = [], like last: Brief? = nil
    ) {
        let key = Key(source: source.id, width: metrics.width, size: metrics.style.size, isFollowed: isFollowed)
        let known = last?.key == key ? last : nil
        let fonts = known?.fonts ?? Fonts(metrics.style.size)
        let right = min(metrics.width - Metrics.trailing, Self.left + Self.widest)
        (self.source, self.lines, self.isFollowed, self.key) = (source, lines, isFollowed, key)
        (self.fonts, self.right) = (fonts, right)
        let column = known?.column ?? Self.column(of: source, fonts, right: right)
        self.column = column
        unfolded = Set(
            source.groups.indices.filter { index in
                !source.groups[index].isAside || openings.groups.contains(source.groups[index].name)
            })
        if !isFollowed {
            opened = Set(
                source.names.indices.filter { item in
                    guard let range = lines[safe: item] ?? nil else { return false }
                    return openings.items[source.names[item]] ?? discussed.intersects(integersIn: range)
                })
        }
        let rows = Self.rows(source, unfolded: unfolded, opened: opened, openings: openings, isFollowed: isFollowed)
        self.rows = rows
        let settled = known.map { Dictionary(zip($0.rows, $0.settings), uniquingKeysWith: { first, _ in first }) }
        let compositor = Compositor(source: source, fonts: fonts, right: right, column: column, isFollowed: isFollowed)
        settings = rows.map { settled?[$0] ?? compositor.set($0) }
    }

    private static func rows(
        _ source: Source, unfolded: Set<Int>, opened: Set<Int>, openings: Openings, isFollowed: Bool
    ) -> [Row] {
        // A few more than the limit are shown at once: a row that stands for them would save no room.
        func shown(_ count: Int, of list: List, limit: Int) -> Int {
            count <= limit + 2 || openings.lists.contains(source.name(of: list)) ? count : limit
        }
        var rows: [Row] = [.summary]
        let groups = shown(source.groups.count, of: .groups, limit: many)
        for (index, group) in source.groups.prefix(groups).enumerated() {
            if !group.name.isEmpty { rows.append(.group(index)) }
            guard unfolded.contains(index) else { continue }
            let count = shown(group.items.count, of: .items(index), limit: many)
            for item in group.items.prefix(count) {
                rows.append(.item(item))
                let files = source.files[item].count
                // Where a change may reach is part of what it means for code. Elsewhere it waits until it is asked for.
                guard files > 0, isFollowed || opened.contains(item) else { continue }
                let reached = shown(files, of: .places(item), limit: few)
                rows += (0..<reached).map { Row.place(item: item, file: $0) }
                if files > reached { rows.append(.more(.places(item), files - reached)) }
            }
            if group.items.count > count { rows.append(.more(.items(index), group.items.count - count)) }
        }
        if source.groups.count > groups { rows.append(.more(.groups, source.groups.count - groups)) }
        if source.report.partial { rows.append(.remark) }
        rows.append(.edge)
        return rows
    }

    // Versions, types and translations are compared down a column. Long names go past it rather than push it away.
    private static func column(of source: Source, _ fonts: Fonts, right: CGFloat) -> CGFloat {
        guard source.report.kind.isTable else { return 0 }
        let face = Compositor.face(of: source.report.kind)
        let widest = source.report.items.prefix(200).map { width(of: tidy($0.title), fonts[face]) }.max() ?? 0
        return left + min(widest, (right - left) * 0.42) + 20
    }

    var isWhole: Bool { lines.indices.allSatisfy { lines[$0] == nil || opened.contains($0) } }

    func isFolded(_ group: Int) -> Bool { !unfolded.contains(group) }

    func deed(_ row: Row, link: Int? = nil) -> Deed? {
        switch row {
        case .summary, .remark, .edge: return nil
        case .group(let index): return source.groups[index].isAside ? .group(index) : nil
        case .more(let list, _): return .list(list)
        case .place(let item, let file):
            let places = source.files[item][file].places
            return (places[safe: link ?? 0] ?? places.first).map(Deed.place)
        case .item(let index):
            if let range = lines[safe: index] ?? nil { return isFollowed ? .lines(range) : .item(index) }
            return source.report.items[index].location.map(Deed.place)
        }
    }

    // Whether a press opens or folds something right there.
    func opens(_ row: Row) -> Bool {
        switch deed(row) {
        case .group, .item: true
        case .list, .lines, .place, nil: false
        }
    }

    // The entry a line of the file belongs to. Of several around each other the innermost is meant.
    static func item(at line: Int, in lines: [Range<Int>?]) -> Int? {
        lines.indices.filter { lines[$0]?.contains(line) == true }
            .min { lines[$0]?.count ?? 0 < lines[$1]?.count ?? 0 }
    }

    // What a row says, for those who hear it and for the pasteboard.
    func words(_ row: Row) -> String {
        if case .place(let item, let file) = row {
            let file = source.files[item][file]
            let lines = file.places.map { String($0.line) }.joined(separator: ", ")
            return "\(file.version.path), \(file.places.count == 1 ? "line" : "lines") \(lines)"
                + (file.version.side == .left ? " in the old version" : "")
                + (source.touched.contains(file.version) ? ", also changed" : "")
        }
        guard case .item(let index) = row else {
            let setting = rows.firstIndex(of: row).map { settings[$0] }
            return setting?.pieces.map(\.text).joined(separator: " ") ?? ""
        }
        let item = source.report.items[index]
        let value = [item.before, item.after].compactMap { $0.map(Self.tidy) }.joined(separator: " to ")
        return [item.action.rawValue.capitalized, Self.tidy(item.title), value, Self.tidy(item.detail)]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // What spans several lines in the source is set anew here, so it is taken as one.
    static func tidy(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.utf16.count > 2000 ? String(line.prefix(2000)) + "…" : line
    }

    static func width(of text: String, _ font: NSFont) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }
}

extension Brief {
    // A file on one side of the comparison. The same path can hold other code on each of them.
    struct Version: Hashable, Sendable {
        let path: String
        let side: Side
    }

    // A report in the order it is read, with a name for everything that can be opened.
    struct Source {
        struct Group {
            let name: String
            let items: [Int]
            // Stands back behind the others and opens folded.
            let isAside: Bool
        }

        struct File {
            let version: Version
            let places: [SemanticLocation]
        }

        let id = Diff.nextID()
        let report: SemanticReport
        // The files it reaches that are part of the same change.
        let touched: Set<Version>
        let groups: [Group]
        let names: [String]
        let files: [[File]]

        init(_ report: SemanticReport, touched: Set<Version> = []) {
            (self.report, self.touched) = (report, touched)
            var order: [String] = []
            var members: [String: [Int]] = [:]
            var seen: [String: Int] = [:]
            var names: [String] = []
            for (index, item) in report.items.enumerated() {
                if members[item.group] == nil { order.append(item.group) }
                members[item.group, default: []].append(index)
                let name = "\(item.group)\n\(item.title)\n\(item.action.rawValue)"
                seen[name, default: 0] += 1
                names.append("\(name)\n\(seen[name] ?? 1)")
            }
            self.names = names
            // What other packages bring along matters less than what the project asks for itself.
            func isIndirect(_ name: String) -> Bool {
                report.kind == .dependencies
                    && ["transitive", "indirect"].contains { name.lowercased().contains($0) }
            }
            let isMixed = order.contains { !isIndirect($0) }
            let groups = order.map { name in
                Group(name: name, items: members[name] ?? [], isAside: isMixed && isIndirect(name))
            }
            self.groups = groups.filter { !$0.isAside } + groups.filter(\.isAside)
            files = report.items.map { item in
                var versions: [Version] = []
                var places: [Version: [SemanticLocation]] = [:]
                for place in item.related {
                    let version = Version(place)
                    if places[version] == nil { versions.append(version) }
                    if places[version]?.contains(place) != true { places[version, default: []].append(place) }
                }
                return versions.map { File(version: $0, places: places[$0] ?? []) }
            }
        }

        func name(of list: List) -> String {
            switch list {
            case .groups: "groups"
            case .items(let group): "items \(groups[group].name)"
            case .places(let item): "places \(names[item])"
            }
        }

        // The lines of the diff behind each entry. One that is about another file, or about none, has no lines here.
        func lines(in diff: Diff, path: String, oldPath: String?) -> [Range<Int>?] {
            let index = Diff.Index(diff)
            return report.items.map { item in
                guard let place = item.location, place.path == path || place.path == oldPath,
                    let lines = index.lines(at: place)
                else { return nil }
                guard item.action != .added, item.action != .removed, diff.lines[lines.lowerBound].kind == .added
                else { return lines }
                // What the first line was before stands right above it.
                var first = lines.lowerBound
                while first > 0, diff.lines[first - 1].kind == .removed { first -= 1 }
                return first..<lines.upperBound
            }
        }
    }
}

extension Brief.Version {
    init(_ place: SemanticLocation) { self.init(path: place.path, side: place.side) }
}

extension Diff {
    // Finds the lines that hold a place in one of the two versions of the file.
    struct Index {
        private let diff: Diff
        private let old, new: [Int]

        init(_ diff: Diff) {
            self.diff = diff
            old = diff.lines.indices.filter { diff.lines[$0].kind != .added }
            new = diff.lines.indices.filter { diff.lines[$0].kind != .removed }
        }

        func lines(at place: SemanticLocation) -> Range<Int>? {
            let rows = place.side == .left ? old : new
            // The first of the rows whose number is not below another one.
            func first(from number: Int) -> Int {
                var (low, high) = (0, rows.count)
                while low < high {
                    let middle = (low + high) / 2
                    let line = diff.lines[rows[middle]]
                    if (place.side == .left ? line.old : line.new) < number { low = middle + 1 } else { high = middle }
                }
                return low
            }
            let start = first(from: place.line)
            let end = first(from: place.endLine + 1)
            return start < end ? rows[start]..<(rows[end - 1] + 1) : nil
        }
    }
}

extension SemanticKind {
    // The lines hold more than what can be said about them, so they follow it instead of waiting to be opened.
    var isFollowed: Bool { self == .schema || self == .api }

    // What is said depends on other files as well as on this one.
    var reachesOthers: Bool { self == .api || self == .translations }

    var isTable: Bool { self == .dependencies || self == .schema || self == .translations }

    fileprivate func count(_ number: Int) -> String {
        switch self {
        case .dependencies: "\(number.formatted()) \(number == 1 ? "dependency" : "dependencies")"
        case .schema: Subject.count(number, "schema change")
        case .api: Subject.count(number, "signature")
        case .translations: Subject.count(number, "translation")
        case .tests: Subject.count(number, "scenario")
        }
    }
}

extension SemanticAction {
    // In the order they are counted.
    fileprivate static let all: [SemanticAction] = [.missing, .removed, .downgraded, .upgraded, .changed, .added]

    fileprivate var symbol: String {
        switch self {
        case .added: "plus"
        case .removed: "minus"
        case .changed: "pencil"
        case .upgraded: "arrow.up"
        case .downgraded: "arrow.down"
        case .missing: "exclamationmark.triangle"
        }
    }

    fileprivate var tone: Brief.Tone {
        switch self {
        case .added: .added
        case .removed: .removed
        case .changed: .secondary
        case .upgraded: .attention
        case .downgraded, .missing: .warning
        }
    }
}

// Gives every kind of row its words, in the type and the order they are read in.
private struct Compositor {
    let source: Brief.Source
    let fonts: Brief.Fonts
    let right, column: CGFloat
    let isFollowed: Bool

    private var kind: SemanticKind { source.report.kind }

    static func face(of kind: SemanticKind) -> Brief.Face {
        switch kind {
        case .schema, .api: .name
        case .dependencies, .translations, .tests: .plain
        }
    }

    func set(_ row: Brief.Row) -> Brief.Setting {
        switch row {
        case .summary: summary()
        case .group(let index): title(of: source.groups[index])
        case .item(let index): entry(source.report.items[index])
        case .place(let item, let file): place(source.files[item][file])
        case .more(let list, let count): more(list, count)
        case .remark: remark()
        case .edge: Brief.Setting(height: isFollowed ? 18 : 10)
        }
    }

    private func words(from left: CGFloat = Brief.left, top: CGFloat = 4, bottom: CGFloat = 4) -> Words {
        Words(fonts, left: left, right: right, top: top, bottom: bottom)
    }

    // A single entry says it all by itself.
    private func summary() -> Brief.Setting {
        let aside = Set(source.groups.filter(\.isAside).flatMap(\.items))
        let items = source.report.items.indices.filter { !aside.contains($0) }.map { source.report.items[$0] }
        guard source.report.items.count > 1 else { return Brief.Setting(height: 8) }
        var words = words(top: 14)
        let counts = SemanticAction.all.compactMap { action -> (action: SemanticAction, count: Int)? in
            let count = items.count { $0.action == action }
            return count > 0 ? (action: action, count: count) : nil
        }
        if counts.count == 1, let only = counts.first {
            words.add("\(kind.count(only.count)) \(only.action.rawValue)", .strong, .text)
        } else {
            words.add(kind.count(items.count), .strong, .text)
            for (action, count) in counts {
                words.add("\(count.formatted()) \(action.rawValue)", .figure, action.tone, gap: 14)
            }
        }
        if !aside.isEmpty { words.add("\(aside.count.formatted()) transitive", .figure, .secondary, gap: 14) }
        let places = Set(items.flatMap(\.related))
        if kind == .api, !places.isEmpty {
            let files = Subject.count(Set(places.map(\.path)).count, "file")
            words.add("\(Subject.count(places.count, "possible reference")) in \(files)", .figure, .secondary, gap: 14)
        }
        return words.setting
    }

    private func title(of group: Brief.Source.Group) -> Brief.Setting {
        var words = words(top: 12, bottom: 2)
        words.add(group.name, .title, .text, limit: 3)
        if group.isAside { words.add(group.items.count.formatted(), .figure, .secondary, gap: 8) }
        return words.setting
    }

    private func entry(_ item: SemanticItem) -> Brief.Setting {
        var words = words()
        let isCritical = item.level == .critical
        words.setting.isCritical = isCritical
        words.setting.sign = Brief.Sign(
            symbol: item.action.symbol,
            tone: isCritical ? .removed : item.level == .attention ? .warning : item.action.tone)
        words.add(item.title, Self.face(of: kind), isCritical ? .removed : .text)
        let (before, after) = (Brief.tidy(item.before ?? ""), Brief.tidy(item.after ?? ""))
        let face: Brief.Face =
            switch kind {
            case .dependencies: .figure
            case .schema, .api: .code
            case .translations, .tests: .plain
            }
        let tone: Brief.Tone = item.action == .downgraded ? .warning : .text
        if kind == .api {
            // A signature that is new or gone and says no more than its name is not said twice.
            words.stack(before, after == item.title ? "" : after, face)
        } else if !before.isEmpty, !after.isEmpty {
            if !words.pair(before, after, face, tone, column: column) { words.stack(before, after, face) }
        } else {
            words.add(before + after, face, .secondary, gap: 16, column: column)
        }
        var detail = item.detail
        if detail.isEmpty, item.action == .missing, before.isEmpty, after.isEmpty { detail = "Missing" }
        if detail.isEmpty, kind == .api, !item.related.isEmpty {
            detail = Subject.count(Set(item.related).count, "possible reference")
        }
        let isUrgent = item.level != .normal || item.action == .missing
        words.add(
            detail, .plain, isCritical ? .removed : isUrgent ? .warning : .secondary, gap: 14,
            column: before.isEmpty && after.isEmpty ? column : 0)
        return words.setting
    }

    private func place(_ file: Brief.Source.File) -> Brief.Setting {
        var words = words(from: Brief.left + fonts.indent, top: 2, bottom: 2)
        let path = file.version.path
        let name = (path as NSString).lastPathComponent
        let folder = String(path.dropLast(name.count))
        let room = (right - Brief.left - fonts.indent) * 0.7
        let isWide = Brief.width(of: path, fonts.plain) <= room
        words.add(isWide ? folder : folder.isEmpty ? "" : "…/", .plain, .secondary)
        words.add(name, .plain, .text)
        let shown = file.places.count > 9 ? 8 : file.places.count
        for (index, place) in file.places.prefix(shown).enumerated() {
            words.add("\(place.line)", .figure, .attention, gap: index == 0 ? 12 : 8, link: index)
        }
        if file.places.count > shown {
            words.add("\((file.places.count - shown).formatted()) more", .figure, .secondary, gap: 8)
        }
        if file.version.side == .left { words.add("Old version", .plain, .faint, gap: 14) }
        if source.touched.contains(file.version) { words.add("Also changed", .plain, .faint, gap: 14) }
        return words.setting
    }

    private func more(_ list: Brief.List, _ count: Int) -> Brief.Setting {
        guard case .places = list else {
            var words = words()
            words.add("Show \(count.formatted()) more", .plain, .secondary)
            return words.setting
        }
        var words = words(from: Brief.left + fonts.indent, top: 2, bottom: 2)
        words.add("Show \(count.formatted()) more \(count == 1 ? "file" : "files")", .plain, .secondary)
        return words.setting
    }

    private func remark() -> Brief.Setting {
        var words = words(top: 8)
        words.setting.sign = Brief.Sign(symbol: "info.circle", tone: .secondary)
        words.add("Some of the code could not be read here, so there may be more to this.", .plain, .secondary)
        return words.setting
    }
}

// Puts the words of one row in lines. What has no room beside the rest goes on in lines of its own.
private struct Words {
    private let fonts: Brief.Fonts
    private let left, right: CGFloat
    private var x: CGFloat
    private var line = 0
    private var isFresh = true
    var setting: Brief.Setting

    init(_ fonts: Brief.Fonts, left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) {
        (self.fonts, self.left, self.right, x) = (fonts, left, max(right, left + 80), left)
        setting = Brief.Setting(top: top, bottom: bottom, height: top + fonts.line + bottom)
    }

    mutating func add(
        _ text: String, _ face: Brief.Face, _ tone: Brief.Tone, gap: CGFloat = 0, column: CGFloat = 0, limit: Int = 4,
        link: Int? = nil
    ) {
        let text = Brief.tidy(text)
        guard !text.isEmpty else { return }
        let width = Brief.width(of: text, fonts[face])
        let start = isFresh ? x : max(x + gap, column)
        if start + width <= right { return put(text, face, tone, at: start, width, link: link) }
        if !isFresh { next() }
        wrap(text, face, tone, from: left, limit: limit)
    }

    // Both versions next to each other. Says no when there is not enough room for them.
    mutating func pair(
        _ before: String, _ after: String, _ face: Brief.Face, _ tone: Brief.Tone, column: CGFloat
    ) -> Bool {
        let arrow = "→"
        let (first, second, third) = (width(before, face), width(arrow, .plain), width(after, face))
        let start = isFresh ? x : max(x + 16, column)
        guard start + first + second + third + 14 <= right else { return false }
        put(before, face, .secondary, at: start, first)
        put(arrow, .plain, .faint, at: x + 7, second)
        put(after, face, tone, at: x + 7, third)
        return true
    }

    // The two versions below each other.
    mutating func stack(_ before: String, _ after: String, _ face: Brief.Face) {
        let marks = before.isEmpty || after.isEmpty ? nil : Emphasis.compare(before, after)
        let versions = [(before, Line.Kind.removed, marks?.0 ?? []), (after, Line.Kind.added, marks?.1 ?? [])]
        var isStacked = false
        for (text, kind, marks) in versions where !text.isEmpty {
            if !isFresh { next() }
            let first = line
            wrap(text, face, .text, from: left + fonts.indent, limit: 8, marks: marks)
            setting.bands.append(Brief.Band(lines: first..<(line + 1), kind: kind))
            isStacked = true
        }
        // Whatever is said next starts a line of its own.
        if isStacked { next() }
    }

    private func width(_ text: String, _ face: Brief.Face) -> CGFloat { Brief.width(of: text, fonts[face]) }

    private mutating func next() {
        line += 1
        x = left
        isFresh = true
    }

    private mutating func put(
        _ text: String, _ face: Brief.Face, _ tone: Brief.Tone, at start: CGFloat, _ width: CGFloat,
        marks: [Range<Int>] = [], link: Int? = nil
    ) {
        setting.pieces.append(
            Brief.Piece(
                text: text, face: face, tone: tone, x: start, width: width, line: line, marks: marks, link: link))
        setting.height = setting.top + CGFloat(line + 1) * fonts.line + setting.bottom
        x = start + width
        isFresh = false
    }

    private mutating func wrap(
        _ text: String, _ face: Brief.Face, _ tone: Brief.Tone, from start: CGFloat, limit: Int,
        marks: [Range<Int>] = []
    ) {
        let typesetter = CTTypesetterCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: fonts[face]]))
        let units = text as NSString
        var offset = 0
        for row in 0..<limit where offset < units.length {
            if row > 0 { next() }
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, offset, Double(right - start)))
            let end = min(offset + count, units.length)
            var part = units.substring(with: NSRange(location: offset, length: end - offset))
            if part.last == " " { part.removeLast() }
            if row == limit - 1, end < units.length { part = String(part.dropLast(2)) + "…" }
            let extent = offset..<(offset + part.utf16.count)
            let own = marks.filter { $0.overlaps(extent) }.map { mark in
                let shared = mark.clamped(to: extent)
                return (shared.lowerBound - offset)..<(shared.upperBound - offset)
            }
            put(part, face, tone, at: start, width(part, face), marks: own)
            offset = end
        }
    }
}
