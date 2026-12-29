import Foundation

enum SemanticScenarios {
    private enum Mode: String, Hashable {
        case active = "Active"
        case skipped = "Skipped"
        case conditional = "Conditional"
        case only = "Only"
        case todo = "Todo"
    }

    private struct Name: Hashable {
        let suite: [String]
        let title: String
    }

    private struct Scenario {
        struct Definition: Hashable {
            let name: Name
            let mode: Mode
            let body: [String]
        }

        let definition: Definition
        let location: SemanticLocation

        func item(_ action: SemanticAction, replacing previous: Self? = nil) -> SemanticItem {
            let name = definition.name
            let current = definition.mode
            let transition = previous.map { $0.definition.mode != current } ?? false
            let badge = current == .active ? nil : current.rawValue
            return SemanticItem(
                name.title, group: name.suite.isEmpty ? "Tests" : name.suite.joined(separator: " / "),
                action: action, level: action == .removed || current != .active ? .attention : .normal,
                before: action == .removed ? badge : transition ? previous?.definition.mode.rawValue : nil,
                after: action == .removed ? nil : transition ? current.rawValue : badge,
                detail: action == .changed && !transition ? "Implementation changed" : "",
                location: location, related: previous.map { [$0.location] } ?? [])
        }
    }

    private struct Snapshot {
        var scenarios: [Scenario] = []
        var outside: [String] = []
        var dynamicCalls = 0
    }

    static func supports(_ path: String) -> Bool { Language(path) != nil }

    static func analyze(_ input: SemanticInput) -> SemanticReport? {
        guard !Task.isCancelled, input.before != input.after,
            let before = read(input.before, path: input.oldPath, side: .left),
            let after = read(input.after, path: input.path, side: .right)
        else { return nil }
        let old = before.scenarios
        let new = after.scenarios
        // Match identical definitions first. Suites can legitimately repeat a title with different inputs.
        var unchanged = Dictionary(grouping: old.indices.reversed()) { old[$0].definition }
        var unmatched = Array(repeating: true, count: old.count)
        let edited = new.filter {
            guard let index = unchanged[$0.definition]?.popLast() else { return true }
            unmatched[index] = false
            return false
        }
        let remaining = old.indices.reversed().filter { unmatched[$0] }
        var candidates = Dictionary(grouping: remaining) { old[$0].definition.name }
        var items = edited.map { scenario in
            guard let index = candidates[scenario.definition.name]?.popLast() else { return scenario.item(.added) }
            unmatched[index] = false
            return scenario.item(.changed, replacing: old[index])
        }
        items += old.indices.compactMap { unmatched[$0] ? old[$0].item(.removed) : nil }
        guard !items.isEmpty, !Task.isCancelled else { return nil }
        // A static name replaced with an expression is not evidence that the test was removed.
        if after.dynamicCalls > before.dynamicCalls, items.contains(where: { $0.action == .removed }) { return nil }
        if before.dynamicCalls > after.dynamicCalls, items.contains(where: { $0.action == .added }) { return nil }
        return SemanticReport(.tests, items: items, partial: input.partial || before.outside != after.outside)
    }

    private enum Language {
        case script, swift, python, go, jvm

        init?(_ path: String) {
            switch (path as NSString).pathExtension.lowercased() {
            case "js", "jsx", "ts", "tsx", "cjs", "mjs", "cts", "mts": self = .script
            case "swift": self = .swift
            case "py": self = .python
            case "go": self = .go
            case "kt", "java": self = .jvm
            default: return nil
            }
        }
    }

    private struct Declaration {
        let title: String
        let last: Int
        var mode: Mode = .active
        var suite: Range<Int>?
        var suiteInputs: [String] = []
    }

