import Foundation

struct APILink {
    let source: String?
    let original, local: String
    let index: Int
    let isExport: Bool
    let typeOnly: Bool
}

extension APITokens {
    static func module(_ path: String) -> String {
        var value = path as NSString
        if ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs"].contains(value.pathExtension) {
            value = value.deletingPathExtension as NSString
            if value.pathExtension == "d" { value = value.deletingPathExtension as NSString }
        }
        return value.lastPathComponent == "index" && value.pathComponents.count > 1
            ? value.deletingLastPathComponent : String(value)
    }

    func links() -> [APILink] {
        var result = [APILink]()
        var i = 0
        while i < count {
            let exporting = self[i] == "export"
            guard exporting || self[i] == "import" else {
                i = next(i)
                continue
            }
            i += 1
            let typeOnly = self[i] == "type" && ["{", "*"].contains(self[i + 1])
            if typeOnly { i += 1 }
            var names = [(String, String, Int, Bool)]()
            if exporting && self[i] == "default" && name(i + 1) && [";", ""].contains(self[i + 2]) {
                names.append((self[i + 1], "default", i + 1, false))
                i += 2
            } else if !exporting && name(i) {
                let typeImport = self[i] == "type" && name(i + 1)
                if typeImport { i += 1 }
                names.append(("default", self[i], i, typeImport))
                i += 1
                if self[i] == "," { i += 1 }
            }
            if self[i] == "*" {
                let index = i
                i += 1
                if self[i] == "as", name(i + 1) { i += 2 }
                names.append(("*", self[i - 1], index, typeOnly))
            } else if self[i] == "{" {
                let close = next(i) - 1
                i += 1
                while i < close {
                    let inline = self[i] == "type" && name(i + 1) && self[i + 1] != "as"
                    if inline { i += 1 }
                    if name(i) {
                        let index = i
                        if self[i + 1] == "as", name(i + 2) { i += 2 }
                        names.append((self[index], self[i], index, typeOnly || inline))
                    }
                    i += 1
                }
                i = close + 1
            }
            var source: String?
            if self[i] == "from", self[i + 1].hasPrefix("\"") {
                source = String(self[i + 1].dropFirst().dropLast())
                i += 2
            }
            if source != nil || exporting {
                for (original, local, index, typed) in names {
                    result.append(
                        APILink(
                            source: source, original: original, local: local, index: index, isExport: exporting,
                            typeOnly: typed))
                }
            }
        }
        return result
    }
}

struct APIReferences {
    var matches: [String: [SemanticLocation]] = [:]
    var partial = false

    private struct File {
        let path: String
        let source: APITokens
        let links: [APILink]

        func resolve(_ specifier: String?, in modules: [String: String]) -> String? {
            guard let specifier else { return nil }
            return APIReferences.resolve(specifier, from: path) ?? modules[specifier]
        }
    }

    // Do not match unrelated modules just because they export a symbol with the same name.
    static func resolve(_ specifier: String, from path: String) -> String? {
        var parts = path.split(separator: "/").dropLast().map(String.init)
        var components = specifier.split(separator: "/")[...]
        if components.first == "@" || components.first == "~" {
            guard let root = parts.lastIndex(of: "src") else { return nil }
            parts.removeSubrange((root + 1)...)
            components = components.dropFirst()
        } else if components.first != "." && components.first != ".." {
            return nil
        }
        for component in components {
            if component == ".." {
                guard parts.popLast() != nil else { return nil }
            } else if component != "." {
                parts.append(String(component))
            }
        }
        return APITokens.module(parts.joined(separator: "/"))
    }

