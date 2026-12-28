import Foundation

enum Token: UInt8, CaseIterable, Sendable {
    case comment, keyword, string, number, type, call, property, tag
}

struct Span: Equatable, Sendable {
    var start, end: Int32
    let token: Token
}

struct Quote: Sendable {
    let open, close: [UInt16]
    let multiline, escapes, interpolates: Bool

    init(
        _ open: String, _ close: String? = nil, multiline: Bool = false, escapes: Bool = true,
        interpolates: Bool = false
    ) {
        self.open = Array(open.utf16)
        self.close = Array((close ?? open).utf16)
        self.multiline = multiline
        self.escapes = escapes
        self.interpolates = interpolates
    }
}

struct Language: Sendable {
    enum Shape: Sendable { case code, markup, prose }

    var shape = Shape.code
    var keywords: Set<String> = []
    var contextual: Set<String> = []
    var types: Set<String> = []
    var comments: [[UInt16]] = []
    var blocks: [Quote] = []
    var quotes: [Quote] = []
    var insensitive = false
    var nestedComments = false
    var elements = false
    var holes = false
    var regex = false
    var keys = false
    var assignments = false
    var dashes = false
    var variables = false
    var apostrophes = true

    init(
        _ keywords: String = "", contextual: String = "", types: String = "", comments: [String] = ["//"],
        blocks: [Quote] = [Quote("/*", "*/")], quotes: [Quote] = [Quote("\""), Quote("'")]
    ) {
        self.keywords = Set(keywords.split(separator: " ").map(String.init))
        self.contextual = Set(contextual.split(separator: " ").map(String.init))
        self.types = Set(types.split(separator: " ").map(String.init))
        self.comments = comments.map { Array($0.utf16) }
        self.blocks = blocks
        self.quotes = quotes
    }

    func with(_ change: (inout Language) -> Void) -> Language {
        var copy = self
        change(&copy)
        return copy
    }
}

extension Language {
    static func detect(_ path: String) -> Language? {
        let name = path.split(separator: "/").last.map { $0.lowercased() } ?? ""
        if let language = names[name] { return language }
        if name.hasPrefix("dockerfile") { return docker }
        if name.hasPrefix(".env") { return settings }
        return name.split(separator: ".").last.flatMap { extensions[String($0)] }
    }

    private static let names: [String: Language] = [
        "makefile": shell, "gemfile": ruby, "rakefile": ruby, "podfile": ruby, "fastfile": ruby, "justfile": shell,
        "cmakelists.txt": shell, "package.resolved": json, ".gitignore": settings, ".gitattributes": settings,
        ".zshrc": shell, ".bashrc": shell, "yarn.lock": yaml, "poetry.lock": settings, "cargo.lock": settings,
    ]

    private static let extensions: [String: Language] = {
        let groups: [(String, Language)] = [
            ("swift", swift), ("ts mts cts", typescript), ("tsx jsx js mjs cjs", script),
            ("vue svelte astro", component),
            ("html htm xhtml", html), ("xml svg plist storyboard xib entitlements xcscheme", xml),
            ("py pyi", python), ("go", go), ("rs", rust), ("java", java), ("kt kts gradle groovy", kotlin),
            ("scala sc", scala),
            ("c h m", c), ("cc cpp cxx hpp hh mm metal glsl wgsl hlsl", cpp), ("cs", csharp), ("rb", ruby),
            ("php", php), ("dart", dart),
            ("sh bash zsh fish mk", shell), ("sql", sql), ("css", css), ("scss less sass styl", scss),
            ("json jsonc json5 webmanifest", json),
            ("yaml yml", yaml), ("toml ini cfg conf properties lock env", settings), ("tf tfvars hcl", hcl),
            ("prisma graphql gql proto", schema),
            ("lua", lua), ("ex exs", elixir), ("zig", zig), ("md mdx markdown", markdown),
        ]
        var result: [String: Language] = [:]
        for (names, language) in groups {
            for name in names.split(separator: " ") { result[String(name)] = language }
        }
        return result
    }()

    private static let swift = Language(
        "actor any as associatedtype async await borrowing break case catch class consuming continue convenience default defer deinit didSet do dynamic else enum extension fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let macro mutating nil nonisolated open operator override package postfix prefix private protocol public repeat required rethrows return self Self sending set some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet",
        quotes: [Quote("\"\"\"", multiline: true), Quote("#\"", "\"#", escapes: false), Quote("\"")]
    ).with { $0.nestedComments = true }

