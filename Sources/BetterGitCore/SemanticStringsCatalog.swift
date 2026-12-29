import Foundation

extension SemanticStrings.File {
    func read(_ text: String?) -> SemanticStrings.Catalog? {
        guard let text else { return SemanticStrings.Catalog() }
        guard !Task.isCancelled else { return nil }
        if format == "xml" { return AndroidStrings().read(text, locale: locale) }
        var reader = CatalogReader(text)
        do {
            if format == "strings" { return try reader.strings(locale) }
            let root = try reader.json()
            if format == "xcstrings" { return try root.xcode() }
            if format == "json" && family == nil {
                var result = SemanticStrings.Catalog()
                for (language, messages) in root.children {
                    guard Self.valid(language[...]), messages.object else { throw InvalidCatalog.malformed }
                    result.locales.insert(language)
                    for (key, child) in messages.children {
                        try child.flatten(key, locale: language, into: &result)
                    }
                }
                return result
            }
            var result = SemanticStrings.Catalog(locales: [locale])
            for (key, child) in root.children {
                if format == "arb" && key.hasPrefix("@") { continue }
                if path.contains("_locales/"), let message = child.children["message"] {
                    try message.flatten(key, locale: locale, into: &result)
                } else {
                    try child.flatten(key, locale: locale, into: &result)
                }
            }
            return result
        } catch {
            return nil
        }
    }
}

private enum InvalidCatalog: Error { case malformed }

private struct Node {
    let line: Int
    var text: String?
    var children: [String: Node] = [:]
    var primitive: String?
    var object = false

    func flatten(_ key: String, locale: String, into result: inout SemanticStrings.Catalog) throws {
        try Task.checkCancellation()
        guard key.utf8.count <= 4096 else { throw InvalidCatalog.malformed }
        if text != nil || primitive == "null" {
            result.expandedKeyBytes += key.utf8.count
            guard result.expandedKeyBytes <= 8 << 20, result.entries[key]?[locale] == nil
            else { throw InvalidCatalog.malformed }
            result.entries[key, default: [:]][locale] = .init(text: text ?? "", line: line)
        } else if primitive != nil {
            result.partial = true
        } else {
            for (name, child) in children {
                try child.flatten(key + "." + name, locale: locale, into: &result)
            }
        }
    }

    func xcode() throws -> SemanticStrings.Catalog {
        guard let source = children["sourceLanguage"]?.text, let keys = children["strings"], keys.object
        else { throw InvalidCatalog.malformed }
        var result = SemanticStrings.Catalog(locales: [source])
        for (key, entry) in keys.children {
            try Task.checkCancellation()
            guard entry.object, entry.children["localizations"]?.object != false else { throw InvalidCatalog.malformed }
            let locales = entry.children["localizations"]?.children ?? [:]
            if entry.children["shouldTranslate"]?.primitive == "false"
                || entry.children["extractionState"]?.text == "stale"
            {
                result.excluded.insert(key)
            } else {
                result.locales.formUnion(locales.keys)
            }
            if locales[source] == nil {
                result.entries[key] = [source: .init(text: key, line: entry.line)]
            }
            for (locale, localization) in locales {
                guard localization.object else { throw InvalidCatalog.malformed }
                var forms: [SemanticStrings.Copy] = []
                try localization.collectForms("", source: source == locale, into: &forms)
                if let first = forms.first {
                    let state =
                        forms.contains { !$0.translated }
                        ? "new"
                        : forms.contains { $0.state == "needs_review" } ? "needs_review" : ""
                    result.entries[key, default: [:]][locale] = .init(
                        text: forms.map(\.text).joined(separator: "\n"), line: first.line, state: state,
                        forms: forms)
                } else if localization.children.isEmpty {
                    result.entries[key, default: [:]][locale] = .init(text: "", line: localization.line, state: "new")
                } else {
                    throw InvalidCatalog.malformed
                }
            }
        }
        return result
    }

    // Grammatical forms vary by language. Compare them within a locale, never across locales.
    private func collectForms(_ prefix: String, source: Bool, into copies: inout [SemanticStrings.Copy]) throws {
        guard prefix.utf8.count <= 256, !Task.isCancelled else { throw InvalidCatalog.malformed }
        if let unit = children["stringUnit"], let node = unit.children["value"], let text = node.text {
            let state = text.allSatisfy(\.isWhitespace) ? "new" : source ? "" : unit.children["state"]?.text ?? ""
            copies.append(.init(text: prefix.isEmpty ? text : prefix + ": " + text, line: node.line, state: state))
        }
        for key in children.keys.sorted() where key != "stringUnit" {
            let label = ["variations", "substitutions"].contains(key) ? "" : key
            let path = [prefix, label].filter { !$0.isEmpty }.joined(separator: ".")
            try children[key]?.collectForms(path, source: source, into: &copies)
        }
    }
}

// Read values and their actual source lines together. Searching decoded text would miss escapes and repeated values.
private struct CatalogReader {
    private let bytes: [UInt8]
    private var offset = 0
    private var line = 1
    private var count = 0