    private static func read(_ text: String?, path: String, side: Side) -> Snapshot? {
        var result = Snapshot()
        guard let text, !text.isEmpty else { return result }
        guard let language = Language(path), text.utf8.count <= 2_000_000 else { return nil }
        var lexer = Lexer(bytes: Array(text.utf8), language: language)
        guard let tokens = lexer.scan() else { return nil }
        let parser = Parser(tokens: tokens)
        var suites: [Declaration] = []
        var i = 0
        while i < tokens.count {
            guard !Task.isCancelled, suites.count <= 64 else { return nil }
            if let enclosing = suites.last, let range = enclosing.suite, i >= range.upperBound {
                i = enclosing.last + 1
                suites.removeLast()
                continue
            }
            let node =
                switch language {
                case .script: parser.script(i)
                case .swift: parser.swift(i)
                case .python: parser.python(i)
                case .go: parser.go(i)
                case .jvm: parser.jvm(i)
                }
            guard let node else {
                if language == .script, ["test", "it", "xit", "xtest", "fit"].contains(parser[i]),
                    parser[i - 1] != ".",
                    parser[i + 1] == "("
                        || (parser[i + 1] == "." && ["each", "only", "skip", "for"].contains(parser[i + 2]))
                {
                    result.dynamicCalls += 1
                }
                if tokens[i].text != ";" { result.outside.append(tokens[i].text) }
                i += 1
                continue
            }
            if let body = node.suite {
                guard suites.reduce(node.title.utf8.count, { $0 + $1.title.utf8.count }) <= 1024 else { return nil }
                // Parameter tables and conditions affect every child without changing its declaration.
                result.outside += node.suiteInputs
                suites.append(node)
                i = body.lowerBound
                continue
            }
            let inherited = suites.first { $0.mode != .active }?.mode ?? .active
            let mode = inherited == .skipped || node.mode == .active ? inherited : node.mode
            let name = Name(suite: suites.map(\.title), title: node.title)
            let location = SemanticLocation(path, side, tokens[i].line, endLine: tokens[node.last].endLine)
            let body = parser.signature(i...node.last, language)
            result.scenarios.append(
                Scenario(definition: .init(name: name, mode: mode, body: body), location: location))
            i = node.last + 1
        }
        return result
    }

    private struct Parser {
        let tokens: [Token]

        subscript(_ i: Int) -> String { tokens.indices.contains(i) ? tokens[i].text : "" }

        func signature(_ range: ClosedRange<Int>, _ language: Language) -> [String] {
            range.compactMap { i in
                let text = self[i]
                if language == .python, i > range.lowerBound, tokens[i].line > tokens[i - 1].endLine {
                    return "\n\(tokens[i].column):" + text
                }
                guard language == .script else { return text }
                if text == ",", [")", "}", "]"].contains(self[i + 1]), !["[", ","].contains(self[i - 1]) {
                    return nil
                }
                if text == ";", self[i + 1] == "}" { return nil }
                if text.first == "'", !text.contains("\\"), !text.contains("\"") {
                    return "\"" + text.dropFirst().dropLast() + "\""
                }
                return text
            }
        }

