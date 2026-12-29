import Foundation

// This is a candidate index, not evidence of a caller. The parser rechecks imports,
// re-exports and symbol bindings in the matching blobs before presenting a location.
private struct ImportIndex: Sendable {
    private var paths = [String: Set<String>]()
    private var external = [String: Set<String>]()
    private(set) var modules = [String: String]()
    private var incomplete = false
    private var cost = 0
    private static let extensions = ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs"]
    private static let cache = SharedReads<ImportIndex>(capacity: 4, bytes: 16 << 20) { $0.cost }

    private mutating func include(_ path: String, specifier: String) {
        guard !specifier.isEmpty else { return }
        if let module = APIReferences.resolve(specifier, from: path) {
            if paths[module, default: []].insert(path).inserted {
                cost += 128 + module.utf8.count + path.utf8.count
            }
        } else if external[specifier, default: []].insert(path).inserted {
            cost += 128 + specifier.utf8.count + path.utf8.count
        }
    }

    static func load(_ set: ChangeSet, side: Side) async throws -> Self {
        let working = side == .right && set.working
        let sha = side == .left || working ? set.base : set.head
        async let entries = try? SemanticModules.read(set, side: side)
        var index = try await cache.value(set.directory + "\0" + sha) {
            try await scan(set.directory, sha)
        }
        if working {
            // Untracked files and edits may import a new symbol even when the index has no matching path.
            var budget = 8 << 20
            for file in set.changes where !file.binary && file.kind != .deleted {
                try Task.checkCancellation()
                guard extensions.contains((file.path as NSString).pathExtension.lowercased()) else { continue }
                guard budget > 0, index.cost < 16 << 20 else {
                    index.incomplete = true
                    break
                }
                guard let text = try? await SemanticDiff.text(file.path, in: set, side: .right, limit: 1 << 20),
                    let tokens = APITokens(text)
                else {
                    index.incomplete = true
                    continue
                }
                budget -= text.utf8.count + 4096
                for link in tokens.links() {
                    if let specifier = link.source { index.include(file.path, specifier: specifier) }
                }
            }
        }
        if let entries = await entries {
            index.modules = entries.targets
            index.incomplete = index.incomplete || entries.partial
            for (specifier, module) in entries.targets {
                if let consumers = index.external[specifier] { index.paths[module, default: []].formUnion(consumers) }
            }
        } else {
            try Task.checkCancellation()
            index.incomplete = true
        }
        return index
    }

    @concurrent private static func scan(_ directory: String, _ revision: String) async throws -> Self {
        // Only constant globs go through pathspec expansion. Never ask grep to inspect
        // the checkout or invoke project text conversion commands.
        let args =
            [
                "--no-literal-pathspecs", "grep", "--no-textconv", "--threads=2", "--no-color",
                "--no-line-number", "--no-column", "-IzF", "-e", "./", "-e", "@", "-e", "~/", "-e", "from",
                revision, "--",
            ] + extensions.map { "*." + $0 }
        let result = try await Command.run(
            "/usr/bin/git", ["-C", directory] + Command.gitOptions + args, cap: 8 << 20,
            measurement: true, allowNoMatches: true)
        var index = Self()
        index.incomplete = result.truncated
        var rest = result.data[...]
        let prefix = Data((revision + ":").utf8)
        while !rest.isEmpty {
            try Task.checkCancellation()
            guard index.cost < 16 << 20, rest.starts(with: prefix),
                let split = rest.firstIndex(of: 0), let end = rest[(split + 1)...].firstIndex(of: 10)
            else {
                index.incomplete = true
                break
            }
            let name = String(decoding: rest[(rest.startIndex + prefix.count)..<split], as: UTF8.self)
            var line = rest[(split + 1)..<end]
            rest = rest[(end + 1)...]
            while let start = line.firstIndex(where: { $0 == 34 || $0 == 39 }) {
                let quote = line[start]
                line = line[(start + 1)...]
                guard let close = line.firstIndex(of: quote) else { break }
                if close - line.startIndex <= 1024 {
                    index.include(name, specifier: String(decoding: line[..<close], as: UTF8.self))
                }
                line = line[(close + 1)...]
            }
        }
        return index
    }

    func candidates(for path: String, in set: ChangeSet, side: Side) async throws -> SemanticInputPeers {
        var seen: Set<String> = [path]
        var pending: Set<String> = [APITokens.module(path)]
        var output = SemanticInputPeers(partial: incomplete)
        var budget = 4 << 20
        for _ in 0..<8 {
            try Task.checkCancellation()
            let names = pending.reduce(into: Set<String>()) { $0.formUnion(paths[$1] ?? []) }.subtracting(seen)
            if names.isEmpty { return output }
            let batch = try await SemanticDiff.related(names.sorted(), in: set, side: side, budget: budget)
            output.partial = output.partial || batch.partial
            output.peers.append(contentsOf: batch.peers)
            seen.formUnion(names)
            let imported = pending
            pending.removeAll()
            for peer in batch.peers {
                guard let text = peer.after ?? peer.before else { continue }
                budget -= text.utf8.count
                if text.contains("export"), let tokens = APITokens(text),
                    tokens.links().contains(where: { link in
                        guard link.isExport, let origin = link.source,
                            let resolved = APIReferences.resolve(origin, from: peer.path) ?? modules[origin]
                        else { return false }
                        return imported.contains(resolved)
                    })
                {
                    pending.insert(APITokens.module(peer.path))
                }
            }
            if pending.isEmpty { return output }
        }
        output.partial = true
        return output
    }
}

private struct SemanticInputPeers {
    var peers: [SemanticPeer] = []
    var partial: Bool
}

extension SemanticDiff {
    static func callers(_ input: SemanticInput, in set: ChangeSet) async throws -> SemanticInput {
        do {
            let index = try await ImportIndex.load(set, side: .right)
            var found = try await index.candidates(for: input.path, in: set, side: .right)
            var priorModules = [String: String]()
            // Old locations are meaningful for a deleted or moved module; ordinary
            // signature changes should not point reviewers to already-fixed calls.
            if input.after == nil || input.path != input.oldPath {
                let old = try await ImportIndex.load(set, side: .left)
                priorModules = old.modules
                let prior = try await old.candidates(for: input.oldPath, in: set, side: .left)
                found.peers += prior.peers
                found.partial = found.partial || prior.partial
            }
            var enriched = input.with(found.peers, partial: found.partial)
            enriched.modules = index.modules
            enriched.oldModules = priorModules
            return enriched
        } catch {
            try Task.checkCancellation()
            return input.with([], partial: true)
        }
    }
}
