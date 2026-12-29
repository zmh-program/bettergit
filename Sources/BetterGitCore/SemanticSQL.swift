import Foundation

/// Reads DDL as instructions in a migration. A removed instruction is not an inverse operation.
enum SemanticSQL {
    static func analyze(_ input: SemanticInput) -> SemanticReport? {
        guard let old = Parser(input.before, input.oldPath, .left),
            let new = Parser(input.after, input.path, .right), !Task.isCancelled
        else { return nil }

        // Match unchanged operations first. The same column can be altered several times.
        var exact = Dictionary(grouping: old.entries.indices.reversed()) { old.entries[$0].signature }
        var used = Set<Int>()
        var changed: [Entry] = []
        for entry in new.entries {
            if let i = exact[entry.signature]?.popLast() {
                used.insert(i)
            } else {
                changed.append(entry)
            }
        }
        var previous = Dictionary(grouping: old.entries.indices.reversed().filter { !used.contains($0) }) {
            old.entries[$0].key
        }
        var items: [SemanticItem] = []
        for entry in changed {
            if let i = previous[entry.key]?.popLast() {
                used.insert(i)
                items.append(entry.item(replacing: old.entries[i]))
            } else {
                items.append(entry.item())
            }
        }
        for i in old.entries.indices where !used.contains(i) {
            items.append(old.entries[i].removed)
        }
        guard !items.isEmpty, !Task.isCancelled else { return nil }
        // Surface drops and type conversions ahead of a long CREATE TABLE declaration.
        let prioritized = items.filter { $0.level == .critical } + items.filter { $0.level != .critical }
        return SemanticReport(.schema, items: prioritized, partial: input.partial || old.partial || new.partial)
    }
}

private struct Entry {
    struct Key: Hashable {
        let group, name, operation: String
    }

    struct Signature: Hashable {
        let key: Key
        let sql: String
        let cascade: Bool
    }

    var key: Key { signature.key }
    let signature: Signature
    let action: SemanticAction
    let level: SemanticLevel
    let location: SemanticLocation
    let dataType, after: String?

    func item(replacing previous: Entry? = nil) -> SemanticItem {
        let typeChanged = previous.map { dataType != nil && $0.dataType != dataType } ?? false
        let detail =
            if typeChanged { "Column type changed" } else if key.operation == "Column definition" { "" } else {
                key.operation + (signature.cascade ? " · cascade" : "")
            }
        return SemanticItem(
            key.name, group: key.group, action: previous == nil || action == .removed ? action : .changed,
            level: typeChanged ? .critical : level, before: previous?.after, after: after,
            detail: detail, location: location, related: previous.map { [$0.location] } ?? [])
    }

    var removed: SemanticItem {
        SemanticItem(
            key.name, group: key.group, action: .removed, level: .attention, before: after,
            detail: "Removed SQL: \(key.operation)", location: location)
    }
}

private struct Parser {
    let path: String
    let side: Side
    var entries: [Entry] = []
    var partial = false
    private var rollback = false

    init?(_ source: String?, _ path: String, _ side: Side) {
        self.path = path
        self.side = side
        guard let source else { return }
        guard !Task.isCancelled else { return nil }
        var lexer = Lexer(source)
        let filename = (path as NSString).lastPathComponent.lowercased()
        lexer.rollback = filename.hasSuffix(".down.sql") || ["down.sql", "rollback.sql"].contains(filename)
        while let statement = lexer.statement() {
            guard !Task.isCancelled else { return nil }
            rollback = lexer.rollback
            guard let command = statement.first?.value else { continue }
            // The following semicolons can belong to data or procedural bodies.
            if command == "delimiter"
                || (command == "copy" && statement.contains { $0.value == "stdin" })
                || (command == "create" && statement.contains { $0.value == "begin" }
                    && statement.contains { ["trigger", "procedure", "function"].contains($0.value) })
            {
                return nil
            }
            read(statement[...])
        }
        guard !lexer.failed else { return nil }
    }

    private mutating func unsupported() {
        partial = true
    }

