import CryptoKit
import Foundation

// What a file is, in the order it asks for attention: the code first, and last what a tool wrote.
enum Part: Int, CaseIterable, Comparable, Sendable {
    case code, tests, migrations, docs, generated, lockfiles

    init(_ path: String) {
        let original = path.split(separator: "/")
        let name = original.last?.lowercased() ?? ""
        let folders = Set(original.dropLast().map { $0.lowercased() })
        func isIn(_ names: Set<String>) -> Bool { !folders.isDisjoint(with: names) }
        func has(_ marks: [String]) -> Bool { marks.contains(where: name.contains) }
        func ends(_ marks: [String]) -> Bool { marks.contains(where: name.hasSuffix) }

        if ends([".lock"]) || Self.locks.contains(name) {
            self = .lockfiles
        } else if isIn(["generated", "__generated__", "dist", "build", "vendor", "node_modules"])
            || has([".min.", ".generated.", ".g.", ".pb.", ".gen."]) || ends([".map"])
        {
            self = .generated
        } else if isIn(["doc", "docs", "documentation"]) || ends([".md", ".mdx", ".rst", ".adoc"])
            || ["readme", "license", "changelog"].contains(name)
        {
            self = .docs
        } else if isIn(["migration", "migrations", "alembic", "drizzle"]) || ends([".migration.sql"]) {
            self = .migrations
        } else if isIn([
            "test", "tests", "__tests__", "spec", "e2e", "testdata", "fixtures", "__snapshots__", "androidtest",
            "testfixtures", "__fixtures__", "__mocks__",
        ]) || original.dropLast().contains(where: { $0.hasSuffix("Tests") })
            || has([".test.", ".spec.", "_test.", "_spec."]) || name.hasPrefix("test_")
            || ["Tests.swift", "Test.swift", "Test.java", "Test.kt"].contains(where: {
                original.last?.hasSuffix($0) == true
            })
        {
            self = .tests
        } else {
            self = .code
        }
    }

    private static let locks: Set<String> = [
        "pnpm-lock.yaml", "package-lock.json", "npm-shrinkwrap.json", "bun.lockb", "package.resolved", "go.sum",
        "go.work.sum", "gradle.lockfile", "packages.lock.json", ".terraform.lock.hcl",
    ]

    var title: String {
        switch self {
        case .code: "Code"
        case .tests: "Tests"
        case .migrations: "Migrations"
        case .docs: "Docs"
        case .generated: "Generated"
        case .lockfiles: "Lockfiles"
        }
    }

    static func < (lhs: Part, rhs: Part) -> Bool { lhs.rawValue < rhs.rawValue }
}

// A comment with its replies.
struct Talk: Hashable, Sendable, Identifiable {
    let comments: [ReviewComment]
    var id: String { comments[0].id }
    // Whatever it was about is settled, so it only takes a line until somebody wants to read it.
    var isResolved: Bool { comments[0].isResolved == true }

    static func threads(_ comments: [ReviewComment]) -> [Talk] {
        let known = Set(comments.map(\.id))
        let parents = Dictionary(comments.map { ($0.id, $0.replyTo) }, uniquingKeysWith: { first, _ in first })
        func root(_ comment: ReviewComment) -> String {
            var id = comment.id
            // The bound ends the walk even if replies were to form a circle.
            for _ in 0..<comments.count {
                guard let parent = parents[id] ?? nil, known.contains(parent) else { break }
                id = parent
            }
            return id
        }
        var order: [String] = []
        var groups: [String: [ReviewComment]] = [:]
        for comment in comments.sorted(by: { $0.date < $1.date }) {
            let id = root(comment)
            if groups[id] == nil { order.append(id) }
            groups[id, default: []].append(comment)
        }
        return order.compactMap { groups[$0].map(Talk.init) }
    }
}

// Unchanged lines that the change leaves out. They are named by their numbers in the new file.
struct Gap: Hashable, Sendable {
    let first: Int
    // Nothing says how long a file goes on after its last change until the file is there.
    let last: Int?
    // How far the old numbers are behind the new ones.
    let shift: Int
    let scope: String

    var count: Int? { last.map { $0 - first + 1 } }
}

enum Row: Hashable, Sendable {
    case line(Int)
    // A line that was brought in from the file, by its number.
    case source(Int)
    case gap(Int)
    case talk(Int)
    case note(String)
    case picture
}

// A changed file, prepared for reading.
struct Leaf: Sendable, Identifiable {
    // How many lines of a gap were opened, counted from either end of it.
    struct Opening: Equatable, Sendable {
        var top = 0
        var bottom = 0
    }