    init(_ text: String) {
        bytes = Array(text.utf8)
        if bytes.starts(with: [239, 187, 191]) { offset = 3 }
    }

    private var current: UInt8? { offset < bytes.count ? bytes[offset] : nil }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard current == byte else { return false }
        offset += 1
        return true
    }

    private mutating func space() {
        while let byte = current, byte == 32 || byte == 10 || byte == 13 || byte == 9 {
            if byte == 10 { line += 1 }
            offset += 1
        }
    }

    private mutating func quoted(apple: Bool = false) throws -> String {
        guard take(34) else { throw InvalidCatalog.malformed }
        let start = offset
        var escaped = false
        while let byte = current {
            if take(34) {
                if !escaped { return String(decoding: bytes[start..<(offset - 1)], as: UTF8.self) }
                let data = Data(bytes[(start - 1)..<offset])
                if apple {
                    guard let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? String
                    else { throw InvalidCatalog.malformed }
                    return value
                }
                return try JSONDecoder().decode(String.self, from: data)
            }
            if byte == 92 {
                escaped = true
                offset += 1
            } else if byte < 32 && !apple {
                throw InvalidCatalog.malformed
            }
            if current == 10 { line += 1 }
            offset += 1
        }
        throw InvalidCatalog.malformed
    }

    mutating func json() throws -> Node {
        space()
        guard current == 123 else { throw InvalidCatalog.malformed }
        let result = try node(0)
        space()
        guard current == nil else { throw InvalidCatalog.malformed }
        return result
    }

    private mutating func node(_ depth: Int) throws -> Node {
        count += 1
        guard count < 120_000, depth <= 48, !Task.isCancelled else { throw InvalidCatalog.malformed }
        space()
        var result = Node(line: line)
        if current == 34 {
            result.text = try quoted()
        } else if current == 123 || current == 91 {
            let object = current == 123
            result.object = object
            let end: UInt8 = object ? 125 : 93
            offset += 1
            space()
            if take(end) { return result }
            repeat {
                space()
                let name = object ? try quoted() : String(result.children.count)
                space()
                guard !object || take(58), result.children[name] == nil else { throw InvalidCatalog.malformed }
                result.children[name] = try node(depth + 1)
                space()
            } while take(44)
            guard take(end) else { throw InvalidCatalog.malformed }
        } else {
            let start = offset
            while let byte = current, ![9, 10, 13, 32, 44, 93, 125].contains(byte) { offset += 1 }
            let word = String(decoding: bytes[start..<offset], as: UTF8.self)
            if !["true", "false", "null"].contains(word) {
                _ = try JSONDecoder().decode(Double.self, from: Data(word.utf8))
            }
            result.primitive = word
        }
        return result
    }

    private mutating func trivia() throws {
        space()
        while take(47) {
            if take(47) {
                while let byte = current, byte != 10 { offset += 1 }
            } else if take(42) {
                while true {
                    guard current != nil else { throw InvalidCatalog.malformed }
                    if take(42) {
                        if take(47) { break }
                    } else {
                        if current == 10 { line += 1 }
                        offset += 1
                    }
                }
            } else {
                throw InvalidCatalog.malformed
            }
            space()
        }
    }

    mutating func strings(_ locale: String) throws -> SemanticStrings.Catalog {
        var result = SemanticStrings.Catalog(locales: [locale])
        try trivia()
        while current != nil {
            try Task.checkCancellation()
            let key = try quoted(apple: true)
            try trivia()
            guard take(61), result.entries[key] == nil else { throw InvalidCatalog.malformed }
            try trivia()
            let anchor = line
            let text = try quoted(apple: true)
            result.entries[key] = [locale: .init(text: text, line: anchor)]
            try trivia()
            guard take(59) else { throw InvalidCatalog.malformed }
            try trivia()
        }
        return result
    }
}

private final class AndroidStrings: NSObject, XMLParserDelegate {
    private var catalog = SemanticStrings.Catalog()
    private var key: String?
    private var line = 1
    private var depth = 0
    private var text = ""
    private var locale = ""

    func read(_ source: String, locale: String) -> SemanticStrings.Catalog? {
        guard !source.contains("<!DOCTYPE"), !source.contains("<!ENTITY"), !source.utf8.contains(0) else { return nil }
        self.locale = locale
        catalog.locales.insert(locale)
        let parser = XMLParser(data: Data(source.utf8))
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        return parser.parse() && parser.parserError == nil && depth == 0 ? catalog : nil
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        depth += 1
        guard depth < 48, !Task.isCancelled, depth != 1 || name == "resources" else { return parser.abortParsing() }
        guard depth == 2 else { return }
        guard name == "string" else {
            catalog.partial = true
            return
        }
        guard let id = attributes["name"], catalog.entries[id] == nil else { return parser.abortParsing() }
        key = id
        text = ""
        line = parser.lineNumber
        if attributes["translatable"] == "false" { catalog.excluded.insert(id) }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if key != nil { text += string } }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if key != nil { text += String(decoding: data, as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if depth == 2, let key {
            catalog.entries[key] = [locale: .init(text: text, line: line)]
            self.key = nil
        }
        depth -= 1
    }
}
