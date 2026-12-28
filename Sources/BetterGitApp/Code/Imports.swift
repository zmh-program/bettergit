import Foundation

// A declaration has a module and a list of bindings. Only a named list within one ECMAScript
// declaration may be permuted. The sequence of module evaluations is always significant.
struct ImportDeclaration {
    let range: Range<Int>
    let signature: [UInt16]
    let module: String

    static func read(
        at start: Int, until limit: Int, lines: [Line], spans: [Span], dialect: Dialect
    ) -> Self? {
        let text = lines[start].text
        guard
            text.hasPrefix("import ") || text.hasPrefix("import{") || text.hasPrefix("import\t")
                || (dialect == .python && text.hasPrefix("from ")) || (dialect == .rust && text.hasPrefix("use "))
        else { return nil }
        var words: [String] = []
        var end = start
        var open = false
        repeat {
            guard end < min(limit, start + 64), words.count < 512,
                let spelling = Spelling(lines[end], spans, dialect), !spelling.key.isEmpty,
                spelling.key.allSatisfy({ $0 < 128 }),
                !spans[lines[end].spans].contains(where: { $0.token == .comment })
            else { return nil }
            let tokens = spelling.key.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
            if tokens.contains("{") { open = true }
            if tokens.contains("}") { open = false }
            words += tokens
            end += 1
        } while dialect.ecma && open

        func name(_ word: String) -> Bool {
            !word.isEmpty
                && word.utf8.allSatisfy {
                    (97...122).contains($0 | 32) || (48...57).contains($0) || $0 == 95 || $0 == 36
                }
        }
        func quoted(_ word: String) -> Bool {
            word.count > 2 && (word.first == "\"" || word.first == "'") && word.first == word.last
        }
        var module: String
        if dialect.ecma {
            if words.last == ";" { words.removeLast() }
            guard words.count >= 4, words[0] == "import", words[words.count - 2] == "from",
                let source = words.last, quoted(source)
            else { return nil }
            module = String(source.dropFirst().dropLast())
            words[words.count - 1] = module
            if let first = words.firstIndex(of: "{") {
                let last = words.count - 3
                guard first < last, words[last] == "}", words[1..<first].allSatisfy({ name($0) || $0 == "," }) else {
                    return nil
                }
                var bindings: [String] = []
                for binding in words[(first + 1)..<last].split(separator: ",") {
                    var item = binding[...]
                    if item.first == "type", item.count == 2 || item.count == 4 { item.removeFirst() }
                    guard item.allSatisfy(name), item.count == 1 || item.count == 3 && item.dropFirst().first == "as"
                    else { return nil }
                    bindings.append(binding.joined(separator: " "))
                }
                guard !bindings.isEmpty, Set(bindings).count == bindings.count else { return nil }
                words.replaceSubrange((first + 1)..<last, with: bindings.sorted())
            } else {
                guard words[1..<(words.count - 2)].allSatisfy({ name($0) || $0 == "*" || $0 == "," }) else {
                    return nil
                }
            }
        } else {
            guard words.count >= 2 else { return nil }
            module = words[1]
            switch dialect {
            case .swift, .java, .kotlin:
                guard name(module), words.dropFirst().allSatisfy({ name($0) || [".", "*", ";"].contains($0) }),
                    !words.dropLast().contains(";"), !words.contains("as")
                else { return nil }
                module = words.dropFirst().prefix { $0 != ";" }.joined()
            case .go:
                guard words.count == 2, quoted(module) else { return nil }
            case .python:
                guard !words.contains("as"), words.contains("import"), words.allSatisfy({ name($0) || $0 == "." })
                else { return nil }
            case .rust:
                guard words.last == ";", !words.contains("as"), !words.dropLast().contains(";") else { return nil }
            default: return nil
            }
        }
        return Self(range: start..<end, signature: Array(words.joined(separator: "\0").utf16), module: module)
    }
}