    let file: ChangedFile
    let part: Part
    let inks: [Ink]
    let gaps: [Gap]
    let talks: [Talk]
    private let outline: [Row]
    let digits: Int
    // A picture or another file that is not text.
    let isBlank: Bool

    var isFolded = false
    var openings: [Int: Opening] = [:]
    var source: [Ink]?

    // Git tells paths apart by their bytes. As text, two ways to write an é are equal.
    let id: Data
    var name: String { String(file.path.split(separator: "/").last ?? "") }
    var folder: String { file.path.split(separator: "/").dropLast().joined(separator: "/") }

    init(_ annotated: AnnotatedFile) {
        file = annotated.file
        id = Data(file.path.utf8)
        part = Part(file.path)
        let lines = annotated.lines
        var inker = Inker(path: file.path, unit: Ink.unit(of: lines.lazy.filter { $0.kind.isCode }.map(\.text)))
        var inks: [Ink] = []
        var gaps: [Gap] = []
        var talks: [Talk] = []
        var rows: [Row] = []
        var highest = 1
        var isBlank = false
        inks.reserveCapacity(lines.count)
        rows.reserveCapacity(lines.count + 8)

        if file.status == .renamed || file.status == .copied, let previous = file.previousPath {
            rows.append(.note("\(file.status == .renamed ? "Renamed" : "Copied") from \(previous)"))
        }
        let isWhole = file.status == .added || file.status == .removed
        var next = 1
        var shift = 0
        var tail = 0
        for (index, line) in lines.enumerated() {
            switch line.kind {
            case .hunk:
                let end = lines[(index + 1)...].firstIndex { $0.kind == .hunk } ?? lines.endIndex
                inker.begin(lines[(index + 1)..<end].lazy.filter { $0.kind != .deletion }.map(\.text))
                if let hunk = Hunk(line.text) {
                    let start = hunk.count == 0 ? hunk.start + 1 : hunk.start
                    shift = start - (hunk.oldCount == 0 ? hunk.oldStart + 1 : hunk.oldStart)
                    if !isWhole, start > next {
                        rows.append(.gap(gaps.count))
                        gaps.append(Gap(first: next, last: start - 1, shift: shift, scope: hunk.scope))
                    }
                    next = start
                }
                tail = 0
            case .notice:
                rows.append(.note(line.text.trimmingCharacters(in: CharacterSet(charactersIn: "\\ "))))
            case .context, .addition, .deletion:
                rows.append(.line(index))
                if line.kind != .deletion { next = (line.new ?? next) + 1 }
                if let old = line.old, let new = line.new { shift = new - old }
                if line.kind == .addition { shift += 1 }
                if line.kind == .deletion { shift -= 1 }
                tail = line.kind == .context ? tail + 1 : 0
                highest = max(highest, line.old ?? 0, line.new ?? 0)
            }
            // Hunks and notices keep their place, so the lines can be found by their index.
            inks.append(inker.ink(line.text, kind: line.kind, old: line.old, new: line.new))
            for talk in Talk.threads(annotated.comments[line.id] ?? []) {
                rows.append(.talk(talks.count))
                talks.append(talk)
                let first = talk.comments[0]
                inks[index].isDiscussed = true
                guard let from = first.startLine, let to = first.line, from < to else { continue }
                for earlier in inks.indices.reversed().dropFirst() {
                    guard lines[earlier].kind.isCode else { break }
                    guard let number = first.isLeft ? inks[earlier].old : inks[earlier].new else { continue }
                    guard number >= from else { break }
                    inks[earlier].isDiscussed = true
                }
            }
        }
        // A comment on the file as a whole has no line to stand under, so it comes before the first one.
        let known = Set(lines.map(\.id))
        let loose = annotated.comments.filter { !known.contains($0.key) }.sorted { $0.key < $1.key }.flatMap(\.value)
        for (offset, talk) in Talk.threads(loose).enumerated() {
            rows.insert(.talk(talks.count), at: offset)
            talks.append(talk)
        }
        // Less than three unchanged lines at the end of a change are the last ones of the file.
        if !isWhole, !gaps.isEmpty || lines.contains(where: { $0.kind == .hunk }), tail >= 3 {
            rows.append(.gap(gaps.count))
            gaps.append(Gap(first: next, last: nil, shift: shift, scope: ""))
        }
        if !lines.contains(where: { $0.kind.isCode }) {
            if file.additions + file.deletions > 0 {
                rows.append(.note("GitHub leaves out this change because of its size."))
            } else if file.patch == nil, file.status != .renamed, file.status != .copied {
                if file.status != .removed, FileKind(file.path) == .picture {
                    rows.append(.picture)
                } else {
                    rows.append(.note("There is no text to show for this file."))
                    isBlank = true
                }
            }
        } else if annotated.incomplete {
            rows.append(.note("GitHub returned only a part of this change."))
        }

        var index = 0
        while index < inks.count {
            guard inks[index].kind == .deletion else {
                index += 1
                continue
            }
            let start = index
            while index < inks.count, inks[index].kind == .deletion { index += 1 }
            let middle = index
            while index < inks.count, inks[index].kind == .addition { index += 1 }
            Emphasis.apply(to: &inks, removed: start..<middle, added: middle..<index)
        }
        (self.inks, self.gaps, self.talks, outline) = (inks, gaps, talks, rows)
        self.isBlank = isBlank
        digits = String(highest).count
    }

