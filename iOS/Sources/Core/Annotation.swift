import Foundation

enum Annotation {
    static func review(
        _ pull: Pull, files: [ChangedFile], comments: [ReviewComment], warnings: [String]
    ) throws -> Review {
        Review(
            pull: pull,
            content: try content(pull.revision, files: files, comments: comments, warnings: warnings))
    }

    static func content(
        _ revision: String, files: [ChangedFile], comments: [ReviewComment] = [], warnings: [String]
    ) throws -> Manuscript {
        try Task.checkCancellation()
        var budget = Budget()
        var patches: [Patch] = []
        // Git paths are byte sequences. Swift String equality conflates NFC and NFD names.
        var paths: [Data: Int] = [:]
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let key = Data(file.path.utf8)
            paths[key] = paths[key] == nil ? index : -1
            patches.append(try Patch(file, budget: &budget))
        }
        // A reused old name or a copy must not steal a comment from the current path.
        var aliases: [Data: Int] = [:]
        for (index, file) in files.enumerated() where file.status == .renamed {
            if let old = file.previousPath.map({ Data($0.utf8) }), paths[old] == nil {
                aliases[old] = aliases[old] == nil ? index : -1
            }
        }
        let order = comments.indices.sorted { comments[$0].date < comments[$1].date }
        var parents: [String: Int] = [:]
        for (index, comment) in comments.enumerated() {
            parents[comment.id] = parents[comment.id] == nil ? index : -1
        }
        var replies: [Int: [Int]] = [:]
        var anchors: [Int: (file: Int, row: Int)] = [:]
        var roots: [Int: [Position: [Int]]] = [:]
        for index in order {
            let note = comments[index]
            guard !note.outdated else { continue }
            if let reply = note.replyTo {
                if let parent = parents[reply], parent >= 0 { replies[parent, default: []].append(index) }
                continue
            }
            guard let path = note.path.map({ Data($0.utf8) }), let file = paths[path] ?? aliases[path], file >= 0 else {
                continue
            }
            guard let number = note.line else {
                anchors[index] = (file, AnnotatedFile.fileHeader)
                continue
            }
            guard number > 0 else { continue }
            let position = Position(left: note.isLeft, number: number)
            roots[file, default: [:]][position, default: []].append(index)
        }

        // Index only requested lines. Context rows have an address on each side.
        for (file, positions) in roots {
            for line in patches[file].lines {
                if line.id.isMultiple(of: 1024) { try Task.checkCancellation() }
                if let old = line.old, let matches = positions[Position(left: true, number: old)] {
                    for index in matches { anchors[index] = (file, line.id) }
                }
                if let new = line.new, let matches = positions[Position(left: false, number: new)] {
                    for index in matches { anchors[index] = (file, line.id) }
                }
            }
        }