        func title(_ i: Int) -> String? {
            let text = self[i]
            guard let quote = text.first, "\"'`".contains(quote),
                quote != "`" || !text.contains("${")
            else { return nil }
            let name = String(text.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\(quote)", with: String(quote))
            return name.isEmpty ? nil : name
        }

        func script(_ start: Int) -> Declaration? {
            let first = self[start]
            guard
                ["it", "test", "describe", "suite", "context", "fit", "xit", "xtest", "fdescribe", "xdescribe"]
                    .contains(first), self[start - 1] != "."
            else { return nil }
            var suite = ["describe", "suite", "context", "fdescribe", "xdescribe"].contains(first)
            var inputs: [String] = []
            var mode: Mode = first.hasPrefix("x") ? .skipped : first.hasPrefix("f") ? .only : .active
            var i = start + 1
            while self[i] == "." {
                let modifier = self[i + 1]
                i += 2
                switch modifier {
                case "describe": suite = true
                case "only": mode = .only
                case "skip", "fixme": mode = .skipped
                case "todo": mode = .todo
                case "each", "for", "skipIf", "runIf":
                    let modifierStart = i - 1
                    if modifier == "skipIf" || modifier == "runIf" { mode = .conditional }
                    if self[i] == "<" {
                        var depth = 0
                        repeat {
                            guard i < tokens.count, i - start < 256 else { return nil }
                            depth += self[i] == "<" ? 1 : self[i] == ">" ? -1 : 0
                            i = tokens[i].close + 1
                        } while depth > 0
                    }
                    if self[i] == "(" {
                        i = tokens[i].close + 1
                    } else if self[i].first == "`" {
                        i += 1
                    } else {
                        return nil
                    }
                    if suite { inputs += signature(modifierStart...(i - 1), .script) }
                case "concurrent", "sequential", "parallel", "serial", "fails", "failing": break
                default: return nil
                }
            }
            guard self[i] == "(", let name = title(i + 1), [",", ")"].contains(self[i + 2]) else { return nil }
            let last = tokens[i].close
            if !suite {
                if self[i + 2] == ")", mode == .active { mode = .todo }
                return Declaration(title: name, last: last, mode: mode)
            }
            // A callback block follows an arrow or a function signature, not the options object.
            var j = i + 3
            while j < last {
                if self[j] == "{", [">", ")"].contains(self[j - 1]) {
                    return Declaration(
                        title: name, last: last, mode: mode, suite: (j + 1)..<tokens[j].close, suiteInputs: inputs)
                }
                j = tokens[j].close + 1
            }
            return nil
        }

        func swift(_ start: Int) -> Declaration? {
            var i = start
            var attribute: String?
            var label: String?
            var mode: Mode = .active
            while self[i] == "@" {
                guard i - start < 512 else { return nil }
                i += 1
                if self[i] == "Testing", self[i + 1] == "." { i += 2 }
                let name = self[i]
                i += 1
                let end = self[i] == "(" ? tokens[i].close + 1 : i
                if name == "Test" || name == "Suite" {
                    attribute = name
                    if i < end {
                        label = title(i + 1)
                        for j in i..<end where self[j - 1] == "." {
                            if self[j] == "disabled" {
                                mode = self[j + 2] == "if" ? .conditional : .skipped
                            } else if self[j] == "enabled" {
                                mode = .conditional
                            }
                        }
                    }
                }
                i = end
            }
            if i > start {
                while ["private", "internal", "public", "fileprivate", "final", "static", "mutating", "nonisolated"]
                    .contains(self[i])
                { i += 1 }
            }
            let suite = ["struct", "class", "actor", "extension", "enum"].contains(self[i])
            guard suite || self[i] == "func", !self[i + 1].isEmpty else { return nil }
            let name = label ?? self[i + 1].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            if !suite {
                guard self[i + 2] == "(",
                    attribute == "Test" || (name.hasPrefix("test") && self[i + 3] == ")")
                else { return nil }
            }
            var open = i + 2
            while open < tokens.count, self[open] != "{" {
                if open - i > 512 || ["}", ";", "func", "@"].contains(self[open]) { return nil }
                open = tokens[open].close + 1
            }
            guard open < tokens.count else { return nil }
            let last = tokens[open].close
            return Declaration(title: name, last: last, mode: mode, suite: suite ? (open + 1)..<last : nil)
        }

        func python(_ start: Int) -> Declaration? {
            guard start == 0 || tokens[start - 1].endLine < tokens[start].line else { return nil }
            var mode: Mode = .active
            var i = start
            while self[i] == "@" {
                guard i - start < 512 else { return nil }
                let line = tokens[i].line
                while i < tokens.count, tokens[i].line == line {
                    if self[i] == "skip" { mode = .skipped }
                    if ["skipif", "skipIf", "skipUnless"].contains(self[i]) { mode = .conditional }
                    i = tokens[i].close + 1
                }
            }
            if self[i] == "async" { i += 1 }
            let suite = self[i] == "class"
            let name = self[i + 1]
            guard suite || (self[i] == "def" && name.hasPrefix("test") && self[i + 2] == "(") else { return nil }
            var j = i + 2
            while j < tokens.count, self[j] != ":" { j = tokens[j].close + 1 }
            let begin = j + 1
            j = begin
            while j < tokens.count {
                if tokens[j].line > tokens[j - 1].endLine, tokens[j].column <= tokens[start].column { break }
                j = tokens[j].close + 1
            }
            guard j > begin else { return nil }
            return Declaration(title: name, last: j - 1, mode: mode, suite: suite ? begin..<j : nil)
        }

        func go(_ start: Int) -> Declaration? {
            guard self[start] == "func", self[start + 2] == "(" else { return nil }
            let name = self[start + 1]
            guard name.hasPrefix("Test"), name.dropFirst(4).first?.isLowercase != true else { return nil }
            let end = tokens[start + 2].close
            guard self[end - 1] == "T", self[end - 2] == ".", self[end - 4] == "*", self[end + 1] == "{" else {
                return nil
            }
            return Declaration(title: name, last: tokens[end + 1].close)
        }

        func jvm(_ start: Int) -> Declaration? {
            var i = start
            var isTest = false
            var mode: Mode = .active
            var label: String?
            while self[i] == "@" {
                guard i - start < 512 else { return nil }
                i += 1
                while self[i + 1] == "." { i += 2 }
                switch self[i] {
                case "Test", "ParameterizedTest", "RepeatedTest": isTest = true
                case "Ignore", "Disabled": mode = .skipped
                case "DisplayName": label = title(i + 2)
                default: break
                }
                i += 1
                if self[i] == "(" { i = tokens[i].close + 1 }
            }
            let suite = self[i] == "class"
            guard isTest || suite else { return nil }
            if !suite {
                while ["private", "public", "protected", "final", "internal", "suspend", "static"].contains(self[i]) {
                    i += 1
                }
                guard ["fun", "void"].contains(self[i]), self[i + 2] == "(" else { return nil }
            }
            let name = label ?? self[i + 1].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            var open = i + 2
            while open < tokens.count, self[open] != "{" {
                guard open - i < 256, ![";", "}", "@"].contains(self[open]) else { return nil }
                open = tokens[open].close + 1
            }
            guard open < tokens.count else { return nil }
            let last = tokens[open].close
            return Declaration(title: name, last: last, mode: mode, suite: suite ? (open + 1)..<last : nil)
        }
    }

    private struct Token {
        let text: String
        let line, endLine, column: Int
        var close: Int
    }

