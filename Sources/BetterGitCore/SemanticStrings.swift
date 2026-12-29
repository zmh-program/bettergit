import Foundation

enum SemanticStrings {
    static func supports(_ path: String) -> Bool { File(path) != nil }

    static func peers(for path: String, among paths: [String]) -> [String] {
        guard let file = File(path), let family = file.family else { return [] }
        return paths.filter {
            $0 != path && $0.hasPrefix(family.prefix) && $0.hasSuffix(family.suffix) && File($0)?.family == family
        }.sorted()
    }

    static func analyze(_ input: SemanticInput) -> SemanticReport? {
        guard !Task.isCancelled, let file = File(input.path),
            let old = (File(input.oldPath) ?? file).read(input.before), let new = file.read(input.after)
        else { return nil }
        let isNewLocale = input.before == nil && input.after != nil && file.family != nil
        var changes: [String: [String]] = [:]
        for key in Set(old.entries.keys).union(new.entries.keys) {
            guard !Task.isCancelled else { return nil }
            let lhs = old.entries[key] ?? [:]
            let rhs = new.entries[key] ?? [:]
            let changed = Set(lhs.keys).union(rhs.keys).filter {
                lhs[$0]?.text != rhs[$0]?.text || lhs[$0]?.state != rhs[$0]?.state
            }
            if !changed.isEmpty { changes[key] = changed.sorted() }
        }
        if changes.isEmpty && !isNewLocale { return nil }
        var keys = Set(changes.keys)
        var locales = new.locales
        var siblings: [Sibling] = []
        var partial = input.partial || new.partial || old.partial
        for peer in input.peers where peer.path != input.path {
            guard !Task.isCancelled else { return nil }
            guard let text = peer.after, let family = file.family, let source = File(peer.path), source.family == family
            else { continue }
            guard var catalog = source.read(text), !catalog.partial else {
                partial = true
                continue
            }
            if isNewLocale {
                keys.formUnion(catalog.entries.keys)
            } else {
                catalog.entries = catalog.entries.filter { keys.contains($0.key) }
            }
            locales.insert(source.locale)
            siblings.append(Sibling(path: peer.path, locale: source.locale, catalog: catalog))
        }
        siblings.sort { $0.path < $1.path }
        var items: [SemanticItem] = []
        var attention: [SemanticItem] = []
        for key in keys.sorted() {
            guard !Task.isCancelled else { return nil }
            let lhs = old.entries[key] ?? [:]
            let rhs = new.entries[key] ?? [:]
            let ordered = changes[key] ?? []
            let absent = isNewLocale && rhs.isEmpty
            var related: [SemanticLocation] = []
            var available = Set(rhs.filter { $0.value.translated }.keys)
            var check = input.after != nil && !new.excluded.contains(key) && !new.partial
            for peer in siblings {
                if peer.catalog.excluded.contains(key) { check = false }
                if let copy = peer.catalog.entries[key]?[peer.locale], copy.translated {
                    available.insert(peer.locale)
                    related.append(SemanticLocation(peer.path, .right, copy.line))
                }
            }
            // A removed key in every language is a removal, not a set of translation gaps.
            let missing = check && !(available.isEmpty && rhs.isEmpty) ? locales.subtracting(available) : []
            let note = "Missing in " + missing.sorted().joined(separator: ", ")
            let group = key.firstIndex(of: ".").map { String(key[..<$0]) } ?? "Messages"
            if absent && missing.contains(file.locale) {
                attention.append(
                    SemanticItem(
                        key, group: group, action: .missing, level: .attention,
                        detail: "Missing in " + file.locale, related: related
                    ))
                continue
            }
            let flag = ordered.first(where: missing.contains) ?? ordered.first
            for language in ordered {
                let left = lhs[language]
                let right = rhs[language]
                let gap = !missing.isEmpty && language == flag
                let location =
                    right?.changedLine(from: left).map { SemanticLocation(input.path, .right, $0) }
                    ?? left?.changedLine(from: right).map { SemanticLocation(input.oldPath, .left, $0) }
                let action: SemanticAction = right == nil ? .removed : left == nil ? .added : .changed
                let review = right?.state == "needs_review"
                var detail = language + (review ? " · Needs review" : "")
                if gap { detail = missing.contains(language) ? note : detail + " · " + note }
                let item = SemanticItem(
                    key, group: group, action: gap ? .missing : action, level: gap || review ? .attention : .normal,
                    before: left?.text, after: right?.text, detail: detail, location: location, related: related
                )
                if missing.isEmpty { items.append(item) } else { attention.append(item) }
            }
        }
        guard !attention.isEmpty || !items.isEmpty else { return nil }
        return SemanticReport(.translations, items: attention + items, partial: partial)
    }