    private mutating func add(
        _ tokens: Tokens, _ group: String, _ name: String, _ operation: String, _ action: SemanticAction,
        _ level: SemanticLevel = .normal, after: String? = nil, type: String? = nil,
        cascade: Bool = false
    ) {
        guard let start = tokens.first, let end = tokens.last else { return }
        let key = Entry.Key(group: rollback ? "Rollback · " + group : group, name: name, operation: operation)
        entries.append(
            Entry(
                signature: Entry.Signature(key: key, sql: tokens.rendered, cascade: cascade),
                action: action, level: level,
                location: SemanticLocation(path, side, start.line, endLine: end.endLine),
                dataType: type, after: after))
    }

    private mutating func read(_ statement: Tokens) {
        var sql = statement
        if sql.consume("alter", "table") {
            sql.consume("if", "exists")
            sql.consume("only")
            guard let table = sql.name(), !sql.isEmpty else { return unsupported() }
            for clause in sql.clauses { alter(clause, table) }
        } else if sql.consume("create") {
            if ["temp", "temporary", "unlogged"].contains(sql.first?.value) { sql = sql.dropFirst() }
            if sql.consume("table") {
                sql.consume("if", "not", "exists")
                guard let table = sql.name(), sql.consume("("), let close = sql.closingParenthesis
                else { return unsupported() }
                add(statement[..<sql.startIndex], table, table, "Create table", .added)
                for definition in sql[..<close].clauses {
                    define(definition, definition, table, inTable: true)
                }
                if close + 1 != statement.endIndex { partial = true }
            } else {
                let unique = sql.consume("unique")
                guard sql.consume("index") else { return unsupported() }
                sql.consume("concurrently")
                sql.consume("if", "not", "exists")
                guard let index = sql.name(), sql.consume("on") else { return unsupported() }
                sql.consume("only")
                guard let table = sql.name(), !sql.isEmpty else { return unsupported() }
                let definition = (unique ? "unique " : "") + sql.rendered
                add(statement, table, index, "Create index", .added, after: definition)
            }
        } else if sql.consume("drop") {
            sql.consume("temporary")
            let table = sql.consume("table")
            if !table {
                guard sql.consume("index") else { return unsupported() }
                sql.consume("concurrently")
            }
            sql.consume("if", "exists")
            let cascade = sql.last?.value == "cascade"
            for clause in sql.clauses {
                var item = clause
                guard let name = item.name(), item.hasDropEnding else { return unsupported() }
                add(
                    clause, table ? name : "Indexes", name, table ? "Drop table" : "Drop index", .removed,
                    table ? .critical : .attention, cascade: cascade)
            }
        } else if !["begin", "commit", "rollback", "start", "set"].contains(statement.first?.value) {
            // Dynamic SQL, procedural bodies and data changes are left to the source reader.
            partial = true
        }
    }

    private mutating func define(_ original: Tokens, _ definition: Tokens, _ table: String, inTable: Bool) {
        var sql = definition
        let indexKind = ["unique", "fulltext", "spatial"].contains(sql.first?.value) ? sql.first?.value : nil
        var index = indexKind == nil ? sql : sql.dropFirst()
        if index.consume("index") || index.consume("key") {
            guard let name = index.name(), index.first?.value == "(" else { return unsupported() }
            let columns = (indexKind.map { $0 + " " } ?? "") + index.rendered
            add(original, table, name, "Create index", .added, after: columns)
        } else if sql.consume("constraint") {
            guard let name = sql.name(), !sql.isEmpty else { return unsupported() }
            add(original, table, name, "Add constraint", .added, after: sql.rendered)
        } else if let first = sql.first, ["primary", "foreign", "unique", "check", "exclude"].contains(first.value) {
            add(original, table, first.value.uppercased(), "Add constraint", .added, after: sql.rendered)
        } else {
            guard !["like", "partition", "fulltext", "spatial"].contains(sql.first?.value)
            else { return unsupported() }
            defineColumn(original, sql, table, inTable: inTable)
        }
    }

    private mutating func defineColumn(_ original: Tokens, _ definition: Tokens, _ table: String, inTable: Bool) {
        var sql = definition
        guard let column = sql.name(), !sql.isEmpty else { return unsupported() }
        add(
            original, table, column, inTable ? "Column definition" : "Add column", .added,
            after: sql.rendered, type: sql.dataType)
    }