    private static let ecma =
        "abstract as async await break case catch class const constructor continue debugger declare default delete do else enum export extends false finally for function if implements import in infer instanceof interface keyof let new null override private protected public readonly return satisfies static super switch this throw true try typeof undefined var void while with yield"
    private static let typescript = Language(
        ecma, contextual: "asserts from get is module namespace of set type using",
        types: "any bigint boolean never number object string symbol unknown",
        quotes: [Quote("`", multiline: true, interpolates: true), Quote("\""), Quote("'")]
    ).with { $0.regex = true }
    private static let script = typescript.with { $0.elements = true }
    private static let component = script.with {
        $0.shape = .markup
        $0.holes = true
        $0.blocks.append(Quote("<!--", "-->"))
    }
    private static let html = component.with { $0.holes = false }
    private static let xml = Language(comments: [], blocks: [Quote("<!--", "-->")]).with { $0.shape = .markup }

    private static let python = Language(
        "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return self True try while with yield",
        contextual: "case match type", types: "bool bytes dict float frozenset int list object set str tuple",
        comments: ["#"], blocks: [],
        quotes: [Quote("\"\"\"", multiline: true), Quote("'''", multiline: true), Quote("\""), Quote("'")]
    )
    private static let go = Language(
        "break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var",
        types:
            "any bool byte complex128 complex64 error float32 float64 int int16 int32 int64 int8 rune string uint uint16 uint32 uint64 uint8 uintptr",
        quotes: [Quote("`", multiline: true, escapes: false), Quote("\""), Quote("'")]
    )
    private static let rust = Language(
        "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type union unsafe use where while",
        types: "bool char f32 f64 i128 i16 i32 i64 i8 isize str u128 u16 u32 u64 u8 usize",
        quotes: [Quote("r#\"", "\"#", multiline: true, escapes: false), Quote("\"", multiline: true)]
    ).with { $0.nestedComments = true }
    private static let java = Language(
        "abstract assert break case catch class const continue default do else enum extends false final finally for goto if implements import instanceof interface native new null package private protected public record return sealed static strictfp super switch synchronized this throw throws transient true try var void volatile while yield",
        types: "boolean byte char double float int long short",
        quotes: [Quote("\"\"\"", multiline: true), Quote("\""), Quote("'")]
    )
    private static let kotlin = Language(
        "abstract actual annotation as break by catch class companion const constructor continue crossinline data do else enum expect external false final finally for fun get if import in infix init inline inner interface internal is lateinit null object open operator out override package private protected public reified return sealed set super suspend tailrec this throw true try typealias val var vararg when where while",
        quotes: [Quote("\"\"\"", multiline: true), Quote("\""), Quote("'")]
    )
    private static let scala = kotlin.with {
        $0.keywords.formUnion([
            "def", "trait", "given", "using", "extends", "implicit", "match", "case", "type", "with", "yield",
        ])
    }
    private static let c = Language(
        "auto break case const continue default do else enum extern false for goto if inline nil NO NULL register restrict return self sizeof static struct super switch true typedef union volatile while YES",
        types:
            "BOOL CGFloat NSInteger NSUInteger bool char double float id instancetype int int16_t int32_t int64_t int8_t long short signed size_t uint16_t uint32_t uint64_t uint8_t unsigned void"
    )
    private static let cpp = c.with {
        $0.keywords.formUnion(
            "alignas alignof and catch class co_await co_return co_yield concept consteval constexpr constinit const_cast decltype delete dynamic_cast explicit export final friend import module mutable namespace new noexcept not nullptr operator or override private protected public reinterpret_cast requires static_assert static_cast template this throw try typeid typename using virtual"
                .split(separator: " ").map(String.init))
    }
    private static let csharp = Language(
        "abstract as async await base break case catch checked class const continue default delegate do else enum event explicit extern false finally fixed for foreach get goto if implicit in init interface internal is lock namespace new null operator out override params private protected public readonly record ref required return sealed set sizeof stackalloc static struct switch this throw true try typeof unchecked unsafe using var virtual void volatile when where while with yield",
        types: "bool byte char decimal double dynamic float int long nint object sbyte short string uint ulong ushort",
        quotes: [
            Quote("\"\"\"", multiline: true), Quote("@\"", "\"", multiline: true, escapes: false), Quote("\""),
            Quote("'"),
        ]
    )
    private static let ruby = Language(
        "alias and begin break case class def defined? do else elsif end ensure false for if in module next nil not or private protected public raise redo require require_relative rescue retry return self super then true undef unless until when while yield",
        comments: ["#"], blocks: [Quote("=begin", "=end")]
    )
    private static let php = Language(
        "abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enum extends false final finally fn for foreach function global goto if implements include instanceof insteadof interface isset list match namespace new null or print private protected public readonly require require_once return static switch throw trait true try unset use var while yield",
        types: "bool float int iterable mixed never object string void", comments: ["//", "#"]
    ).with { $0.variables = true }
    private static let dart = Language(
        "abstract as assert async await base break case catch class const continue covariant default deferred do else enum export extends extension external factory false final finally for get hide if implements import in interface is late library mixin new null on operator part required rethrow return sealed set show static super switch sync this throw true try typedef var void when while with yield",
        types: "bool double dynamic int num",
        quotes: [Quote("'''", multiline: true), Quote("\"\"\"", multiline: true), Quote("\""), Quote("'")]
    )
    private static let shell = Language(
        "alias break case cd continue do done echo elif else esac eval exec exit export false fi for function if in local readonly return select set shift source test then trap true unset until while",
        comments: ["#"], blocks: []
    ).with {
        $0.variables = true
        $0.dashes = true
        $0.apostrophes = false
        $0.assignments = true
    }
    private static let docker = shell.with {
        $0.keywords = Set(
            "ADD ARG AS CMD COPY ENTRYPOINT ENV EXPOSE FROM HEALTHCHECK LABEL ONBUILD RUN SHELL STOPSIGNAL USER VOLUME WORKDIR"
                .split(separator: " ").map(String.init))
    }
    private static let sql = Language(
        "add all alter and as asc auto_increment begin between by cascade case check column commit constraint create cross database default delete desc distinct drop else end enum except exists explain extension false for foreign from full function grant group having if in index inner insert intersect into is join key left like limit materialized not null offset on or order outer partition policy primary procedure references replace returning returns revoke right rollback row schema select set table then to transaction trigger true truncate type union unique update using values view when where with",
        types:
            "bigint bigserial boolean bytea char date decimal double float int integer interval json jsonb numeric real serial smallint text time timestamp timestamptz uuid varchar",
        comments: ["--"], quotes: [Quote("'", multiline: true, escapes: false), Quote("\"")]
    ).with { $0.insensitive = true }
    private static let css = Language(comments: []).with {
        $0.dashes = true
        $0.keys = true
    }
    private static let scss = Language().with {
        $0.dashes = true
        $0.keys = true
        $0.variables = true
    }
    private static let json = Language("true false null", quotes: [Quote("\"")]).with { $0.keys = true }
    private static let yaml = Language("true false null yes no on off", comments: ["#"], blocks: []).with {
        $0.keys = true
        $0.dashes = true
        $0.apostrophes = false
    }
    private static let settings = Language(
        "true false", comments: ["#", ";"], blocks: [],
        quotes: [Quote("\"\"\"", multiline: true), Quote("'''", multiline: true), Quote("\""), Quote("'")]
    ).with {
        $0.assignments = true
        $0.dashes = true
        $0.apostrophes = false
    }
    private static let hcl = Language(
        "data locals module output provider resource terraform variable true false null for in if",
        comments: ["#", "//"]
    ).with { $0.assignments = true }
    private static let schema = Language(
        "datasource directive enum extend fragment generator implements import input interface message model mutation on oneof option optional package query repeated required reserved returns rpc scalar schema service subscription syntax type union true false null",
        comments: ["//", "#"], blocks: [], quotes: [Quote("\"\"\"", multiline: true), Quote("\"")]
    ).with { $0.keys = true }
    private static let lua = Language(
        "and break do else elseif end false for function goto if in local nil not or repeat return then true until while",
        comments: ["--"], blocks: [Quote("--[[", "]]")],
        quotes: [Quote("[[", "]]", multiline: true, escapes: false), Quote("\""), Quote("'")]
    )
    private static let elixir = Language(
        "after alias and case catch cond def defimpl defmacro defmodule defp defprotocol defstruct do else end false fn for if import in nil not or quote raise receive require rescue true try unless unquote use when with",
        comments: ["#"], blocks: [], quotes: [Quote("\"\"\"", multiline: true), Quote("\""), Quote("'")]
    )
    private static let zig = Language(
        "align allowzero and anyframe anytype asm async await break catch comptime const continue defer else enum errdefer error export extern false fn for if inline noalias null opaque or orelse packed pub resume return struct suspend switch test threadlocal true try undefined union unreachable usingnamespace var volatile while",
        types: "bool f32 f64 i32 i64 i8 u16 u32 u64 u8 usize void", blocks: []
    )
    private static let markdown = Language(comments: [], blocks: [Quote("<!--", "-->")], quotes: []).with {
        $0.shape = .prose
    }
}