    static func collect(
        _ oldNames: [String: String], _ newNames: [String: String], in input: SemanticInput,
        before: APITokens, after: APITokens
    ) -> APIReferences {
        var result = APIReferences()
        let symbols = Set(oldNames.keys).union(newNames.keys)
        for side in [Side.right, .left] {
            let movedOrDeleted = input.after == nil || input.path != input.oldPath
            if side == .left && !movedOrDeleted && !input.peers.contains(where: { $0.after == nil && $0.before != nil })
            {
                break
            }
            let remaining = symbols.subtracting(result.matches.keys)
            guard !remaining.isEmpty else { break }
            let path = side == .right ? input.path : input.oldPath
            let modules = side == .right ? input.modules : input.oldModules
            let module = APITokens.module(path)
            var files = [File]()
            var bytes = 0
            for peer in input.peers where peer.path != path {
                guard !Task.isCancelled else { return result }
                guard let text = side == .right ? peer.after : peer.before else { continue }
                bytes += text.utf8.count
                if bytes > 4_194_304 {
                    result.partial = true
                    break
                }
                guard text.contains("import") || text.contains("export") else { continue }
                guard let source = APITokens(text) else {
                    result.partial = true
                    continue
                }
                let links = source.links()
                if !links.isEmpty { files.append(File(path: peer.path, source: source, links: links)) }
            }

            // Propagate names through re-export chains, including barrels encountered out of order.
            var exposed = [module: Dictionary(uniqueKeysWithValues: remaining.map { ($0, $0) })]
            for depth in 0..<8 {
                var changed = false
                for file in files {
                    let target = APITokens.module(file.path)
                    for link in file.links where link.isExport {
                        guard let origin = file.resolve(link.source, in: modules), let names = exposed[origin] else {
                            continue
                        }
                        for (name, symbol) in names {
                            let star = link.original == "*" && link.local == "*" && name != "default"
                            guard star || name == link.original else { continue }
                            let alias = star ? name : link.local
                            if exposed[target]?[alias] == nil {
                                exposed[target, default: [:]][alias] = symbol
                                changed = true
                            }
                        }
                    }
                }
                if !changed { break }
                if depth == 7 { result.partial = true }
            }

            var imports = [String: [SemanticLocation]]()
            for file in files {
                guard !Task.isCancelled else { return result }
                var locals = [String: String]()
                var namespaces = [String: [String: String]]()
                for link in file.links {
                    guard let origin = file.resolve(link.source, in: modules), let names = exposed[origin] else {
                        continue
                    }
                    if link.original == "*" {
                        if !link.isExport { namespaces[link.local] = names }
                    } else if let symbol = names[link.original] {
                        let location = SemanticLocation(file.path, side, file.source.line(link.index))
                        imports[symbol, default: []].append(location)
                        if !link.isExport { locals[link.local] = symbol }
                    }
                }
                if locals.isEmpty && namespaces.isEmpty { continue }
                result.scan(file.source, file.path, side, locals: locals, namespaces: namespaces)
            }
            if side == .right || movedOrDeleted {
                let source = side == .right ? after : before
                let names = side == .right ? newNames : oldNames
                var locals = [String: String]()
                for symbol in remaining.sorted() {
                    if let local = names[symbol], local != "default" { locals[local] = symbol }
                }
                result.scan(source, path, side, locals: locals, namespaces: [:])
            }
            for (name, locations) in imports where result.matches[name] == nil {
                result.matches[name] = Array(locations.prefix(24))
                if locations.count > 24 { result.partial = true }
            }
        }
        return result
    }

    private mutating func scan(
        _ source: APITokens, _ path: String, _ side: Side, locals: [String: String],
        namespaces: [String: [String: String]]
    ) {
        var i = 0
        var shadowedUntil = [String: Int]()
        // Block bindings hide imports even at a use preceding the declaration.
        var blocks = [Int]()
        var hidden = [Int: [String]]()
        for j in 0..<source.count {
            let key = source[j]
            if key == "{" {
                blocks.append(j)
            } else if key == "}" {
                _ = blocks.popLast()
            } else if let block = blocks.last, locals[key] != nil || namespaces[key] != nil,
                ["const", "let", "function", "class", "var"].contains(source[j - 1])
            {
                hidden[block, default: []].append(key)
            }
        }
        while i < source.count {
            let atom = source[i]
            if let keys = hidden[i] {
                for key in keys { shadowedUntil[key] = max(shadowedUntil[key] ?? 0, source.next(i)) }
            }
            // Parameters can hide an import locally, including in an inline callback.
            if atom == "(" && !["if", "for", "while", "switch", "with"].contains(source[i - 1]) {
                let end = source.next(i)
                let arrow = source[end] == "=>"
                if arrow || source[end] == "{" {
                    let body = arrow ? end + 1 : end
                    var j = i + 1
                    while j < end - 1 {
                        let key = source[j]
                        if ["(", ",", "..."].contains(source[j - 1]), locals[key] != nil || namespaces[key] != nil {
                            let until =
                                source[body] == "{"
                                ? source.next(body) : source.boundary(body, source.count, stop: [")", "]", "}"])
                            shadowedUntil[key] = max(shadowedUntil[key] ?? 0, until)
                        }
                        j = source.next(j)
                    }
                }
            }
            if atom == "import" && !["(", "."].contains(source[i + 1]) {
                i += 1
                while i < source.count && source[i] != ";" && !source[i].hasPrefix("\"") {
                    i = source.next(i)
                }
            } else if atom == "export" && ["{", "*"].contains(source[i + 1]) {
                i = source.next(i + 1) - 1
            } else if atom == "export" && source[i + 1] == "type" && source[i + 2] == "{" {
                i = source.next(i + 2) - 1
            } else if ![
                ".", "as", "interface", "function", "type", "const", "let", "class", "enum", "var",
            ].contains(source[i - 1]), source[i + 1] != ":", i >= shadowedUntil[atom] ?? 0 {
                let namespace = source[i + 1] == "." ? namespaces[atom]?[source[i + 2]] : nil
                if let symbol = locals[atom] ?? namespace {
                    let location = SemanticLocation(path, side, source.line(i))
                    if matches[symbol]?.last != location {
                        if (matches[symbol]?.count ?? 0) < 24 {
                            matches[symbol, default: []].append(location)
                        } else {
                            partial = true
                        }
                    }
                }
            }
            i += 1
        }
    }
}