    // The rows as they are to be read now, with everything that was opened.
    func rows() -> [Row] {
        guard !isFolded else { return [] }
        guard let source, !openings.isEmpty else { return outline }
        var rows: [Row] = []
        for row in outline {
            guard case .gap(let index) = row, let opening = openings[index] else {
                rows.append(row)
                continue
            }
            let last = min(gaps[index].last ?? source.count, source.count)
            let top = min(gaps[index].first + opening.top, last + 1)
            let bottom = max(last - opening.bottom + 1, top)
            rows += (gaps[index].first..<max(top, gaps[index].first)).map(Row.source)
            if top < bottom { rows.append(row) }
            rows += (bottom..<max(last + 1, bottom)).map(Row.source)
        }
        return rows
    }

    // What is still hidden, if that is known.
    func remaining(_ index: Int) -> Int? {
        let opening = openings[index] ?? Opening()
        guard let last = gaps[index].last ?? source?.count else { return nil }
        return max(last - gaps[index].first + 1 - opening.top - opening.bottom, 0)
    }

    static let portion = 30

    // Short gaps open at once. A long one opens next to the changes around it, where its lines are most likely wanted.
    mutating func open(_ index: Int, whole: Bool) {
        guard let remaining = remaining(index) else { return }
        var opening = openings[index] ?? Opening()
        if whole || remaining <= Self.portion * 2 {
            opening.top += remaining
        } else {
            let isFirst = gaps[index].first == 1
            let isLast = gaps[index].last == nil
            if !isFirst { opening.top += Self.portion }
            if !isLast { opening.bottom += Self.portion }
        }
        openings[index] = opening
    }

    func ink(_ row: Row) -> Ink? {
        switch row {
        case .line(let index): inks[safe: index]
        case .source(let number): source?[safe: number - 1]
        case .gap, .talk, .note, .picture: nil
        }
    }

    // The place of a line among the inks, which finding something in them gives.
    func row(ofInk index: Int) -> Int? { rows().firstIndex(of: .line(index)) }

    // The line of the new file that a row stands for, or comes before. A file that is gone only has old ones.
    func number(_ row: Row) -> Int? {
        switch row {
        case .line(let index): return inks[index...].lazy.compactMap(\.new).first ?? inks[index].old
        case .source(let number): return number
        case .gap(let index): return gaps[index].first + (openings[index]?.top ?? 0)
        case .talk(let index):
            let first = talks[index].comments[0]
            guard first.isLeft else { return first.line }
            return inks.firstIndex { $0.old != nil && $0.old == first.line }.flatMap { number(.line($0)) }
        case .note, .picture: return nil
        }
    }

    // The numbers of all rows at once, each as it is told above. Asked for one by one, every line of a run that was
    // taken out would look through the rest of that run.
    func numbers(of rows: [Row]) -> [Int?] {
        let lines = Pocket.Position.numbers(of: inks.map { (old: $0.old, new: $0.new) })
        // Where the lines of the old file stand, for what is said about one of them.
        var olds: [Int: Int]?
        return rows.map { row in
            switch row {
            case .line(let index): return lines[index]
            case .talk(let index):
                let first = talks[index].comments[0]
                guard first.isLeft else { return first.line }
                guard let line = first.line else { return nil }
                if olds == nil {
                    let places = inks.indices.compactMap { index in inks[index].old.map { ($0, index) } }
                    olds = Dictionary(places, uniquingKeysWith: { first, _ in first })
                }
                return olds?[line].flatMap { lines[$0] }
            case .source, .gap, .note, .picture: return number(row)
            }
        }
    }

