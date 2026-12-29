import Foundation

enum SemanticAPI {
    fileprivate struct Difference {
        let old, new: [APIDeclaration]
        let anchor: APIDeclaration
        let side: Side
        var action: SemanticAction { old.isEmpty ? .added : new.isEmpty ? .removed : .changed }
    }

    struct Prepared: Sendable {
        fileprivate let input: SemanticInput
        fileprivate let before, after: APITokens
        fileprivate let differences: [Difference]
        var needsCallers: Bool { differences.contains { !$0.anchor.wildcard } }
    }

    static func prepare(_ input: SemanticInput) -> Prepared? {
        guard let before = APITokens(input.before ?? ""), let after = APITokens(input.after ?? "") else { return nil }
        let oldExports = before.links().filter(\.isExport)
        let newExports = after.links().filter(\.isExport)
        // Without resolving the source module, a named export may already be included in a wildcard.
        let wildcards = Set((oldExports + newExports).filter { $0.local == "*" }.compactMap(\.source))
        let original = before.declarations(oldExports, wildcards: wildcards)
        let updated = after.declarations(newExports, wildcards: wildcards)
        let left = Dictionary(grouping: original, by: \.key)
        let right = Dictionary(grouping: updated, by: \.key)
        var found = Set<String>()
        var result = [Difference]()
        for declaration in original + updated where found.insert(declaration.key).inserted {
            if Task.isCancelled { return nil }
            let old = left[declaration.key] ?? []
            let new = right[declaration.key] ?? []
            // A whole new or deleted type has one entry rather than one per field.
            if declaration.member != nil, left[declaration.symbol] == nil || right[declaration.symbol] == nil {
                continue
            }
            let mismatch = zip(old, new).prefix { $0.signature == $1.signature }.count
            if mismatch == old.count && old.count == new.count { continue }
            let onRight = mismatch < new.count
            result.append(
                Difference(
                    old: old, new: new, anchor: onRight ? new[mismatch] : old[mismatch],
                    side: onRight ? .right : .left))
        }
        guard !result.isEmpty else { return nil }
        return Prepared(input: input, before: before, after: after, differences: result)
    }

    static func analyze(_ input: SemanticInput, prepared: Prepared? = nil) -> SemanticReport? {
        let reusable = prepared?.input.before == input.before && prepared?.input.after == input.after
        guard let parsed = (reusable ? prepared : nil) ?? prepare(input) else { return nil }
        let differences = parsed.differences
        var oldNames = [String: String]()
        var newNames = [String: String]()
        for change in differences where !change.anchor.wildcard {
            if change.anchor.member != nil {
                oldNames[change.anchor.symbol] = change.anchor.local
                newNames[change.anchor.symbol] = change.anchor.local
            }
            if let old = change.old.first { oldNames[old.symbol] = old.local }
            if let new = change.new.first { newNames[new.symbol] = new.local }
        }
        let usages = APIReferences.collect(oldNames, newNames, in: input, before: parsed.before, after: parsed.after)
        guard !Task.isCancelled else { return nil }
        var partial = input.partial || usages.partial
        let items = differences.map { change in
            let entry = change.anchor
            let path = change.side == .right ? input.path : input.oldPath
            let name = entry.symbol == "default" ? entry.local : entry.symbol
            let title = entry.member.map { name + "." + $0 } ?? name
            let related = usages.matches[entry.symbol] ?? []
            var detail = related.isEmpty ? "" : "Possible references to " + name
            if entry.wildcard {
                partial = true
                detail = "Wildcard exports may include other names"
            }
            let required =
                change.action == .added && entry.member != nil && !entry.optional
                && ["Interface", "Type"].contains(entry.kind)
            func display(_ declarations: [APIDeclaration]) -> String? {
                guard !declarations.isEmpty else { return nil }
                let text = declarations.map(\.signature).joined(separator: " · ")
                if text.count <= 512 { return text }
                partial = true
                return String(text.prefix(511)) + "…"
            }
            return SemanticItem(
                title, group: entry.kind, action: change.action,
                level: change.action == .added && !required ? .normal : .attention,
                before: display(change.old), after: display(change.new), detail: detail,
                location: SemanticLocation(path, change.side, entry.line, endLine: entry.endLine),
                related: related)
        }
        return SemanticReport(.api, items: items, partial: partial)
    }
}

private struct APIDeclaration {
    let symbol, local, kind: String
    let member: String?
    let signature: String
    let line, endLine: Int
    let optional: Bool
    var wildcard = false
    var key: String { member.map { symbol + "." + $0 } ?? symbol }
}

extension APITokens {
    // A const initialized with a primitive exposes that literal type. Avoid guessing for expressions.
    private func literalEnd(_ start: Int) -> Int? {
        var i = start
        let value = self[i]
        if ["true", "false", "null"].contains(value) || value.hasPrefix("\"") || value.hasPrefix("'")
            || (value.hasPrefix("`") && !value.contains("${"))
        {
            i += 1
        } else {
            if value == "-" { i += 1 }
            guard self[i].first?.isNumber == true else { return nil }
            i += 1
            if self[i] == "." && self[i + 1].first?.isNumber == true { i += 2 }
        }
        if self[i] == "as" && self[i + 1] == "const" { i += 2 }
        return ["", ";", ","].contains(self[i]) || (name(i) && line(i) > line(i - 1) && self[i] != "as") ? i : nil
    }

