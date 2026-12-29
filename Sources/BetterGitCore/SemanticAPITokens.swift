import Foundation

// Balanced delimiters let us skip implementations without loading a compiler or evaluating project code.
struct APITokens {
    private struct Token {
        let text: String
        let line: Int
        var end: Int
    }

    private let tokens: [Token]
    var count: Int { tokens.count }

    subscript(_ i: Int) -> String { tokens.indices.contains(i) ? tokens[i].text : "" }
    func line(_ i: Int) -> Int { tokens.indices.contains(i) ? tokens[i].line : 1 }
    func next(_ i: Int) -> Int { tokens.indices.contains(i) ? tokens[i].end : i + 1 }

    private static func word(_ b: UInt8) -> Bool {
        b >= 128 || b == 95 || b == 36 || (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b)
    }

    func name(_ i: Int) -> Bool { self[i].utf8.first.map(Self.word) == true }

    init?(_ text: String) {
        guard text.utf8.count <= 1_048_576 else { return nil }
        let bytes = Array(text.utf8)
        var stack = [(Int, UInt8)]()
        var output = [Token]()
        var i = 0
        var line = 1
        func byte(_ offset: Int = 0) -> UInt8 { i + offset < bytes.count ? bytes[i + offset] : 0 }
        func advance() {
            if byte() == 10 || (byte() == 13 && byte(1) != 10) { line += 1 }
            i += 1
        }

        while i < bytes.count {
            if output.count > 100_000 || Task.isCancelled { return nil }
            let begin = i
            let startLine = line
            let b = byte()
            if b <= 32 {
                advance()
                continue
            }
            if b == 47 && byte(1) == 47 {
                while i < bytes.count && byte() != 10 && byte() != 13 { i += 1 }
                continue
            }
            if b == 47 && byte(1) == 42 {
                i += 2
                while i < bytes.count && !(byte() == 42 && byte(1) == 47) { advance() }
                guard i < bytes.count else { return nil }
                i += 2
                continue
            }
            let regex = b == 47 && ["", "=", "(", "=>", "[", ":", ",", "return", "!"].contains(output.last?.text ?? "")
            if b == 34 || b == 39 || b == 96 || regex {
                i += 1
                var isClass = false
                while i < bytes.count && (byte() != b || isClass) {
                    if regex && byte() == 91 { isClass = true }
                    if regex && byte() == 93 { isClass = false }
                    if byte() == 92 { i += 1 }
                    advance()
                }
                guard i < bytes.count else { return nil }
                i += 1
            } else if Self.word(b) {
                while i < bytes.count && Self.word(byte()) { i += 1 }
            } else if b == 61 && byte(1) == 62 {
                i += 2
            } else if b == 46 && byte(1) == 46 && byte(2) == 46 {
                i += 3
            } else {
                switch b {
                case 40, 91, 123: stack.append((output.count, b == 40 ? 41 : b + 2))
                case 41, 93, 125:
                    guard let (open, close) = stack.popLast(), b == close else { return nil }
                    output[open].end = output.count + 1
                default: break
                }
                i += 1
            }
            var value = String(decoding: bytes[begin..<i], as: UTF8.self)
            if b == 39 && !value.contains("\"") && !value.contains("\\") {
                value = "\"" + value.dropFirst().dropLast() + "\""
            }
            output.append(Token(text: value, line: startLine, end: output.count + 1))
        }
        guard stack.isEmpty else { return nil }
        tokens = output
    }

    func afterGenerics(_ start: Int) -> Int {
        guard self[start] == "<" else { return start }
        var i = start + 1
        var depth = 1
        while i < count {
            if self[i] == "<" { depth += 1 }
            if self[i] == ">" { depth -= 1 }
            if depth == 0 { return i + 1 }
            if self[i] == ";" { break }
            i = next(i)
        }
        return start
    }

    // For interfaces with no semicolons, a line break before a new member is a boundary.
    func boundary(_ start: Int, _ limit: Int, stop: Set<String> = []) -> Int {
        var i = start
        var genericDepth = 0
        while i < limit {
            let value = self[i]
            if value == "<" { genericDepth += 1 }
            if genericDepth > 0 && value != ";" {
                if value == ">" { genericDepth -= 1 }
                i = next(i)
                continue
            }
            let previous = self[i - 1]
            if value == ";" || value == "," || stop.contains(value) { break }
            if value == "{", ![":", "&", "|", "=>", "=", "?", "extends", "is"].contains(previous) { break }
            if i > start, line(i) > line(i - 1),
                !["|", "&", "=>", "=", ":", "?", ".", "extends", "keyof", "typeof", "readonly"].contains(previous),
                !["|", "&", "=>", ":", ".", "?", "[", "extends"].contains(value)
            {
                break
            }
            i = next(i)
        }
        return i
    }

    func signature(_ start: Int, _ end: Int) -> String {
        var result = ""
        var previous = ""
        for i in start..<end {
            let value = self[i]
            if (value == "," || value == ";") && [")", "}", "]", ">"].contains(self[i + 1]) { continue }
            let tight =
                ["(", "[", "<", ".", "..."].contains(previous)
                || [")", "]", ">", ".", ",", ";", "?", ":", "<"].contains(value)
                || (value == "(" && !["=", ":", "=>", "return", "|", "&"].contains(previous))
                || (value == "[" && self[i + 1] == "]")
            if !tight && !result.isEmpty { result += " " }
            result += value
            previous = value
        }
        return result
    }
}