// Scans one line at a time. The frames carried between calls describe what is still open at the line break,
// so the two sides of a diff can be highlighted in a single pass with independent states.
struct Lexer {
    enum Frame: Equatable, Sendable {
        case comment(Int, depth: Int)
        case string(Int)
        case hole(Int)
        case element, text, script, fence
    }

    private static let limit = 4000
    let language: Language
    private(set) var spans: [Span] = []
    private var units: [UInt16] = []
    private var first = 0
    private var starts = [Bool](repeating: false, count: 128)

    init(_ language: Language) {
        self.language = language
        for first in (language.comments + language.blocks.map(\.open) + language.quotes.map(\.open)).compactMap(\.first)
        {
            starts[Int(first)] = true
        }
    }

    mutating func scan(_ text: String, _ frames: inout [Frame]) -> Range<Int> {
        first = spans.count
        guard text.utf8.count <= Self.limit else { return first..<first }
        units.removeAll(keepingCapacity: true)
        units.append(contentsOf: text.utf16)
        if language.shape == .prose { prose(&frames) } else { code(&frames) }
        return first..<spans.count
    }

    private mutating func emit(_ start: Int, _ end: Int, _ token: Token) {
        guard end > start else { return }
        if spans.count > first, let last = spans.last, last.token == token, last.end == start {
            spans[spans.count - 1].end = Int32(end)
        } else {
            spans.append(Span(start: Int32(start), end: Int32(end), token: token))
        }
    }

