import Foundation

extension SemanticDiff {
    private static let pages = SharedReads<[String: String]>(capacity: 64, bytes: 8 << 20) {
        $0.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count + 128 }
    }

    // A page of nearby paths shares one small cat-file request per revision. Never
    // speculate on a mutable checkout, large lockfile or unusually long change list.
    static func neighbors(of change: Change, in set: ChangeSet) -> ArraySlice<Change> {
        guard !set.working, (16...5000).contains(set.changes.count),
            !change.categories.contains(.lockfiles), let i = set.changes.firstIndex(of: change)
        else { return [] }
        let start = i - i % 12
        return set.changes[start..<min(start + 12, set.changes.count)]
    }

    static func source(
        _ path: String, in set: ChangeSet, side: Side, batch: ArraySlice<Change>, limit: Int
    ) async throws -> String {
        let names = batch.compactMap { file -> String? in
            guard supports(file), !file.categories.contains(.lockfiles) else { return nil }
            switch side {
            case .left: return file.kind == .added || file.kind == .untracked ? nil : file.oldPath ?? file.path
            case .right: return file.kind == .deleted ? nil : file.path
            }
        }
        if names.count > 1 {
            let revision = side == .left ? set.base : set.head
            let key = ([set.directory, revision] + names).joined(separator: "\0")
            let values = try? await pages.value(key) {
                let batch = try await blobs(names, in: set, side: side, budget: 1 << 20)
                var sources = [String: String]()
                for file in batch.peers { sources[file.path] = file.after ?? file.before }
                return sources
            }
            try Task.checkCancellation()
            if let text = values?[path] { return text }
        }
        return try await text(path, in: set, side: side, limit: limit)
    }

    // Batch only pinned blobs. A missing or binary peer is never an empty document.
    static func blobs(_ paths: [String], in set: ChangeSet, side: Side, budget: Int) async throws
        -> (peers: [SemanticPeer], partial: Bool)
    {
        let revision = side == .left ? set.base : set.head
        let names = paths.prefix(64)
        var selected = [SemanticPeer]()
        var partial = names.count != paths.count
        var remaining = budget
        var offset = 0
        while offset < names.count {
            try Task.checkCancellation()
            let start = offset
            var request = Data()
            while offset < names.count {
                let line = revision + ":" + names[offset] + "\0"
                if request.count + line.utf8.count > 4096 { break }
                request.append(contentsOf: line.utf8)
                offset += 1
            }
            guard start != offset else { throw ReaderError("Path too long to batch.") }
            let arguments =
                ["-C", set.directory] + Command.gitOptions + ["cat-file", "-Z", "--batch=%(objecttype) %(objectsize)"]
            let result = try await Command.run(
                "/usr/bin/git", arguments, cap: remaining + 65536, measurement: true, input: request)
            var bytes = result.data[...]
            for path in names[start..<offset] {
                try Task.checkCancellation()
                guard let end = bytes.firstIndex(of: 0) else { return (selected, true) }
                let header = String(decoding: bytes[..<end], as: UTF8.self)
                bytes = bytes[(end + 1)...]
                if header.hasSuffix(" missing") || header.hasSuffix(" ambiguous") {
                    partial = true
                    continue
                }
                guard header.hasPrefix("blob "), let count = Int(header.dropFirst(5)),
                    count >= 0, count <= remaining, bytes.count > count, bytes[bytes.startIndex + count] == 0
                else { return (selected, true) }
                let content = bytes.prefix(count)
                bytes = bytes.dropFirst(count + 1)
                remaining -= count
                guard count <= Command.limit, !content.contains(0),
                    var text = String(data: content, encoding: .utf8)
                else {
                    partial = true
                    continue
                }
                if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
                selected.append(side == .right ? SemanticPeer(path, after: text) : SemanticPeer(path, before: text))
            }
        }
        return (selected, partial)
    }
}
