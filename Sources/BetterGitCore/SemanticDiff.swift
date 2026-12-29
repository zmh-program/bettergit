import Foundation

package enum SemanticDiff {
    private static let reports = SharedReads<SemanticReport?>(capacity: 1024, bytes: 12 << 20) { report in
        report?.items.reduce(0) {
            let labels = $1.title.utf8.count + $1.group.utf8.count + $1.detail.utf8.count
            let examples = ($1.before?.utf8.count ?? 0) + ($1.after?.utf8.count ?? 0)
            return $0 + 256 + labels + examples + $1.related.count * 128
        } ?? 1
    }
    private static let sources = SharedReads<String>(capacity: 192, bytes: 8 << 20) { $0.utf8.count + 128 }
    private static let trees = SharedReads<[String]>(capacity: 6, bytes: 12 << 20) {
        $0.reduce(0) { $0 + $1.utf8.count + 32 }
    }

    package static func supports(_ change: Change) -> Bool { kind(change) != nil }

    private static func kind(_ change: Change) -> SemanticKind? {
        guard !change.binary, change.kind != .conflicted, change.kind != .typeChanged else { return nil }
        let file = change.path as NSString
        let ext = file.pathExtension.lowercased()
        if file.lastPathComponent == "pnpm-lock.yaml" { return .dependencies }
        if ext == "sql" { return .schema }
        if SemanticStrings.supports(change.path) { return .translations }
        let tags = change.categories
        if tags.contains(.generated) { return nil }
        if tags.contains(.tests) {
            return SemanticScenarios.supports(change.path) ? .tests : nil
        }
        if ["ts", "tsx", "cts", "mts"].contains(ext) { return .api }
        return nil
    }

    @concurrent package static func analyze(_ change: Change, in set: ChangeSet) async throws -> SemanticReport? {
        try Task.checkCancellation()
        guard let kind = kind(change) else { return nil }
        guard !set.working else { return try await read(change, in: set, kind: kind) }
        let key = [set.directory, set.base, set.head, change.oldPath ?? "", change.path, change.kind.rawValue]
            .joined(separator: "\0")
        return try await reports.value(key) { try await read(change, in: set, kind: kind) }
    }

    // A truncated side could turn every declaration after the cutoff into a spurious removal.
    static func text(_ path: String, in set: ChangeSet, side: Side, limit: Int) async throws -> String {
        try Task.checkCancellation()
        @Sendable func decode(_ result: Output) throws -> String {
            guard !result.truncated, !result.data.contains(0),
                let text = String(data: result.data, encoding: .utf8)
            else { throw Unreadable() }
            return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        }
        if set.working && side == .right {
            return try decode(LocalGit.readDisk(set.directory, path: path, limit: limit))
        }
        let sha = side == .left ? set.base : set.head
        let key = [set.directory, sha, path, String(limit)].joined(separator: "\0")
        return try await sources.value(key) {
            try await decode(Command.git(set.directory, ["cat-file", "blob", sha + ":" + path], cap: limit))
        }
    }

    private struct Unreadable: Error {}

    @concurrent private static func read(_ change: Change, in set: ChangeSet, kind: SemanticKind) async throws
        -> SemanticReport?
    {
        let hasOld = change.kind != .added && change.kind != .untracked
        let hasNew = change.kind != .deleted
        let limit = kind == .dependencies ? 8 << 20 : Command.limit
        let oldPath = change.oldPath ?? change.path
        let batch = neighbors(of: change, in: set)
        async let left = hasOld ? source(oldPath, in: set, side: .left, batch: batch, limit: limit) : nil
        async let right = hasNew ? source(change.path, in: set, side: .right, batch: batch, limit: limit) : nil
        let input: SemanticInput
        do {
            input = try await SemanticInput(change.path, before: left, after: right, oldPath: oldPath)
        } catch is Unreadable {
            try Task.checkCancellation()
            return nil
        }
        try Task.checkCancellation()
        guard input.before != input.after || change.oldPath != nil else { return nil }
        let result: SemanticReport?
        switch kind {
        case .schema: result = SemanticSQL.analyze(input)
        case .dependencies: result = SemanticLock.analyze(input)
        case .tests: result = SemanticScenarios.analyze(input)
        case .translations:
            result = SemanticStrings.analyze(try await catalogs(input, in: set))
        case .api:
            guard let prepared = SemanticAPI.prepare(input) else {
                try Task.checkCancellation()
                return nil
            }
            let source = prepared.needsCallers ? try await callers(input, in: set) : input
            result = SemanticAPI.analyze(source, prepared: prepared)
        }
        try Task.checkCancellation()
        guard let result, !result.items.isEmpty else { return nil }
        guard result.items.count > 1000 else { return result }
        return SemanticReport(kind, items: Array(result.items.prefix(1000)), partial: true)
    }

    static func inventory(_ set: ChangeSet, side: Side) async throws -> [String] {
        let sha = set.working || side == .left ? set.base : set.head
        var paths = try await trees.value(set.directory + "\0" + sha) {
            let output = try await Command.git(
                set.directory, ["ls-tree", "--name-only", "-rz", sha], cap: 12 << 20, measurement: true)
            return output.string.split(separator: "\0").map(String.init)
        }
        if set.working && side == .right {
            var current = Set(paths)
            for file in set.changes {
                if file.kind == .renamed, let old = file.oldPath { current.remove(old) }
                if file.kind == .deleted { current.remove(file.path) } else { current.insert(file.path) }
            }
            paths = Array(current)
        }
        return paths
    }

    private static func catalogs(_ input: SemanticInput, in set: ChangeSet) async throws -> SemanticInput {
        if input.path.hasSuffix(".xcstrings") { return input }
        do {
            let paths = try await inventory(set, side: .right)
            let siblings = SemanticStrings.peers(for: input.path, among: paths)
            let batch = try await related(siblings, in: set, side: .right, budget: 8 << 20)
            return input.with(batch.peers, partial: batch.partial)
        } catch {
            try Task.checkCancellation()
            return input.with([], partial: true)
        }
    }

    // Limit simultaneous subprocesses and retained source across large projects.
    static func related(_ paths: [String], in set: ChangeSet, side: Side, budget: Int) async throws
        -> (peers: [SemanticPeer], partial: Bool)
    {
        if !(set.working && side == .right), paths.count > 1 {
            do {
                return try await blobs(paths, in: set, side: side, budget: budget)
            } catch {
                // Older Git without -Z, or an unusual path. Retry with single-blob reads.
                try Task.checkCancellation()
            }
        }
        var selected = [SemanticPeer]()
        var partial = paths.count > 64
        var remaining = budget
        for name in paths.prefix(64) {
            try Task.checkCancellation()
            guard let source = try? await text(name, in: set, side: side, limit: Command.limit) else {
                partial = true
                continue
            }
            remaining -= source.utf8.count
            guard remaining >= 0 else { return (selected, true) }
            selected.append(side == .right ? SemanticPeer(name, after: source) : SemanticPeer(name, before: source))
        }
        try Task.checkCancellation()
        return (selected, partial)
    }
}

extension SemanticInput {
    func with(_ peers: [SemanticPeer], partial: Bool) -> SemanticInput {
        SemanticInput(path, before: before, after: after, oldPath: oldPath, peers: peers, partial: partial)
    }
}
