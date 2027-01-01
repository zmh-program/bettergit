import Foundation

// Something that is declared in a file, to get around in it.
struct Symbol: Hashable, Identifiable, Sendable {
    enum Kind: Sendable { case type, function, value, heading }

    let name: String
    let kind: Kind
    // Counted from one, as everywhere else.
    let line: Int
    // How many others it stands in.
    let depth: Int
    var id: Int { line }

    static func all(in source: SourceFile) -> [Symbol] {
        let name = source.path.lowercased()
        let kind = name.split(separator: "/").last?.split(separator: ".").last.map(String.init) ?? ""
        if ["md", "markdown", "mdx"].contains(kind) { return headings(source.lines) }
        guard let grammar = Grammar.all.first(where: { $0.kinds.contains(kind) }) else { return [] }
        return grammar.symbols(in: source.lines)
    }

    // The last one that begins above a line, with everything around it.
    static func path(to line: Int, in symbols: [Symbol]) -> [Symbol] {
        guard let index = symbols.lastIndex(where: { $0.line <= line }) else { return [] }
        var (path, depth) = ([symbols[index]], symbols[index].depth)
        for symbol in symbols[..<index].reversed() where symbol.depth < depth {
            path.insert(symbol, at: 0)
            depth = symbol.depth
        }
        return path
    }

    // Whether it is what a name stands for. A method of Go is listed with what it belongs to.
    func isNamed(_ text: String) -> Bool { kind != .heading && (name == text || name.hasSuffix(".\(text)")) }

    private static func headings(_ lines: [String]) -> [Symbol] {
        var (symbols, isCode) = ([Symbol](), false)
        for (index, line) in lines.enumerated() {
            if line.hasPrefix("```") || line.hasPrefix("~~~") { isCode.toggle() }
            let level = line.prefix { $0 == "#" }.count
            guard !isCode, (1...6).contains(level), line.dropFirst(level).first == " " else { continue }
            let title = line.dropFirst(level).trimmingCharacters(in: CharacterSet(charactersIn: " #"))
            if !title.isEmpty {
                symbols.append(Symbol(name: title, kind: .heading, line: index + 1, depth: level - 1))
            }
        }
        return symbols
    }
}

extension Finding {
    func declares(_ name: String) -> Bool {
        excerpts.contains { excerpt in
            let source = SourceFile(path: path, lines: excerpt.components(separatedBy: "\n"))
            return Symbol.all(in: source).contains { $0.isNamed(name) }
        }
    }
}

// What declarations look like. It reads the beginning of each line, which is right for code as people write it and takes
// no parser for every language.
private struct Grammar: Sendable {
    let kinds: Set<String>
    var modifiers: Set<String> = []
    var types: Set<String> = []
    var functions: Set<String> = []
    var values: Set<String> = []
    // Functions are known by what follows their name, as in C and the languages after it.
    var hasPlainFunctions = false

