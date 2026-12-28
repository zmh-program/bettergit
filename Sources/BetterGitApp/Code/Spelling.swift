import Foundation

enum Dialect {
    case swift, script, jsx, java, kotlin, go, json, python, rust

    init?(_ path: String) {
        switch (path as NSString).pathExtension.lowercased() {
        case "swift": self = .swift
        case "ts", "mts", "cts": self = .script
        case "tsx", "jsx", "js", "mjs", "cjs": self = .jsx
        case "java": self = .java
        case "kt", "kts": self = .kotlin
        case "go": self = .go
        case "json", "webmanifest": self = .json
        case "py", "pyi": self = .python
        case "rs": self = .rust
        default: return nil
        }
    }

    var ecma: Bool { self == .script || self == .jsx }
    var canFormat: Bool { self != .python && self != .rust }
}

// Token boundaries are part of the key. UTF-16 comparisons are literal, including inside strings,
// comments and identifiers that Swift String equality would consider canonically equivalent.
struct Spelling {
    var key: [UInt16] = []
    var reflows = false
    var joinsNext = false
    var joinsPrevious = false

    private static let operators = Set("/=-+!*%<>&|^~?.".utf16)
    private static let after: Set<String> = ["(", "[", "{", ",", "=", "=>", "&&", "||", "??", ":", "?"]
    private static let before: Set<String> = [")", "]", "}", "?", ":"]

    init?(_ line: Line, _ spans: [Span], _ dialect: Dialect) {
        guard !line.isEmbedded else { return nil }
        let units = Array(line.text.utf16)
        guard !units.contains(where: { $0 < 32 && $0 != 9 || $0 == 0x2028 || $0 == 0x2029 }) else { return nil }
        let protected = spans[line.spans].filter {
            $0.token == .string || $0.token == .comment || $0.token == .number
                || (dialect == .json && $0.token == .property)
        }
        var next = 0
        var index = 0
        var last = 0
        reflows = dialect.ecma || dialect == .json
        func space(_ unit: UInt16) -> Bool { unit == 32 || unit == 9 }
        func word(_ unit: UInt16) -> Bool {
            unit >= 128 || unit == 95 || unit == 36 || (48...57).contains(unit) || (97...122).contains(unit | 32)
        }
        while index < units.count {
            if space(units[index]) {
                index += 1
                continue
            }
            let start = index
            let unit = units[index]
            if next < protected.count, protected[next].start == start {
                let span = protected[next]
                index = Int(span.end)
                next += 1
                if span.token == .comment { reflows = false }
                if span.token == .string, unit == 96 || units[start..<index].contains(92) { return nil }
            } else if word(unit) {
                repeat { index += 1 } while index < units.count && word(units[index])
            } else if Self.operators.contains(unit) {
                repeat { index += 1 } while index < units.count && Self.operators.contains(units[index])
                let op = units[start..<index]
                if (dialect == .swift || dialect.ecma) && op.contains(47) { return nil }
                if dialect == .jsx && op.contains(60) { return nil }
                // In Swift whitespace can turn a binary operator into a prefix or postfix one.
                if dialect == .swift && !op.elementsEqual("=".utf16) {
                    key.append(start == 0 || space(units[start - 1]) ? 1 : 2)
                    key.append(index == units.count || space(units[index]) ? 1 : 2)
                }
                if dialect == .kotlin && op.contains(63) { return nil }
            } else {
                guard ![34, 39, 92, 96, 35].contains(unit) else { return nil }
                index += 1
            }
            if next < protected.count, protected[next].start < index { return nil }
            last = key.count
            key.append(contentsOf: units[start..<index])
            key.append(0)
        }
        if reflows, !key.isEmpty {
            joinsPrevious = Self.before.contains(String(decoding: key.prefix { $0 != 0 }, as: UTF16.self))
            joinsNext = Self.after.contains(String(decoding: key[last...].dropLast(), as: UTF16.self))
        }
    }
}