    private func matches(_ pattern: [UInt16], _ index: Int) -> Bool {
        guard index + pattern.count <= units.count else { return false }
        for offset in pattern.indices where units[index + offset] != pattern[offset] { return false }
        return true
    }

    private func next(after index: Int) -> UInt16 {
        var index = index
        while index < units.count, units[index] <= 32 { index += 1 }
        return index < units.count ? units[index] : 0
    }

    private mutating func code(_ frames: inout [Frame]) {
        var index = 0
        var previous: UInt16 = 0
        var afterKeyword = false
        while index < units.count {
            switch frames.last {
            case .comment(let kind, let depth):
                index = comment(index, kind, depth, &frames)
                continue
            case .string(let kind):
                index = string(index, kind, &frames)
                previous = 34
                afterKeyword = false
                continue
            case .text:
                index = children(index, &frames)
                previous = 0
                continue
            case nil where language.shape == .markup:
                index = children(index, &frames)
                previous = 0
                continue
            default: break
            }

            let unit = units[index]
            if unit <= 32 {
                index += 1
                continue
            }
            if case .hole(let depth) = frames.last {
                if unit == .closeBrace {
                    frames.removeLast()
                    if depth > 0 { frames.append(.hole(depth - 1)) }
                    index += 1
                    previous = unit
                    continue
                }
                if unit == .openBrace { frames[frames.count - 1] = .hole(depth + 1) }
            }
            if frames.last == .script, unit == .less, index + 1 < units.count, units[index + 1] == .slash {
                frames[frames.count - 1] = .text
                continue
            }
            if frames.last == .element, let end = attribute(index, &frames) {
                index = end
                previous = unit
                continue
            }
            if unit < 128, starts[Int(unit)], let end = open(index, previous, &frames) {
                index = end
                continue
            }
            if unit == .less, language.elements, opensElement(index, previous, afterKeyword) {
                index = element(index, &frames)
                continue
            }
            if unit == .slash, language.regex, let end = regex(index, previous, afterKeyword) {
                emit(index, end, .string)
                index = end
                previous = unit
                afterKeyword = false
                continue
            }
            if unit.isDigit || (unit == .dot && index + 1 < units.count && units[index + 1].isDigit && !previous.isWord)
            {
                let end = number(index)
                emit(index, end, .number)
                index = end
                previous = 48
                afterKeyword = false
                continue
            }
            if unit == .at || unit == .hash || (unit == .dollar && language.variables), let end = sigil(index, unit) {
                index = end
                previous = 97
                afterKeyword = false
                continue
            }
            if unit.isLetter
                || (language.dashes && unit == .dash && index + 1 < units.count && units[index + 1].isLetter)
            {
                let end = word(index)
                afterKeyword = identifier(index, end, previous)
                previous = units[end - 1]
                index = end
                continue
            }
            previous = unit
            afterKeyword = false
            index += 1
        }
        while case .string(let kind) = frames.last, !language.quotes[kind].multiline { frames.removeLast() }
    }