    static let all: [Grammar] = [
        Grammar(
            kinds: ["swift"],
            modifiers: [
                "public", "private", "fileprivate", "internal", "open", "package", "static", "final", "override",
                "mutating", "nonmutating", "nonisolated", "indirect", "required", "convenience", "lazy", "weak",
                "distributed", "isolated", "consuming", "borrowing", "unowned",
            ],
            types: ["class", "struct", "enum", "protocol", "extension", "actor", "typealias", "associatedtype"],
            functions: ["func", "init", "deinit", "subscript", "macro"]),
        Grammar(
            kinds: ["js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts", "vue", "svelte"],
            modifiers: [
                "export", "default", "async", "declare", "abstract", "public", "private", "protected", "static",
                "readonly", "override", "get", "set",
            ],
            types: ["class", "interface", "type", "enum", "namespace"], functions: ["function", "function*"],
            values: ["const", "let", "var"], hasPlainFunctions: true),
        Grammar(kinds: ["py", "pyi"], modifiers: ["async"], types: ["class"], functions: ["def"]),
        Grammar(kinds: ["go"], types: ["type"], functions: ["func"]),
        Grammar(
            kinds: ["rs"],
            modifiers: ["pub", "pub(crate)", "pub(super)", "async", "unsafe", "const", "extern", "default"],
            types: ["struct", "enum", "trait", "impl", "mod", "union", "type"], functions: ["fn", "macro_rules!"]),
        Grammar(
            kinds: ["java", "kt", "kts", "cs", "scala", "dart", "groovy"],
            modifiers: [
                "public", "private", "protected", "internal", "static", "final", "abstract", "sealed", "open",
                "override", "suspend", "inline", "data", "partial", "virtual", "async", "synchronized", "default",
                "native", "companion", "annotation", "inner", "value", "readonly", "case", "implicit", "operator",
            ],
            types: ["class", "interface", "enum", "record", "struct", "object", "trait", "namespace", "@interface"],
            functions: ["fun", "def"], hasPlainFunctions: true),
        Grammar(
            kinds: ["c", "h", "cc", "cpp", "cxx", "hpp", "hh", "m", "mm", "metal", "glsl", "cu"],
            modifiers: [
                "static", "inline", "extern", "virtual", "constexpr", "explicit", "typedef", "template", "friend",
                "unsigned", "const",
            ],
            types: [
                "class", "struct", "enum", "union", "namespace", "@interface", "@implementation", "@protocol",
            ], hasPlainFunctions: true),
        Grammar(kinds: ["rb", "rake"], types: ["class", "module"], functions: ["def"]),
        Grammar(
            kinds: ["php"], modifiers: ["public", "private", "protected", "static", "final", "abstract", "readonly"],
            types: ["class", "interface", "trait", "enum", "namespace"], functions: ["function", "fn"]),
        Grammar(kinds: ["ex", "exs"], types: ["defmodule", "defprotocol"], functions: ["def", "defp", "defmacro"]),
        Grammar(kinds: ["zig"], modifiers: ["pub", "export", "inline"], functions: ["fn"], values: ["const"]),
        Grammar(kinds: ["lua"], modifiers: ["local"], functions: ["function"]),
        Grammar(kinds: ["sh", "bash", "zsh"], functions: ["function"], hasPlainFunctions: true),
    ]

    // Words that stand before a bracket and name no function.
    private static let statements: Set<String> = [
        "if", "for", "while", "switch", "catch", "return", "guard", "else", "do", "try", "await", "new", "throw",
        "sizeof", "assert", "super", "this", "using", "lock", "synchronized", "when", "with", "yield", "typeof",
        "function", "elif", "case", "defer", "foreach", "until", "then", "delete",
    ]

    func symbols(in lines: [String]) -> [Symbol] {
        var symbols: [Symbol] = []
        // The indentation of everything that is still open, and whether it can hold others.
        var open: [(indent: Int, isType: Bool)] = []
        var isComment = false
        for (index, line) in lines.enumerated() {
            let text = line.drop { $0 == " " || $0 == "\t" }
            guard let first = text.first else { continue }
            if isComment {
                if text.contains("*/") { isComment = false }
                continue
            }
            if text.hasPrefix("/*") {
                isComment = !text.contains("*/")
                continue
            }
            if first == "/" || first == "*" || first == "}" || first == ")" || (first == "#" && !text.hasPrefix("#!")) {
                continue
            }
            // A line that is this long was not written by anybody.
            guard line.utf8.count < 400, let (name, kind) = declaration(text) else { continue }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            open.removeAll { $0.indent >= indent }
            // What a function has inside is nobody else's business.
            guard open.allSatisfy(\.isType) else { continue }
            symbols.append(Symbol(name: name, kind: kind, line: index + 1, depth: open.count))
            open.append((indent, kind == .type))
        }
        return symbols
    }

    private func declaration(_ text: Substring) -> (String, Symbol.Kind)? {
        var rest = text
        while true {
            rest = rest.drop { $0 == " " || $0 == "\t" }
            // An attribute, with what it is given.
            if rest.first == "@", !types.contains(where: { rest.hasPrefix($0) }) {
                rest = rest.dropFirst().drop { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }
                if rest.first == "(" {
                    guard let end = Self.end(of: rest) else { return nil }
                    rest = rest[end...]
                }
                continue
            }
            let word = rest.prefix { !$0.isWhitespace && $0 != "(" && $0 != "<" && $0 != "{" && $0 != ":" && $0 != "?" }
            guard !word.isEmpty else { return nil }
            let after = rest.dropFirst(word.count)
            if types.contains(String(word)) || functions.contains(String(word)) {
                return named(String(word), after)
            }
            // The access of a part can be told beside it, as in private(set).
            if modifiers.contains(String(word)) {
                if after.first == "(" {
                    guard let end = Self.end(of: after) else { return nil }
                    rest = after[end...]
                } else if hasPlainFunctions, after.first != " " {
                    break
                } else {
                    rest = after
                }
                continue
            }
            if values.contains(String(word)) { return value(after) }
            break
        }
        return hasPlainFunctions ? plain(rest) : nil
    }