    // Keep source ranges while comparing actual tokens. A missing delimiter invalidates the
    // snapshot: using the other side alone would incorrectly report additions or removals.
    private struct Lexer {
        let bytes: [UInt8]
        let language: Language
        var i = 0
        var line = 1
        var lineStart = 0

        subscript(_ offset: Int) -> UInt8 { i + offset < bytes.count ? bytes[i + offset] : 0 }

        mutating func advance() {
            if self[0] == 10 {
                line += 1
                lineStart = i + 1
            }
            i += 1
        }

        mutating func scan() -> [Token]? {
            var tokens: [Token] = []
            var stack: [(Int, String)] = []
            while i < bytes.count {
                if tokens.count >= 160_000 || Task.isCancelled { return nil }
                let start = i
                let row = line
                let column = i - lineStart
                let byte = self[0]
                if byte <= 32 {
                    advance()
                    continue
                }
                if language == .python ? byte == 35 : byte == 47 && self[1] == 47 {
                    while i < bytes.count, self[0] != 10 { i += 1 }
                    continue
                }
                if language != .python, byte == 47, self[1] == 42 {
                    guard blockComment() else { return nil }
                    continue
                }
                if byte == 47, language == .script,
                    ["(", "=", ",", ":", "[", "!", "return", ">", ";"].contains(tokens.last?.text ?? "")
                {
                    guard regex() else { return nil }
                } else if byte == 34 || byte == 39 || byte == 96 || (byte == 35 && language == .swift && self[1] == 34)
                {
                    guard quoted() else { return nil }
                } else if word(byte) {
                    repeat { i += 1 } while word(self[0])
                } else {
                    i += 1
                }
                let text = String(decoding: bytes[start..<i], as: UTF8.self)
                switch text {
                case "(": stack.append((tokens.count, ")"))
                case "[": stack.append((tokens.count, "]"))
                case "{": stack.append((tokens.count, "}"))
                case ")", "]", "}":
                    guard let (opening, expected) = stack.popLast(), text == expected else { return nil }
                    tokens[opening].close = tokens.count
                default: break
                }
                tokens.append(Token(text: text, line: row, endLine: line, column: column, close: tokens.count))
            }
            return stack.isEmpty ? tokens : nil
        }

        func word(_ byte: UInt8) -> Bool {
            byte >= 128 || (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
                || byte == 95 || byte == 36
        }

        mutating func blockComment() -> Bool {
            i += 2
            var depth = 1
            while i < bytes.count {
                if self[0] == 42, self[1] == 47 {
                    depth -= 1
                    i += 2
                    if depth == 0 { return true }
                } else if language == .swift, self[0] == 47, self[1] == 42 {
                    depth += 1
                    i += 2
                } else {
                    advance()
                }
            }
            return false
        }

        mutating func quoted(depth: Int = 0) -> Bool {
            guard depth < 16 else { return false }
            let raw = self[0] == 35
            if raw { i += 1 }
            let quote = self[0]
            let triple =
                (language == .python || language == .swift || language == .jvm)
                && self[1] == quote && self[2] == quote
            let size = triple ? 3 : 1
            i += size
            while i < bytes.count {
                if self[0] == quote, !triple || (self[1] == quote && self[2] == quote), !raw || self[size] == 35 {
                    i += size + (raw ? 1 : 0)
                    return true
                }
                if language == .script, quote == 96, self[0] == 36, self[1] == 123 {
                    guard interpolation(open: 123, close: 125, depth: depth) else { return false }
                    continue
                }
                if language == .swift, !raw, self[0] == 92, self[1] == 40 {
                    guard interpolation(open: 40, close: 41, depth: depth) else { return false }
                    continue
                }
                if self[0] == 92, !raw, !(language == .go && quote == 96) { i += 1 }
                advance()
            }
            return false
        }

        mutating func interpolation(open: UInt8, close: UInt8, depth: Int) -> Bool {
            i += 2
            var balance = 1
            while i < bytes.count {
                if self[0] == 34 || self[0] == 39 || self[0] == 96 {
                    guard quoted(depth: depth + 1) else { return false }
                } else if self[0] == 47, self[1] == 42 {
                    guard blockComment() else { return false }
                } else if self[0] == 47, self[1] == 47 {
                    while i < bytes.count, self[0] != 10 { i += 1 }
                } else {
                    if self[0] == open { balance += 1 }
                    if self[0] == close { balance -= 1 }
                    advance()
                    if balance == 0 { return true }
                }
            }
            return false
        }

        mutating func regex() -> Bool {
            i += 1
            var inClass = false
            while i < bytes.count, self[0] != 10 {
                if self[0] == 47, !inClass {
                    i += 1
                    return true
                }
                if self[0] == 91 { inClass = true }
                if self[0] == 93 { inClass = false }
                if self[0] == 92 { i += 1 }
                i += 1
            }
            return false
        }
    }
}