    private mutating func open(_ index: Int, _ previous: UInt16, _ frames: inout [Frame]) -> Int? {
        for (kind, block) in language.blocks.enumerated() where matches(block.open, index) {
            return openComment(index, kind, &frames)
        }
        for marker in language.comments where matches(marker, index) {
            if units[index] == .hash, index > 0, units[index - 1] > 32 { continue }
            emit(index, units.count, .comment)
            return units.count
        }
        for (kind, quote) in language.quotes.enumerated() where matches(quote.open, index) {
            if units[index] == .apostrophe, index > 0, units[index - 1].isWord,
                !language.apostrophes || index > 2 && units[index - 3].isWord
            {
                continue
            }
            frames.append(.string(kind))
            emit(index, index + quote.open.count, .string)
            return index + quote.open.count
        }
        return nil
    }

    private mutating func openComment(_ index: Int, _ kind: Int, _ frames: inout [Frame]) -> Int {
        let end = index + language.blocks[kind].open.count
        frames.append(.comment(kind, depth: 1))
        emit(index, end, .comment)
        return end
    }

    private mutating func comment(_ start: Int, _ kind: Int, _ depth: Int, _ frames: inout [Frame]) -> Int {
        let block = language.blocks[kind]
        var index = start
        var depth = depth
        while index < units.count {
            if matches(block.close, index) {
                index += block.close.count
                depth -= 1
                if depth == 0 { break }
            } else if language.nestedComments, matches(block.open, index) {
                index += block.open.count
                depth += 1
            } else {
                index += 1
            }
        }
        frames.removeLast()
        if depth > 0 { frames.append(.comment(kind, depth: depth)) }
        emit(start, index, .comment)
        return index
    }

    private mutating func string(_ start: Int, _ kind: Int, _ frames: inout [Frame]) -> Int {
        let quote = language.quotes[kind]
        var index = start
        while index < units.count {
            if quote.escapes, units[index] == .backslash {
                index = min(index + 2, units.count)
            } else if matches(quote.close, index) {
                index += quote.close.count
                frames.removeLast()
                break
            } else if quote.interpolates, units[index] == .dollar, index + 1 < units.count,
                units[index + 1] == .openBrace
            {
                emit(start, index, .string)
                frames.append(.hole(0))
                return index + 2
            } else {
                index += 1
            }
        }
        if language.keys, frames.last != .string(kind), next(after: index) == .colon, spans.last?.token == .string {
            let first = spans.removeLast().start
            emit(Int(first), index, .property)
        } else {
            emit(start, index, .string)
        }
        return index
    }

    private mutating func identifier(_ start: Int, _ end: Int, _ previous: UInt16) -> Bool {
        let following = next(after: end)
        var text = String(decoding: units[start..<end], as: UTF16.self)
        if language.insensitive { text = text.lowercased() }
        let isMember = previous == .dot && !(start > 1 && units[start - 1] == .dot && units[start - 2] == .dot)
        let isLabel = end < units.count && units[end] == .colon && !(end + 1 < units.count && units[end + 1] == .slash)
        if language.keys, isLabel || (following == .colon && !language.dashes) {
            emit(start, end, .property)
            return false
        }
        if language.assignments, following == .equal, previous == 0 {
            emit(start, end, .property)
            return false
        }
        if !isMember {
            if language.keywords.contains(text), !isLabel || text == "default" || !language.regex {
                emit(start, end, .keyword)
                return true
            }
            if language.contextual.contains(text),
                following.isLetter || following == .openBrace || following == .star || following == .quote
                    || following == .apostrophe
            {
                emit(start, end, .keyword)
                return true
            }
            if language.types.contains(text), !isLabel, following != .openParen || language.insensitive {
                emit(start, end, .type)
                return false
            }
        }
        let isCall = end < units.count && units[end] == .openParen
        if units[start].isUppercase, !(isCall && isMember) {
            let isConstant = end - start > 1 && units[start..<end].allSatisfy { !$0.isLowercase }
            emit(start, end, isConstant ? .number : .type)
        } else if isCall {
            emit(start, end, .call)
        } else if end + 1 < units.count, units[end] == .bang, units[end + 1] == .openParen {
            emit(start, end + 1, .call)
        }
        return false
    }

