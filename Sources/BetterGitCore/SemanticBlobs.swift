import Foundation

extension SemanticDiff {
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
