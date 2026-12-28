import BetterGitCore
import Foundation

struct Selection {
    struct Caret: Comparable {
        var line, offset: Int
        static func < (left: Caret, right: Caret) -> Bool { (left.line, left.offset) < (right.line, right.offset) }
    }

    let block: String
    let side: Side?
    let anchor: Range<Caret>
    var head: Range<Caret>

    var span: Range<Caret> { min(anchor.lowerBound, head.lowerBound)..<max(anchor.upperBound, head.upperBound) }

    func range(on line: Int, length: Int) -> Range<Int>? {
        let span = span
        guard !span.isEmpty, line >= span.lowerBound.line, line <= span.upperBound.line else { return nil }
        let start = line == span.lowerBound.line ? min(span.lowerBound.offset, length) : 0
        let end = line == span.upperBound.line ? min(span.upperBound.offset, length) : length
        return start < end || (length == 0 && line < span.upperBound.line) ? start..<max(start, end) : nil
    }

    // Where the chosen lines are, the way editors and agents take it. Lines are counted in the file as it is now,
    // and code that was removed in the file as it was.
    func location(in diff: Diff, path: String) -> String {
        let chosen = diff.lines[span.lowerBound.line...min(span.upperBound.line, diff.lines.count - 1)].filter {
            !(side == .left && $0.kind == .added || side == .right && $0.kind == .removed)
        }
        let isOld = side == .left || chosen.allSatisfy { $0.kind == .removed }
        let numbers = chosen.filter { isOld ? $0.kind != .added : $0.kind != .removed }.map { isOld ? $0.old : $0.new }
        guard let first = numbers.min(), let last = numbers.max() else { return path }
        return first == last ? "\(path):\(first)" : "\(path):\(first)-\(last)"
    }

    // The chosen code ready to hand over: where it is, then the code itself.
    func quote(in diff: Diff, path: String) -> String {
        let kind = (path as NSString).pathExtension
        return "\(location(in: diff, path: path))\n```\(kind)\n\(text(in: diff))\n```"
    }

    func text(in diff: Diff) -> String {
        diff.lines.indices[span.lowerBound.line...min(span.upperBound.line, diff.lines.count - 1)].compactMap { index in
            let line = diff.lines[index]
            if side == .left && line.kind == .added || side == .right && line.kind == .removed { return nil }
            let units = Array(line.text.utf16)
            let start = index == span.lowerBound.line ? min(span.lowerBound.offset, units.count) : 0
            let end = index == span.upperBound.line ? min(span.upperBound.offset, units.count) : units.count
            return String(decoding: units[start..<max(start, end)], as: UTF16.self)
        }.joined(separator: "\n")
    }
}

struct Search: Sendable {
    struct Match: Equatable, Sendable {
        let block: String
        let diff, line: Int
        let range: Range<Int>
    }

    var query = ""
    var results: [Match] = []
    var matches: [Int: [Int: [Range<Int>]]] = [:]
    var current: Int?

    func isCurrent(_ diff: Int, _ line: Int, _ range: Range<Int>) -> Bool {
        guard let current, let match = results[safe: current] else { return false }
        return match.diff == diff && match.line == line && match.range == range
    }

    // Something to look through: the lines of a source, the paragraphs of a document or the words of a page.
    struct Text: Sendable {
        let block: String
        let id: Int
        let lines: [String]
    }

    @concurrent static func run(_ query: String, in files: [(block: String, diff: Diff)]) async -> Search {
        await run(query, in: files.map { Text(block: $0.block, id: $0.diff.id, lines: $0.diff.lines.map(\.text)) })
    }

    @concurrent static func run(_ query: String, in files: [Text]) async -> Search {
        func fold(_ unit: UInt16) -> UInt16 { unit >= 65 && unit <= 90 ? unit | 32 : unit }
        let needle = query.utf16.map(fold)
        var search = Search(query: query)
        guard let first = needle.first else { return search }
        for file in files {
            if Task.isCancelled { return search }
            for (index, line) in file.lines.enumerated() where line.utf8.count >= needle.count {
                let units = line.utf16.map(fold)
                var start = 0
                while start + needle.count <= units.count {
                    if units[start] == first, units[start..<(start + needle.count)].elementsEqual(needle) {
                        let range = start..<(start + needle.count)
                        search.results.append(Match(block: file.block, diff: file.id, line: index, range: range))
                        search.matches[file.id, default: [:]][index, default: []].append(range)
                        start += needle.count
                    } else {
                        start += 1
                    }
                }
            }
            if search.results.count > 10_000 { break }
        }
        return search
    }
}