    private static func end(of text: Substring) -> Substring.Index? {
        var depth = 0
        for index in text.indices {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" {
                depth -= 1
                if depth == 0 { return text.index(after: index) }
            }
        }
        return nil
    }

    private static func isName(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "$"
    }

    private func named(_ word: String, _ after: Substring) -> (String, Symbol.Kind)? {
        let isType = types.contains(word)
        var rest = after.drop { $0 == " " || $0 == "\t" }
        if ["init", "deinit", "subscript"].contains(word) {
            return after.first.map { " (?{<".contains($0) } ?? true ? (word, .function) : nil
        }
        // A word such as type can also name something.
        guard
            after.first?.isWhitespace == true || (word == "func" && after.first == "(")
                || (word == "impl" && after.first == "<")
        else { return nil }
        if word == "impl" {
            let title = rest.prefix { $0 != "{" }.trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? nil : ("impl\(rest.first == "<" ? "" : " ")\(title)", .type)
        }
        // A method of Go names what it belongs to first.
        if rest.first == "(", word == "func" {
            guard let end = Self.end(of: rest) else { return nil }
            let owner = rest[..<end].dropFirst().dropLast().split(separator: " ").last.map(String.init) ?? ""
            rest = rest[end...].drop { $0 == " " }
            let name = rest.prefix(while: Self.isName)
            return name.isEmpty ? nil : ("\(owner.filter { $0 != "*" }).\(name)", .function)
        }
        let name = rest.prefix { Self.isName($0) || $0 == "." || (word == "def" && "?!=".contains($0)) }
        if name.isEmpty {
            // An operator, which Swift declares like any other function.
            let sign = rest.prefix { !$0.isWhitespace && $0 != "(" && $0 != "<" }
            return word == "func" && !sign.isEmpty ? (String(sign), .function) : nil
        }
        return (String(name), isType ? .type : .function)
    }

    // A value only counts when it is a function, or stands at the top and is named like one that others use.
    private func value(_ after: Substring) -> (String, Symbol.Kind)? {
        let rest = after.drop { $0 == " " }
        let name = rest.prefix(while: Self.isName)
        guard !name.isEmpty else { return nil }
        let text = rest.dropFirst(name.count)
        guard
            text.contains("=>") || text.contains("= function") || text.contains("= async") || text.contains("struct {")
        else { return nil }
        return (String(name), .function)
    }

    private func plain(_ text: Substring) -> (String, Symbol.Kind)? {
        guard let bracket = text.firstIndex(of: "("), !text[..<bracket].contains("="),
            !text[..<bracket].contains("\""), !text[..<bracket].contains("'")
        else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasSuffix("{") || trimmed.hasSuffix(")") || trimmed.hasSuffix("(") || trimmed.hasSuffix(","),
            !trimmed.hasSuffix("});"), !trimmed.hasSuffix(");")
        else { return nil }
        let words = text[..<bracket].split(whereSeparator: \.isWhitespace)
        guard let last = words.last, !words.contains(where: { Self.statements.contains(String($0)) }) else {
            return nil
        }
        let name = last.drop { $0 == "*" || $0 == "&" }
        // Two words at least, or a body right behind it. Anything else is a call.
        guard words.count > 1 || trimmed.hasSuffix("{"), !name.isEmpty,
            name.allSatisfy({ Self.isName($0) || $0 == ":" || $0 == "~" || $0 == "." }),
            words.count == 1 || words.allSatisfy({ !$0.contains(".") || $0 == last })
        else { return nil }
        // A block that is handed over, as in describe("…", () => {.
        if trimmed.hasSuffix("=> {") || trimmed.hasSuffix("function() {") { return nil }
        if words.count == 1, trimmed.hasSuffix(",") || trimmed.hasSuffix("(") || trimmed.hasSuffix(")") { return nil }
        return (String(name), .function)
    }
}