        // Route a reply with its root even when it arrived first or has no position of its own.
        var discussion: [ReviewComment] = []
        var visited = Set<Int>()
        for root in order where comments[root].replyTo == nil {
            try Task.checkCancellation()
            var stack = [root]
            while let index = stack.popLast() {
                guard visited.insert(index).inserted else { continue }
                if visited.count.isMultiple(of: 1024) { try Task.checkCancellation() }
                if let anchor = anchors[root] {
                    patches[anchor.file].comments[anchor.row, default: []].append(comments[index])
                } else {
                    discussion.append(comments[index])
                }
                if let children = replies[index] { stack.append(contentsOf: children.reversed()) }
            }
        }
        // Keep orphaned replies and cycles in discussion rather than guessing at an inline address.
        for index in order where !visited.contains(index) { discussion.append(comments[index]) }
        try Task.checkCancellation()
        let annotated = zip(files, patches).map { file, patch in
            AnnotatedFile(file: file, lines: patch.lines, comments: patch.comments, incomplete: patch.incomplete)
        }
        return Manuscript(revision: revision, files: annotated, discussion: discussion, warnings: warnings)
    }

    private struct Position: Hashable {
        let left: Bool
        let number: Int
    }

    // Keep the expanded copy bounded even for a patch made entirely of blank lines.
    private struct Budget {
        var rows = 250_000
        var bytes = 24 * 1024 * 1024
        static let maxLine = 128 * 1024
    }

    private struct Patch {
        var lines: [DiffLine] = []
        var comments: [Int: [ReviewComment]] = [:]
        var incomplete = true
        private var old = 1..<1
        private var new = 1..<1
        private var added = 0
        private var removed = 0

        init(_ file: ChangedFile, budget: inout Budget) throws {
            guard var patch = file.patch, !patch.isEmpty else {
                let metadata = file.status == .renamed || file.status == .copied || file.status == .unchanged
                incomplete = !metadata || file.additions != 0 || file.deletions != 0
                return
            }
            try patch.withUTF8 { bytes in
                var start = 0
                while start < bytes.count {
                    if lines.count.isMultiple(of: 256) { try Task.checkCancellation() }
                    guard budget.rows > 0, budget.bytes > 0 else { return }
                    let span = bytes[start...].prefix(min(Budget.maxLine, budget.bytes) + 1)
                    let end = span.firstIndex(of: 10) ?? bytes.endIndex
                    guard end - start <= Budget.maxLine, end - start <= budget.bytes else { return }
                    let stop = end > start && bytes[end - 1] == 13 ? end - 1 : end
                    let row = bytes[start..<stop]
                    budget.rows -= 1
                    budget.bytes -= end - start
                    guard consume(row) else { return }
                    start = end + 1
                }
                incomplete =
                    lines.isEmpty || !old.isEmpty || !new.isEmpty
                    || added != file.additions || removed != file.deletions
            }
        }

        // The sign is one byte, not one Character: the source may start with a combining mark.
        private mutating func consume(_ row: Slice<UnsafeBufferPointer<UInt8>>) -> Bool {
            guard let sign = row.first else { return false }
            if sign == 64 {
                let text = String(decoding: row, as: UTF8.self)
                let header = row.split(separator: 32, maxSplits: 4).prefix(4).map {
                    String(decoding: $0, as: UTF8.self)
                }
                guard old.isEmpty, new.isEmpty, header.count >= 4, header[0] == "@@", header[3] == "@@",
                    let left = Self.range(header[1], sign: "-"), let right = Self.range(header[2], sign: "+"),
                    left.lowerBound >= old.lowerBound, right.lowerBound >= new.lowerBound,
                    !left.isEmpty || !right.isEmpty
                else { return false }
                (old, new) = (left, right)
                lines.append(DiffLine(id: lines.count, kind: .hunk, text: text, old: nil, new: nil))
                return true
            }
            guard !lines.isEmpty else { return true }
            if sign == 92 {
                let text = String(decoding: row, as: UTF8.self)
                guard text == "\\ No newline at end of file", lines.last?.old != nil || lines.last?.new != nil else {
                    return false
                }
                lines.append(DiffLine(id: lines.count, kind: .notice, text: text, old: nil, new: nil))
                return true
            }
            let kind: LineKind
            switch sign {
            case 32 where !old.isEmpty && !new.isEmpty: kind = .context
            case 43 where !new.isEmpty:
                kind = .addition
                added += 1
            case 45 where !old.isEmpty:
                kind = .deletion
                removed += 1
            default: return false
            }
            let before = kind == .addition ? nil : old.popFirst()
            let after = kind == .deletion ? nil : new.popFirst()
            lines.append(
                DiffLine(
                    id: lines.count, kind: kind, text: String(decoding: row.dropFirst(), as: UTF8.self),
                    old: before, new: after))
            return true
        }

        private static func range(_ value: String, sign: Character) -> Range<Int>? {
            guard value.first == sign else { return nil }
            let fields = value.dropFirst().split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
                let first = fields.first, let start = Int(first),
                let count = fields.count == 2 ? Int(fields[1]) : 1,
                start <= Int.max - max(1, count)
            else { return nil }
            if count == 0 { return (start + 1)..<(start + 1) }
            return start == 0 ? nil : start..<(start + count)
        }
    }
}