    private struct Sibling {
        let path, locale: String
        let catalog: Catalog
    }

    struct Copy {
        let text: String
        let line: Int
        var state = ""
        var forms: [Copy] = []

        func changedLine(from other: Copy?) -> Int? {
            guard let other, !forms.isEmpty else { return line }
            let previous = Set(other.forms.map(\.text))
            if let changed = forms.first(where: { !previous.contains($0.text) }) { return changed.line }
            return forms.count < other.forms.count ? nil : line
        }

        var translated: Bool { state != "new" && text.contains { !$0.isWhitespace } }
    }

    struct Catalog {
        var locales: Set<String> = []
        var entries: [String: [String: Copy]] = [:]
        var excluded: Set<String> = []
        var partial = false
        var expandedKeyBytes = 0
    }

    struct Family: Equatable {
        let prefix, suffix: String
    }

    struct File {
        let path, locale: String
        let family: Family?
        let format: String

        private static let languages = Set(Locale.availableIdentifiers.map { $0.prefix { $0 != "_" && $0 != "-" } })
        private static let folders: Set<String> = [
            "i18n", "l10n", "locale", "locales", "_locales", "localization", "localizations",
            "lang", "langs", "languages", "messages", "translations", "dictionaries",
        ]

        static func valid(_ name: Substring) -> Bool {
            guard let code = name.wholeMatch(of: /([a-zA-Z]{2,3})(?:[-_][A-Za-z]{4})?(?:[-_](?:[a-zA-Z]{2}|[0-9]{3}))?/)
            else { return false }
            return languages.contains(code.1.lowercased()[...])
        }

        init?(_ path: String) {
            guard let dot = path.lastIndex(of: ".") else { return nil }
            let ext = path[path.index(after: dot)...].lowercased()
            guard ["json", "strings", "xcstrings", "arb", "xml"].contains(ext) else { return nil }
            let parts = path[..<dot].split(separator: "/")
            guard let stem = parts.last else { return nil }
            var token: Substring?
            var label: String?
            switch ext {
            case "xml":
                guard stem == "strings", let folder = parts.dropLast().last, folder.hasPrefix("values")
                else { return nil }
                let qualifier = folder.dropFirst(6)
                let language = qualifier.dropFirst()
                let normalized = language.replacingOccurrences(of: "-r", with: "-")
                    .replacingOccurrences(of: "b+", with: "").replacingOccurrences(of: "+", with: "-")
                guard qualifier.isEmpty || (qualifier.first == "-" && Self.valid(normalized[...])) else { return nil }
                token = folder
                label = qualifier.isEmpty ? "Default" : normalized
            case "strings":
                if let folder = parts.dropLast().last(where: { $0.hasSuffix(".lproj") }) {
                    token = folder.dropLast(6)
                }
            case "json", "arb":
                let namespace = stem.split(separator: ".")
                if let index = parts.dropLast().lastIndex(where: Self.valid),
                    (index > 0 && Self.folders.contains(parts[index - 1].lowercased()))
                        || ["common", "messages", "translation", "strings"].contains(stem)
                {
                    token = parts[index]
                } else if let suffix = namespace.last, Self.valid(suffix) {
                    token = suffix
                } else if let prefix = namespace.first, Self.valid(prefix),
                    parts.dropLast().contains(where: { Self.folders.contains($0.lowercased()) })
                {
                    token = prefix
                } else if ext == "arb", let separator = stem.firstIndex(of: "_"),
                    Self.valid(stem[stem.index(after: separator)...])
                {
                    token = stem[stem.index(after: separator)...]
                } else if ext != "json" || !["i18n", "l10n", "translations", "locales"].contains(stem) {
                    return nil
                }
            default: break
            }
            self.path = path
            self.format = ext
            self.locale = label ?? token.map(String.init) ?? "Default"
            self.family = token.map {
                Family(prefix: String(path[..<$0.startIndex]), suffix: String(path[$0.endIndex...]))
            }
        }
    }
}
