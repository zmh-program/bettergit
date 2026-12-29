import Foundation

// Resolve explicit local package entry points without evaluating a manifest or loading node_modules.
struct SemanticModules: Sendable {
    private(set) var targets = [String: String]()
    private(set) var partial = false
    private var ambiguous = Set<String>()

    private static let cache = SharedReads<SemanticModules>(capacity: 8)

    static func read(_ set: ChangeSet, side: Side) async throws -> Self {
        if set.working && side == .right { return try await load(set, side: side) }
        let sha = side == .left ? set.base : set.head
        return try await cache.value(set.directory + "\0" + sha) { try await load(set, side: side) }
    }

    @concurrent private static func load(_ set: ChangeSet, side: Side) async throws -> Self {
        let inventory = try await SemanticDiff.inventory(set, side: side)
        let manifests = inventory.filter {
            ($0 == "package.json" || $0.hasSuffix("/package.json")) && !Category.matching($0).contains(.generated)
        }.sorted()
        let batch = try await SemanticDiff.related(manifests, in: set, side: side, budget: 1 << 20)
        var result = Self()
        result.partial = batch.partial
        for peer in batch.peers {
            try Task.checkCancellation()
            guard let source = peer.after ?? peer.before,
                let manifest = try? JSONSerialization.jsonObject(with: Data(source.utf8)) as? [String: Any],
                let name = manifest["name"] as? String, !name.isEmpty, !name.hasPrefix(".")
            else { continue }
            let directory = String(peer.path.dropLast("package.json".count))
            if let fields = manifest["exports"] as? [String: Any], fields.keys.contains(where: { $0.hasPrefix(".") }) {
                for (key, value) in fields where key == "." || key.hasPrefix("./") {
                    guard !key.contains("*") else { continue }
                    result.add(name + key.dropFirst(), in: directory, value: value)
                }
            } else if let entry = manifest["exports"] ?? manifest["source"] ?? manifest["module"] ?? manifest["main"] {
                result.add(name, in: directory, value: entry)
            } else if inventory.contains(directory + "index.ts") {
                result.add(name, in: directory, value: "./index.ts")
            }
        }
        return result
    }

    private mutating func add(_ specifier: String, in directory: String, value: Any) {
        guard !ambiguous.contains(specifier) else { return }
        let options = value as? [String: Any]
        guard let path = value as? String ?? options?["import"] as? String ?? options?["default"] as? String,
            !path.hasPrefix("/"), !path.contains("*"), !path.split(separator: "/").contains("..")
        else { return }
        let target = APITokens.module(directory + (path.hasPrefix("./") ? String(path.dropFirst(2)) : path))
        if let prior = targets[specifier], prior != target {
            targets.removeValue(forKey: specifier)
            ambiguous.insert(specifier)
            partial = true
        } else {
            targets[specifier] = target
        }
    }
}