    // The numbers of a file as it was before are those of the new one, less what the change added up to there.
    func sourced(_ lines: [String]) -> [Ink] {
        let shifts = gaps.map { ($0.first, $0.shift) }
        var index = 0
        var shift = 0
        return Self.inks(lines, path: file.path) { number in
            while index < shifts.count, shifts[index].0 <= number {
                shift = shifts[index].1
                index += 1
            }
            return number - shift
        }
    }

    static func inks(_ lines: [String], path: String, old: (Int) -> Int?) -> [Ink] {
        var inker = Inker(path: path, unit: Ink.unit(of: lines))
        return lines.enumerated().map { index, line in
            inker.ink(line, kind: .context, old: old(index + 1), new: index + 1)
        }
    }
}

// What there is to read, prepared from the first line to the last.
struct Folio: Sendable {
    let leaves: [Leaf]
    let talks: [Talk]
    let reviewers: [Reviewer]
    let warnings: [String]
    let digits: Int
    // Tells whether another version reads the same.
    let edition: Int

    @concurrent static func make(_ content: Manuscript, _ project: Project) async -> Folio {
        // What people wrote is parsed here as well, so a page that runs along never waits for it.
        let home = Markdown.Home(project: project)
        for comment in content.files.flatMap({ $0.comments.values.joined() }) + content.discussion where comment.hasText
        {
            _ = Markdown(comment.body, home)
        }
        let leaves = await withTaskGroup(of: (Int, Leaf).self) { group in
            for (index, file) in content.files.enumerated() {
                group.addTask { (index, Leaf(file)) }
            }
            var leaves = [Leaf?](repeating: nil, count: content.files.count)
            for await (index, leaf) in group { leaves[index] = leaf }
            return leaves.compactMap { $0 }
        }
        return Folio(content, leaves)
    }

    private init(_ content: Manuscript, _ leaves: [Leaf]) {
        warnings = content.warnings
        let said = content.discussion.filter { $0.hasText || $0.verdict != nil }
        talks = Talk.threads(said)
        // What each reviewer came to last. A review that was dismissed no longer counts.
        let reviews = said.filter { $0.verdict != nil }.sorted { $0.date < $1.date }
        reviewers = Dictionary(reviews.map { ($0.author, $0) }) { $1 }.values.sorted { $0.date < $1.date }
            .compactMap { review in
                guard let verdict = review.verdict, verdict != .dismissed else { return nil }
                return Reviewer(name: review.author, avatar: review.avatar, verdict: verdict)
            }
        digits = leaves.map(\.digits).max() ?? 1
        let hasCode = leaves.contains { $0.part == .code }
        self.leaves = leaves.enumerated()
            .sorted { ($0.element.part, $0.offset) < ($1.element.part, $1.offset) }
            .map { _, leaf in
                var leaf = leaf
                // What a tool wrote opens folded, and so do tests that come after code and files without text. A thread
                // that is not settled keeps a file open.
                leaf.isFolded =
                    leaf.talks.allSatisfy(\.isResolved)
                    && (leaf.part >= .generated || (leaf.part == .tests && hasCode) || leaf.isBlank)
                return leaf
            }
        var hasher = Hasher()
        hasher.combine(content.revision)
        hasher.combine(content.warnings)
        hasher.combine(content.discussion)
        for file in content.files {
            hasher.combine(file.file)
            hasher.combine(file.lines.count)
            hasher.combine(file.incomplete)
            for id in file.comments.keys.sorted() { hasher.combine(file.comments[id]) }
        }
        edition = hasher.finalize()
    }
}

private struct Hunk {
    let oldStart, oldCount, start, count: Int
    let scope: String

    init?(_ text: String) {
        guard let match = text.prefixMatch(of: /@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@ ?(.*)/),
            let oldStart = Int(match.1), let start = Int(match.3)
        else { return nil }
        (self.oldStart, self.start) = (oldStart, start)
        oldCount = match.2.flatMap { Int($0) } ?? 1
        count = match.4.flatMap { Int($0) } ?? 1
        scope = match.5.trimmingCharacters(in: .whitespaces)
    }
}

extension LineKind {
    var isCode: Bool { self == .context || self == .addition || self == .deletion }
}

extension PullID {
    // GitHub names a place in a change by a digest of the path.
    func url(path: String, line: Int? = nil, isLeft: Bool = false) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        let place = line.map { "\(isLeft ? "L" : "R")\($0)" } ?? ""
        return URL(string: "\(url.absoluteString)/files#diff-\(digest)\(place)") ?? url
    }
}