    private mutating func alter(_ clause: Tokens, _ table: String) {
        var sql = clause
        if sql.consume("add") {
            let explicitColumn = sql.consume("column")
            sql.consume("if", "not", "exists")
            if explicitColumn {
                defineColumn(clause, sql, table, inTable: false)
            } else {
                define(clause, sql, table, inTable: false)
            }
        } else if sql.consume("drop") {
            if sql.consume("index") || sql.consume("key") {
                sql.consume("if", "exists")
                guard let name = sql.name(), sql.isEmpty else { return unsupported() }
                add(clause, table, name, "Drop index", .removed, .attention)
                return
            }
            let constraint = sql.consume("constraint")
            if !constraint { sql.consume("column") }
            sql.consume("if", "exists")
            guard let name = sql.name(), sql.hasDropEnding else { return unsupported() }
            add(
                clause, table, name, constraint ? "Drop constraint" : "Drop column", .removed,
                constraint ? .attention : .critical, cascade: sql.first?.value == "cascade")
        } else if sql.consume("rename") {
            let constraint = sql.consume("constraint")
            sql.consume("column")
            let isTable = sql.first?.value == "to"
            guard let name = isTable ? table : sql.name(), sql.consume("to"), let new = sql.name() else {
                return unsupported()
            }
            let operation = isTable ? "Rename table" : (constraint ? "Rename constraint" : "Rename column")
            add(clause, table, name, operation, .changed, .attention, after: new)
        } else {
            let change = sql.consume("change")
            let modify = !change && sql.consume("modify")
            guard modify || change || sql.consume("alter") else { return unsupported() }
            sql.consume("column")
            guard let name = sql.name(), !sql.isEmpty else { return unsupported() }
            if change {
                guard let target = sql.name(), !sql.isEmpty else { return unsupported() }
                add(
                    clause, table, name, "Change column", .changed, .attention,
                    after: target + " " + sql.rendered, type: sql.dataType)
            } else if !modify && (sql.consume("type") || sql.consume("set", "data", "type")) {
                guard !sql.isEmpty else { return unsupported() }
                add(clause, table, name, "Alter column type", .changed, .critical, after: sql.rendered)
            } else {
                let definition = modify || !["set", "drop", "add", "reset", "restart"].contains(sql.first?.value)
                add(
                    clause, table, name, definition ? "Modify column" : "Alter column", .changed,
                    .attention, after: sql.rendered, type: definition ? sql.dataType : nil)
            }
        }
    }
}

private struct Token {
    let value: String
    let line, endLine: Int
}

private typealias Tokens = ArraySlice<Token>

extension Tokens {
    @discardableResult fileprivate mutating func consume(_ words: String...) -> Bool {
        guard count >= words.count, zip(self, words).allSatisfy({ $0.value == $1 }) else { return false }
        self = dropFirst(words.count)
        return true
    }

    fileprivate mutating func name() -> String? {
        var parts: [String] = []
        repeat {
            guard let raw = popFirst()?.value, let first = raw.first else { return nil }
            if first == "\"" || first == "`" || first == "[" {
                let unquoted = raw.dropFirst().dropLast()
                parts.append(unquoted.contains(".") ? raw : String(unquoted))
            } else if first.isLetter || first == "_" {
                parts.append(raw)
            } else {
                return nil
            }
        } while consume(".")
        return parts.joined(separator: ".")
    }

    fileprivate var hasDropEnding: Bool {
        isEmpty || (count == 1 && ["cascade", "restrict"].contains(first?.value))
    }

    // The opening parenthesis was consumed. Trailing table options can have their own lists.
    fileprivate var closingParenthesis: Int? {
        var depth = 1
        for i in indices {
            if self[i].value == "(" { depth += 1 }
            if self[i].value == ")" { depth -= 1 }
            if depth == 0 { return i }
        }
        return nil
    }

    fileprivate var clauses: [Tokens] {
        var result: [Tokens] = []
        var start = startIndex
        var depth = 0
        for i in indices {
            switch self[i].value {
            case "(": depth += 1
            case ")": depth -= 1
            case "," where depth == 0:
                result.append(self[start..<i])
                start = i + 1
            default: break
            }
        }
        result.append(self[start...])
        return result
    }