    private mutating func sigil(_ index: Int, _ unit: UInt16) -> Int? {
        guard index + 1 < units.count else { return nil }
        if unit == .dollar, units[index + 1] == .openBrace, let close = units[index...].firstIndex(of: .closeBrace) {
            emit(index, close + 1, .property)
            return close + 1
        }
        guard units[index + 1].isWord else { return nil }
        var end = word(index + 1)
        if unit == .hash, language.keys, units[(index + 1)..<end].allSatisfy(\.isHex) {
            emit(index, end, .number)
            return end
        }
        if unit == .at {
            while end < units.count, units[end] == .dot, end + 1 < units.count, units[end + 1].isLetter {
                end = word(end + 1)
            }
        }
        emit(index, end, unit == .dollar ? .property : unit == .hash && language.keys ? .type : .tag)
        return end
    }

    private func word(_ start: Int) -> Int {
        var index = start + 1
        while index < units.count, units[index].isWord || (language.dashes && units[index] == .dash) { index += 1 }
        return index
    }

    private func number(_ start: Int) -> Int {
        var index = start + 1
        while index < units.count {
            let unit = units[index]
            if unit.isWord || unit == 37 {
                index += 1
            } else if unit == .dot, index + 1 < units.count, units[index + 1].isDigit {
                index += 2
            } else if unit == .dash || unit == 43, units[index - 1] | 32 == 101, units[start] != 48,
                index + 1 < units.count, units[index + 1].isDigit
            {
                index += 2
            } else {
                break
            }
        }
        return index
    }

    private func regex(_ start: Int, _ previous: UInt16, _ afterKeyword: Bool) -> Int? {
        guard previous == 0 || afterKeyword || [40, 44, 61, 58, 91, 33, 38, 124, 63, 123, 125, 59].contains(previous)
        else { return nil }
        var index = start + 1
        var inClass = false
        while index < units.count {
            switch units[index] {
            case .backslash: index += 1
            case 91: inClass = true
            case 93: inClass = false
            case .slash where !inClass:
                guard index > start + 1 else { return nil }
                index += 1
                while index < units.count, units[index].isLetter { index += 1 }
                return index
            default: break
            }
            index += 1
        }
        return nil
    }

    private func opensElement(_ index: Int, _ previous: UInt16, _ afterKeyword: Bool) -> Bool {
        guard index + 1 < units.count else { return false }
        let following = units[index + 1]
        guard following.isLetter || following == .greater || following == .slash else { return false }
        guard previous == 0 || afterKeyword || [40, 44, 61, 62, 123, 125, 63, 58, 38, 124, 59, 91].contains(previous)
        else { return false }
        guard following.isLetter else { return true }
        let end = word(index + 1)
        guard next(after: end) != 44 else { return false }
        return !matches(Array(" extends ".utf16), end)
    }

    private mutating func element(_ index: Int, _ frames: inout [Frame]) -> Int {
        guard index + 1 < units.count else { return index + 1 }
        var name = index + 1
        let isClosing = units[name] == .slash
        if isClosing { name += 1 }
        var end = name
        while end < units.count, units[end].isWord || [.dash, .dot, .colon].contains(units[end]) { end += 1 }
        emit(name, end, end > name && units[name].isUppercase ? .type : .tag)
        if isClosing {
            if frames.last == .text { frames.removeLast() }
            while end < units.count, units[end] != .greater { end += 1 }
            return min(end + 1, units.count)
        }
        if end < units.count, units[end] == .greater, end == name {
            frames.append(.text)
            return end + 1
        }
        let isScript =
            language.shape == .markup
            && ["script", "style"].contains(String(decoding: units[name..<end], as: UTF16.self))
        frames.append(isScript ? .script : .text)
        frames.append(.element)
        return end
    }

