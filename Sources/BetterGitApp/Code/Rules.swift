import Foundation

// How much of what needs no reading folds away. The lines themselves are never changed.
struct Rules: Equatable {
    static let symbol = "book"

    enum Level: Int, CaseIterable {
        // Shown like any other change.
        case show
        // Folded where nothing but the spelling differs. Anything that needs a look stays open under a title.
        case safe
        case all
    }

    var isOn = true
    private var levels: [ReadingGroup.Kind: Level] = [:]

    subscript(_ kind: ReadingGroup.Kind) -> Level {
        get { levels[kind] ?? .safe }
        set { levels[kind] = newValue == .safe ? nil : newValue }
    }

    func names(_ group: ReadingGroup) -> Bool { isOn && self[group.kind] != .show }

    func folds(_ group: ReadingGroup) -> Bool {
        guard isOn else { return false }
        return switch self[group.kind] {
        case .show: false
        case .safe: group.isAutomatic
        case .all: true
        }
    }
}

extension Rules {
    init(isOn: Bool, saved: [String: Int]) {
        self.isOn = isOn
        for kind in ReadingGroup.Kind.all { self[kind] = saved[kind.key].flatMap(Level.init) ?? .safe }
    }

    var saved: [String: Int] {
        Dictionary(uniqueKeysWithValues: levels.map { ($0.key.key, $0.value.rawValue) })
    }
}

extension ReadingGroup.Kind {
    static let all: [ReadingGroup.Kind] = [.imports, .formatting, .blankLines, .relocation]

    var key: String {
        switch self {
        case .imports: "imports"
        case .formatting: "formatting"
        case .blankLines: "blankLines"
        case .relocation: "relocation"
        }
    }

    var title: String {
        switch self {
        case .imports: "Imports"
        case .formatting: "Formatting"
        case .blankLines: "Blank lines"
        case .relocation: "Moved code"
        }
    }

    var symbol: String {
        switch self {
        case .imports: "shippingbox"
        case .formatting: "increase.indent"
        case .blankLines: "arrow.up.and.down.text.horizontal"
        case .relocation: "arrow.up.arrow.down"
        }
    }
}

// What a change asks to be read, and what it does not.
struct Tally: Equatable {
    struct Share: Equatable {
        var lines = 0, folded = 0, places = 0
    }

    var changed = 0, folded = 0
    var shares: [ReadingGroup.Kind: Share] = [:]
    // Files with changes of which none has to be read.
    var spared = 0
    // Whether every file was there to be counted.
    var isComplete = true

    var remaining: Int { changed - folded }
    var isSpared: Bool { changed > 0 && remaining == 0 }

    // What a file amounts to when all of it folds.
    var verdict: String? {
        guard isSpared else { return nil }
        return kinds.count == 1 ? "\(kinds[0].title) only" : "Mechanical only"
    }

    var symbol: String { kinds.count == 1 ? kinds[0].symbol : Rules.symbol }

    private var kinds: [ReadingGroup.Kind] { ReadingGroup.Kind.all.filter { (shares[$0]?.folded ?? 0) > 0 } }

    mutating func add(_ other: Tally) {
        isComplete = isComplete && other.isComplete
        changed += other.changed
        folded += other.folded
        spared += other.spared + (other.isSpared ? 1 : 0)
        shares.merge(other.shares) {
            Share(lines: $0.lines + $1.lines, folded: $0.folded + $1.folded, places: $0.places + $1.places)
        }
    }
}

// The one row that stands between two places worth reading: changes that need no attention, together with the
// unchanged lines around them. Once it is opened it stays as the title of the lines that came out of it.
struct Digest: Equatable {
    let groups: [Int]
    // The first line it stands for, or the first one under it.
    let place: Int
    var folded: [Range<Int>] = []
    var unchanged: [Range<Int>] = []

    var isOpen: Bool { folded.isEmpty }

    func covers(_ line: Int) -> Bool {
        folded.contains { $0.contains(line) } || unchanged.contains { $0.contains(line) }
    }
}

extension [Range<Int>] {
    mutating func extend(to line: Int) {
        if let last, last.upperBound == line {
            self[count - 1] = last.lowerBound..<(line + 1)
        } else {
            append(line..<(line + 1))
        }
    }

    var total: Int { reduce(0) { $0 + $1.count } }
}

extension Diff {
    func changes(in ranges: [Range<Int>]) -> (removed: Int, added: Int) {
        var (removed, added) = (0, 0)
        for range in ranges {
            for line in lines[range] {
                if line.kind == .removed { removed += 1 }
                if line.kind == .added { added += 1 }
            }
        }
        return (removed, added)
    }
}