    fileprivate var rendered: String {
        var text = ""
        var previous = ""
        for token in self {
            if !["", "(", ".", "::"].contains(previous), !["(", ")", ",", ".", "::"].contains(token.value) {
                text += " "
            }
            text += token.value
            previous = token.value
        }
        return text
    }

    fileprivate var dataType: String {
        let modifiers = [
            "constraint", "not", "null", "default", "primary", "unique", "references", "check", "collate",
            "generated", "identity", "auto_increment", "comment", "on",
        ]
        return prefix { !modifiers.contains($0.value) }.rendered
    }
}

/// Quotes, dollar bodies and block comments can all contain statement delimiters.
private struct Lexer {
    private var source: Substring
    private var line = 1
    var failed = false
    var rollback = false

    init(_ text: String) {
        source = text[...]
    }

    mutating func statement() -> [Token]? {
        guard !source.isEmpty else { return nil }
        var tokens: [Token] = []
        var depth = 0
        while let first = source.first {
            if Task.isCancelled { return nil }
            if first.isWhitespace || first == "\u{feff}" {
                advance()
                continue
            }
            if source.hasPrefix("--") {
                let comment = source.prefix(while: { !$0.isNewline })
                if tokens.isEmpty {
                    switch comment.dropFirst(2).trimmingCharacters(in: .whitespaces).lowercased() {
                    case "migrate:down", "+goose down", "+migrate down", "down migration": rollback = true
                    case "migrate:up", "+goose up", "+migrate up", "up migration": rollback = false
                    default: break
                    }
                }
                source = source[comment.endIndex...]
                continue
            }
            if source.hasPrefix("/*") {
                source = source.dropFirst(2)
                var nesting = 1
                while !source.isEmpty, nesting > 0 {
                    if source.hasPrefix("/*") {
                        nesting += 1
                        source = source.dropFirst(2)
                    } else if source.hasPrefix("*/") {
                        nesting -= 1
                        source = source.dropFirst(2)
                    } else {
                        advance()
                    }
                }
                guard nesting == 0 else { return invalid() }
                continue
            }

            // Bound memory for generated scripts containing a single enormous INSERT.
            guard tokens.count < 65_536 else { return invalid() }
            let startLine = line
            let original = source
            var word = false
            if first == ";" {
                advance()
                guard depth == 0 else { return invalid() }
                return tokens
            } else if first == "'" || first == "\"" || first == "`" || first == "[" {
                let end: Character = first == "[" ? "]" : first
                let escaped = first == "'" && tokens.last?.value == "e"
                advance()
                while true {
                    guard let next = source.first else { return invalid() }
                    advance()
                    if next == end {
                        if source.first != end { break }
                        advance()
                    } else if escaped && next == "\\", !source.isEmpty {
                        advance()
                    }
                }
            } else if first == "$", let marker = dollarMarker {
                source = source[marker.endIndex...]
                guard let close = source.range(of: marker, options: .literal) else { return invalid() }
                line += source[..<close.upperBound].lazy.filter(\.isNewline).count
                source = source[close.upperBound...]
            } else if first == ":" && source.hasPrefix("::") {
                source = source.dropFirst(2)
            } else if first.isLetter || first.isNumber || first == "_" {
                word = true
                source = source.drop(while: { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" })
            } else {
                if first == "(" { depth += 1 }
                if first == ")" { depth -= 1 }
                guard depth >= 0 else { return invalid() }
                advance()
            }
            let part = original[..<source.startIndex]
            tokens.append(Token(value: word ? part.lowercased() : String(part), line: startLine, endLine: line))
        }
        guard depth == 0 else { return invalid() }
        return tokens
    }

    private var dollarMarker: Substring? {
        let tag = source.dropFirst().prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" })
        guard tag.endIndex < source.endIndex, source[tag.endIndex] == "$", tag.first?.isNumber != true else {
            return nil
        }
        return source[...tag.endIndex]
    }

    private mutating func advance() {
        if source.removeFirst().isNewline { line += 1 }
    }

    private mutating func invalid() -> [Token]? {
        failed = true
        return nil
    }
}