    private mutating func attribute(_ index: Int, _ frames: inout [Frame]) -> Int? {
        let unit = units[index]
        if unit == .greater {
            frames.removeLast()
            return index + 1
        }
        if unit == .slash, index + 1 < units.count, units[index + 1] == .greater {
            frames.removeLast(min(2, frames.count))
            return index + 2
        }
        if unit == .openBrace {
            frames.append(.hole(0))
            return index + 1
        }
        guard unit.isLetter || unit == .at || unit == .colon || unit == .hash else { return nil }
        var end = index + 1
        while end < units.count, units[end].isWord || [.dash, .dot, .colon].contains(units[end]) { end += 1 }
        emit(index, end, .property)
        return end
    }

    private mutating func children(_ start: Int, _ frames: inout [Frame]) -> Int {
        var index = start
        while index < units.count {
            let unit = units[index]
            if unit == .less, index + 1 < units.count {
                if let kind = language.blocks.firstIndex(where: { $0.open.first == .less && matches($0.open, index) }) {
                    return openComment(index, kind, &frames)
                }
                let following = units[index + 1]
                if following.isLetter || following == .slash || following == .greater { return element(index, &frames) }
                if following == .bang || following == 63 {
                    let end = units[index...].firstIndex(of: .greater).map { $0 + 1 } ?? units.count
                    emit(index, end, .comment)
                    index = end
                    continue
                }
            }
            if unit == .openBrace, language.holes || language.shape == .code {
                frames.append(.hole(0))
                return index + 1
            }
            index += 1
        }
        return index
    }

    private mutating func prose(_ frames: inout [Frame]) {
        if case .comment(let kind, let depth) = frames.last {
            _ = comment(0, kind, depth, &frames)
            return
        }
        let indent = units.firstIndex { $0 > 32 } ?? units.count
        let isFence = matches(Array("```".utf16), indent) || matches(Array("~~~".utf16), indent)
        if frames.last == .fence {
            emit(indent, units.count, isFence ? .comment : .string)
            if isFence { frames.removeLast() }
            return
        }
        if isFence {
            frames.append(.fence)
            emit(indent, units.count, .comment)
            return
        }
        guard indent < units.count else { return }
        if units[indent] == .hash {
            emit(indent, units.count, .keyword)
            return
        }
        if matches(language.blocks[0].open, indent) {
            _ = comment(openComment(indent, 0, &frames), 0, 1, &frames)
            return
        }
        var index = indent
        if [45, 42, 43, 62].contains(units[index]), index + 1 < units.count, units[index + 1] == 32 {
            emit(index, index + 1, .keyword)
            index += 2
        }
        while index < units.count {
            if units[index] == 96, let close = units[(index + 1)...].firstIndex(of: 96) {
                emit(index, close + 1, .string)
                index = close + 1
            } else if units[index] == 93, index + 1 < units.count, units[index + 1] == .openParen,
                let close = units[index...].firstIndex(of: 41)
            {
                emit(index + 2, close, .property)
                index = close + 1
            } else {
                index += 1
            }
        }
    }
}

extension UInt16 {
    fileprivate static let bang: UInt16 = 33, quote: UInt16 = 34, hash: UInt16 = 35, dollar: UInt16 = 36,
        apostrophe: UInt16 = 39, openParen: UInt16 = 40
    fileprivate static let star: UInt16 = 42, dash: UInt16 = 45, dot: UInt16 = 46, slash: UInt16 = 47,
        colon: UInt16 = 58, less: UInt16 = 60, equal: UInt16 = 61
    fileprivate static let greater: UInt16 = 62, at: UInt16 = 64, backslash: UInt16 = 92, openBrace: UInt16 = 123,
        closeBrace: UInt16 = 125

    fileprivate var isDigit: Bool { self >= 48 && self <= 57 }
    fileprivate var isUppercase: Bool { self >= 65 && self <= 90 }
    fileprivate var isLowercase: Bool { self >= 97 && self <= 122 }
    fileprivate var isLetter: Bool { isLowercase || isUppercase || self == 95 || self >= 128 || self == .dollar }
    fileprivate var isWord: Bool { isLetter || isDigit }
    fileprivate var isHex: Bool { isDigit || (self | 32 >= 97 && self | 32 <= 102) }
}
