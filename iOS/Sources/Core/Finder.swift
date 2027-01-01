import Foundation

// Finds a file by any letters of its path in their order, as an editor does.
struct Finder: Sendable {
    private struct Entry: Sendable {
        let path: [UInt8]
        // Where a word begins, also in the middle of a name as in ReaderModel.
        let starts: [Bool]
        let name: Int
    }

    private let files: [Tree.File]
    private let entries: [Entry]

    init(_ files: [Tree.File]) {
        self.files = files
        entries = files.map { file in
            let bytes = Array(file.path.utf8)
            var starts = [Bool](repeating: false, count: bytes.count)
            for index in bytes.indices {
                let (byte, last) = (bytes[index], index > 0 ? bytes[index - 1] : UInt8(ascii: "/"))
                starts[index] = Self.isMark(last) || (Self.isUpper(byte) && !Self.isUpper(last))
            }
            return Entry(
                path: bytes.map(Self.lowered), starts: starts,
                name: (bytes.lastIndex(of: UInt8(ascii: "/")) ?? -1) + 1)
        }
    }

    private static func isUpper(_ byte: UInt8) -> Bool { (65...90).contains(byte) }
    private static func lowered(_ byte: UInt8) -> UInt8 { isUpper(byte) ? byte + 32 : byte }
    private static func isMark(_ byte: UInt8) -> Bool { "/-_. +@()[]".utf8.contains(byte) }

    @concurrent func find(_ text: String, limit: Int = 50) async -> [Tree.File] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
        guard !words.isEmpty else { return [] }
        var found: [(score: Int, index: Int)] = []
        for (index, entry) in entries.enumerated() {
            if index.isMultiple(of: 4096), Task.isCancelled { return [] }
            var total = 0
            for word in words {
                guard let score = Self.score(word, entry) else {
                    total = -1
                    break
                }
                total += score
            }
            // Of two that fit as well, the shorter one is meant.
            if total >= 0 { found.append((total * 1_000 - entry.path.count, index)) }
        }
        found.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        return found.prefix(limit).map { files[$0.index] }
    }

    private static func score(_ word: [UInt8], _ entry: Entry) -> Int? {
        let name = entry.path[entry.name...]
        if name.starts(with: word) {
            // The whole name, with or without what stands after its dot.
            let rest = name.dropFirst(word.count)
            return rest.isEmpty ? 1_000 : rest.first == UInt8(ascii: ".") ? 950 : 800
        }
        if let place = find(word, in: name) { return entry.starts[place] ? 700 : 600 }
        if let score = letters(word, entry, from: entry.name, strays: max(word.count / 2, 2)) { return 300 + score }
        if let place = find(word, in: entry.path[...]) { return entry.starts[place] ? 280 : 240 }
        // A long path has the letters of almost any word somewhere.
        return letters(word, entry, from: 0, strays: word.count / 4)
    }

    private static func find(_ word: [UInt8], in text: ArraySlice<UInt8>) -> Int? {
        guard let first = word.first, text.count >= word.count else { return nil }
        var start = text.startIndex
        let end = text.endIndex - word.count
        while start <= end {
            if text[start] == first, text[start..<(start + word.count)].elementsEqual(word) { return start }
            start += 1
        }
        return nil
    }

    // Each letter goes to the next beginning of a word that has it, and only then to the next place at all. Just a few of
    // them may stray like that.
    private static func letters(_ word: [UInt8], _ entry: Entry, from start: Int, strays: Int) -> Int? {
        var (place, score, strays) = (start, 0, strays)
        for (index, letter) in word.enumerated() {
            var next: Int?
            if place < entry.path.count, index > 0, entry.path[place] == letter {
                next = place
                score += 3
            } else {
                next = (place..<entry.path.count).first { entry.path[$0] == letter && entry.starts[$0] }
                // The letters behind it have to find a place as well.
                if let found = next, !isThere(word[(index + 1)...], in: entry.path, after: found) { next = nil }
                if next != nil { score += 4 }
            }
            if next == nil {
                strays -= 1
                next = strays < 0 ? nil : (place..<entry.path.count).first { entry.path[$0] == letter }
            }
            guard let next else { return nil }
            place = next + 1
        }
        return min(score * 100 / (word.count * 4), 200)
    }

    private static func isThere(_ letters: ArraySlice<UInt8>, in path: [UInt8], after place: Int) -> Bool {
        var next = place + 1
        for letter in letters {
            while next < path.count, path[next] != letter { next += 1 }
            guard next < path.count else { return false }
            next += 1
        }
        return true
    }
}