    fileprivate func declarations(_ exports: [APILink], wildcards: Set<String>) -> [APIDeclaration] {
        var entries = [APIDeclaration]()
        let names = Dictionary(grouping: exports.filter { $0.source == nil }, by: \.original)
        var i = 0
        while i < count {
            let start = i
            let exported = self[i] == "export"
            if exported { i += 1 }
            let isDefault = exported && self[i] == "default"
            if isDefault { i += 1 }
            while ["declare", "abstract", "async"].contains(self[i]) { i += 1 }
            if isDefault && (self[i] == "(" || self[i] == "<" || self[i + 1] == "=>") {
                i = afterGenerics(i)
                i = next(i)
                if self[i] == ":" { i = boundary(i, count, stop: ["=>"]) }
                if self[i] == "=>" {
                    entries.append(
                        APIDeclaration(
                            symbol: "default", local: "default", kind: "Function", member: nil,
                            signature: signature(start, i), line: line(start), endLine: line(i - 1), optional: false))
                }
                continue
            }
            let kind = self[i]
            guard ["function", "const", "let", "var", "class", "interface", "type", "enum"].contains(kind) else {
                i = next(i)
                continue
            }
            i += 1
            if self[i] == "*" { i += 1 }
            let local = name(i) ? self[i] : "default"
            if name(i) { i += 1 }
            var bindings = names[local]?.map(\.local) ?? []
            if exported { bindings.append(isDefault ? "default" : local) }
            guard !bindings.isEmpty, local != "default" || isDefault else { continue }

            func add(_ group: String, _ first: Int, _ end: Int, member: String? = nil, optional: Bool = false) {
                guard first < end else { return }
                let suffix = member == nil && group != "Function" && self[end] == "{" ? " { … }" : ""
                let text = signature(first, end) + suffix
                for binding in bindings {
                    entries.append(
                        APIDeclaration(
                            symbol: binding, local: local, kind: group, member: member,
                            signature: text, line: line(first), endLine: line(end - 1), optional: optional))
                }
            }
            i = afterGenerics(i)
            switch kind {
            case "interface", "class", "enum", "type":
                if kind == "type" {
                    guard self[i] == "=" else { continue }
                    i += 1
                    if self[i] != "{" || ["|", "&", "["].contains(self[next(i)]) {
                        i = boundary(i, count)
                        add("Type", start, i)
                        continue
                    }
                } else {
                    while i < count && self[i] != "{" && self[i] != ";" {
                        i = self[i] == "<" ? max(i + 1, afterGenerics(i)) : next(i)
                    }
                    guard self[i] == "{" else { continue }
                }
                let group = kind.capitalized
                add(group, start, i)
                let close = next(i) - 1
                i += 1
                while i < close {
                    let first = i
                    if self[i] == ";" || self[i] == "," {
                        i += 1
                        continue
                    }
                    while ["public", "private", "protected", "abstract", "static", "readonly", "async", "get", "set"]
                        .contains(self[i]), !["(", "<", ":", "?", "="].contains(self[i + 1])
                    { i += 1 }
                    let key = self[i]
                    let visible = self[first] != "private" && key != "#"
                    let optional = self[i + 1] == "?"
                    let end = boundary(i, close, stop: kind == "class" ? ["="] : [])
                    if visible && end > i {
                        let member = key == "(" || key == "<" ? "call" : key == "[" ? "index" : key
                        add(group, first, end, member: member, optional: optional)
                    }
                    i = max(first + 1, end)
                    if self[i] == "=" { i = boundary(i + 1, close) }
                    if self[i] == "{" { i = next(i) }
                }
                i = close + 1
            case "function":
                guard self[i] == "(" else { continue }
                i = next(i)
                if self[i] == ":" { i = boundary(i, count) }
                add("Function", start, i)
            default:
                if self[i] == ":" {
                    i = boundary(i, count, stop: ["="])
                    add("Value", start, i)
                } else if self[i] == "=" {
                    i += 1
                    if kind == "const", let end = literalEnd(i) {
                        add("Constant", start, end)
                        i = end
                        continue
                    }
                    if self[i] == "async" { i += 1 }
                    let isFunction = self[i] == "function"
                    if isFunction {
                        i += 1
                        if name(i) { i += 1 }
                    }
                    i = afterGenerics(i)
                    if self[i] == "(" {
                        i = next(i)
                    } else if name(i) && self[i + 1] == "=>" {
                        i += 1
                    } else {
                        continue
                    }
                    if self[i] == ":" { i = boundary(i, count, stop: ["=>"]) }
                    if isFunction || self[i] == "=>" { add("Function", start, i) }
                }
            }
        }
        for link in exports {
            let wildcard = link.source.map(wildcards.contains) == true
            let alias = link.local == link.original ? link.local : link.original + " as " + link.local
            let binding = link.original == "*" ? alias : "{ " + alias + " }"
            let prefix = link.typeOnly ? "export type " : "export "
            let origin = link.source.map { " from \"" + $0 + "\"" } ?? ""
            let symbol = wildcard ? "Exports" + origin : link.local
            entries.append(
                APIDeclaration(
                    symbol: symbol, local: link.original, kind: "Export", member: nil,
                    signature: prefix + binding + origin, line: line(link.index), endLine: line(link.index),
                    optional: false, wildcard: wildcard))
        }
        return entries
    }
}
