import SwiftUI

struct Markdown: Sendable {
    // Where a text stands, which tells what its short names and addresses lead to.
    struct Home: Hashable, Sendable {
        let project: Project
        // The page of the file it is the text of, if it is no comment.
        var file: URL?
    }

    // Pictures are read where they stand among the words.
    enum Part: Sendable {
        case text(AttributedString)
        case media(Media)

        var hasWords: Bool {
            guard case .text(let text) = self else { return false }
            return text.characters.contains { $0.isLetter || $0.isNumber }
        }

        fileprivate static func weight(_ parts: [Part]) -> Int {
            let isPicture = !parts.contains(where: \.hasWords)
            return parts.reduce(0) { sum, part in
                switch part {
                case .text(let text): sum + text.characters.count
                case .media(let media): sum + (isPicture && media.size(nil).map(Media.isSmall) != true ? 260 : 10)
                }
            }
        }
    }

    indirect enum Node: Sendable {
        case text([Part])
        case heading(Int, [Part])
        case code(String, language: String)
        case quote([Node], title: String?)
        case list([(marker: String, content: [Node])])
        case table([[[Part]]])
        case details(String, [Node])
        case rule

        // About how much room it takes, in characters.
        fileprivate var weight: Int {
            switch self {
            case .text(let parts): Part.weight(parts)
            case .heading(_, let parts): Part.weight(parts) + 40
            case .code(let code, _): code.split(separator: "\n", omittingEmptySubsequences: false).count * 42
            case .quote(let nodes, _): nodes.reduce(0) { $0 + $1.weight }
            case .list(let items): items.reduce(0) { $0 + max($1.content.reduce(0) { $0 + $1.weight }, 40) }
            case .table(let rows): rows.count * 60
            case .details: 40
            case .rule: 20
            }
        }
    }

    private final class Entry {
        let nodes: [Node]
        init(_ nodes: [Node]) { self.nodes = nodes }
    }

    // It can be used from any thread by itself.
    nonisolated(unsafe) private static let cache = NSCache<NSString, Entry>()

    let nodes: [Node]

    static func isWritten(_ path: String) -> Bool {
        let name = path.lowercased()
        return [".md", ".markdown", ".mdx"].contains(where: name.hasSuffix)
    }

    // A whole file, away from the page that waits for it.
    @concurrent static func make(_ lines: [String], _ home: Home) async -> Markdown {
        var lines = lines
        // What some tools put in front of a text would read as a heading.
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            (lines[0], lines[end]) = ("```yaml", "```")
        }
        return Markdown(lines.joined(separator: "\n"), home)
    }

    init(_ source: String, _ home: Home? = nil) {
        let key = "\(home.map { "\($0.project.id) \($0.file?.absoluteString ?? "")" } ?? "")\n\(source)" as NSString
        if let entry = Self.cache.object(forKey: key) {
            nodes = entry.nodes
            return
        }
        var text = source.replacing("\r\n", with: "\n")
        // The system leaves nothing behind for a linked picture without a title. A character that the text does not have
        // holds its place, and is taken out of every piece again, as code reads the same.
        var mark: Character?
        if text.contains("[![]") {
            let used = Set(text.unicodeScalars)
            mark = (0xE000...0xF8FF).lazy.compactMap(Unicode.Scalar.init).first { !used.contains($0) }.map(
                Character.init)
        }
        if let mark { text = text.replacing("[![]", with: "[![\(mark)]") }
        let parsed = Self.parse(text)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let pieces = parsed.runs.flatMap { run in
            var words = AttributedString(parsed[run.range])
            while let mark, let index = words.characters.firstIndex(of: mark) { words.characters.remove(at: index) }
            let piece = Piece(
                path: run.presentationIntent?.components.reversed() ?? [], text: words,
                intent: run.inlinePresentationIntent ?? [], image: run.imageURL)
            guard let link = run.link, run.imageURL == nil,
                let place = run.markdownSourcePosition, place.startLine == place.endLine,
                let line = lines[safe: place.startLine - 1],
                let inside = String(
                    line.utf8.dropFirst(place.startColumn - 1).prefix(place.endColumn - place.startColumn + 1)),
                // Code reads as it is written, and a picture does not.
                inside.contains("!["), inside != String(parsed[run.range].characters)
            else { return [piece] }
            return Self.linked(piece, to: link, inside.filter { $0 != mark }, text)
        }
        nodes = Reader(home: home).build(pieces[...], depth: 0)
        Self.cache.setObject(Entry(nodes), forKey: key)
    }

    // Where the headings are among the nodes.
    var headings: [Int] { nodes.indices.filter { if case .heading = nodes[$0] { true } else { false } } }

    // The name of a heading in an address.
    func anchor(_ index: Int) -> String {
        guard case .heading(_, let parts)? = nodes[safe: index] else { return "" }
        let title = parts.map { if case .text(let text) = $0 { String(text.characters) } else { "" } }.joined()
        return String(
            title.lowercased().compactMap {
                $0 == " " ? "-" : $0.isLetter || $0.isNumber || "-_".contains($0) ? $0 : nil
            })
    }

    private static func parse(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible,
            appliesSourcePositionAttributes: true)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    // The system leaves out the pictures inside a link and only keeps their titles, so what the link is around is read
    // again by itself, with the addresses that are listed elsewhere in the text.
    private static func linked(_ piece: Piece, to link: URL, _ source: String, _ text: String) -> [Piece] {
        let addresses = text.matches(of: /(?m)^ {0,3}\[[^\]\n]+\]:.*$/).map { String($0.0) }
        let parsed = parse(([source, ""] + addresses).joined(separator: "\n"))
        return parsed.runs.map { run in
            var text = AttributedString(parsed[run.range])
            text.link = link
            return Piece(
                path: piece.path, text: text, intent: piece.intent.union(run.inlinePresentationIntent ?? []),
                image: run.imageURL)
        }
    }

    // The words alone, for a place that has no room for more, with the code between backticks.
    var summary: String {
        func marked(_ code: String) -> String { code.contains("`") ? code : "`\(code)`" }
        func words(_ parts: [Part]) -> String {
            parts.map { part in
                switch part {
                case .text(let text):
                    text.runs[\.inlinePresentationIntent].map { intent, range in
                        let words = String(text.characters[range])
                        return intent?.contains(.code) == true ? marked(words) : words
                    }
                    .joined()
                case .media(let media): media.title
                }
            }.joined()
        }
        func words(_ nodes: [Node]) -> String {
            nodes.map { node in
                switch node {
                case .text(let parts), .heading(_, let parts): words(parts)
                case .code(let code, let language):
                    (language == "suggestion" ? "Suggested change: " : "") + marked(code)
                case .quote(let nodes, _): words(nodes)
                case .list(let items): items.map { words($0.content) }.joined(separator: " ")
                case .details(let title, _): title
                case .table, .rule: ""
                }
            }
            .filter { !$0.isEmpty }.joined(separator: " ")
        }
        return words(nodes).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // The nodes that fit a budget of characters. The first one is always whole.
    func opening(_ budget: Int) -> [Node] {
        var left = budget
        var opening = nodes.prefix { node in
            defer { left -= node.weight }
            return left == budget || left > node.weight / 2
        }
        // A heading stays with what it is the heading of.
        while opening.count > 1, opening.count < nodes.count, case .heading? = opening.last { opening.removeLast() }
        return Array(opening)
    }

    static func trimmed(_ parts: [Part]) -> [Part] {
        var parts = parts
        if case .text(let text)? = parts.first {
            guard let start = text.characters.firstIndex(where: { !$0.isWhitespace }) else {
                return trimmed(Array(parts.dropFirst()))
            }
            parts[0] = .text(AttributedString(text[start...]))
        }
        if case .text(let text)? = parts.last {
            guard let end = text.characters.lastIndex(where: { !$0.isWhitespace }) else {
                return trimmed(Array(parts.dropLast()))
            }
            parts[parts.count - 1] = .text(AttributedString(text[...end]))
        }
        return parts
    }

    private struct Piece {
        let path: [PresentationIntent.IntentType]
        let text: AttributedString
        let intent: InlinePresentationIntent
        let image: URL?
        var string: String { String(text.characters) }
    }

    // Makes nodes of the pieces, with everything in them that leads somewhere.
    private struct Reader {
        let home: Home?

        func build(_ pieces: ArraySlice<Piece>, depth: Int) -> [Node] {
            var stack: [(title: String, nodes: [Node])] = [("", [])]
            var index = pieces.startIndex
            while index < pieces.endIndex {
                let piece = pieces[index]
                if piece.intent.contains(.blockHTML) || piece.path.count <= depth {
                    html(piece.string, &stack)
                    index += 1
                    continue
                }
                let identity = piece.path[depth].identity
                let end =
                    pieces[index...].firstIndex { $0.path.count <= depth || $0.path[depth].identity != identity }
                    ?? pieces.endIndex
                stack[stack.count - 1].nodes += node(piece.path[depth].kind, pieces[index..<end], depth: depth)
                index = end
            }
            while stack.count > 1 {
                let last = stack.removeLast()
                stack[stack.count - 1].nodes.append(.details(last.title, last.nodes))
            }
            return stack[0].nodes
        }

        private func node(_ kind: PresentationIntent.Kind, _ pieces: ArraySlice<Piece>, depth: Int) -> [Node] {
            switch kind {
            case .paragraph:
                let parts = inline(pieces)
                return parts.isEmpty ? [] : [.text(parts)]
            case .header(let level): return [.heading(level, inline(pieces))]
            case .codeBlock(let language):
                let code = pieces.map(\.string).joined()
                return [.code(code.hasSuffix("\n") ? String(code.dropLast()) : code, language: language ?? "")]
            case .blockQuote:
                var content = build(pieces, depth: depth + 1)
                guard let alert = beginning(content).prefixMatch(of: /\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*/)
                else { return [.quote(content, title: nil)] }
                drop(alert.0.count, from: &content)
                return [.quote(content, title: alert.1.capitalized)]
            case .thematicBreak: return [.rule]
            case .orderedList, .unorderedList:
                let items = groups(pieces, depth: depth + 1).map { item in
                    var content = build(item, depth: depth + 2)
                    var marker = "•"
                    if case .listItem(let ordinal) = item.first?.path[safe: depth + 1]?.kind, kind == .orderedList {
                        marker = "\(ordinal)."
                    }
                    let start = beginning(content).prefix(4)
                    if let symbol = ["[ ] ": "☐", "[x] ": "☑", "[X] ": "☑"][start] {
                        drop(4, from: &content)
                        marker = symbol
                    }
                    return (marker, content)
                }
                return [.list(items)]
            case .table:
                return [
                    .table(
                        groups(pieces, depth: depth + 1).map { row in groups(row, depth: depth + 2).map { inline($0) } }
                    )
                ]
            default: return build(pieces, depth: depth + 1)
            }
        }

        private func groups(_ pieces: ArraySlice<Piece>, depth: Int) -> [ArraySlice<Piece>] {
            var result: [ArraySlice<Piece>] = []
            for index in pieces.indices {
                if let last = result.last, let end = last.last,
                    end.path[safe: depth]?.identity == pieces[index].path[safe: depth]?.identity
                {
                    result[result.count - 1] = pieces[last.startIndex...index]
                } else {
                    result.append(pieces[index...index])
                }
            }
            return result
        }

        private func beginning(_ nodes: [Node]) -> String {
            guard case .text(let parts)? = nodes.first, case .text(let text)? = parts.first else { return "" }
            return String(text.characters)
        }

        private func drop(_ count: Int, from nodes: inout [Node]) {
            guard case .text(var parts)? = nodes.first, case .text(let text)? = parts.first else { return }
            parts[0] = .text(AttributedString(text[text.index(text.startIndex, offsetByCharacters: count)...]))
            parts = Markdown.trimmed(parts)
            if parts.isEmpty { nodes.removeFirst() } else { nodes[0] = .text(parts) }
        }

        private func inline(_ pieces: some Sequence<Piece>) -> [Part] {
            var parts: [Part] = []
            var words = AttributedString()
            var link: URL?
            func add(_ media: Media) {
                if !words.characters.isEmpty { parts.append(.text(words.sparingCode)) }
                words = AttributedString()
                parts.append(.media(media))
            }
            for piece in pieces {
                var text = piece.text
                text.presentationIntent = nil
                text.imageURL = nil
                text.markdownSourcePosition = nil
                if let target = text.link { text.link = address(target) }
                if let image = piece.image {
                    let title = piece.string.replacing("\u{FFFC}", with: "")
                    if let url = ReviewMedia.url(address(image).absoluteString) {
                        add(Media(title: title, url: url, link: text.link ?? link))
                        continue
                    }
                    text = AttributedString(title)
                } else if piece.intent.contains(.softBreak) || piece.intent.contains(.lineBreak) {
                    // A file is broken where its author's editor ends, and a comment where its author wanted it.
                    text = AttributedString(home?.file != nil && piece.intent.contains(.softBreak) ? " " : "\n")
                } else if piece.intent.contains(.inlineHTML) {
                    let tag = piece.string.lowercased()
                    if tag.hasPrefix("<img") {
                        let (media, title) = media(in: piece.string, link: link)
                        if let media { add(media) } else { words += AttributedString(title) }
                    } else if tag.hasPrefix("<br") {
                        words += AttributedString("\n")
                    } else if tag.firstMatch(of: /^<\/?a\b/) != nil {
                        link = attributes(of: piece.string)["href"].flatMap(URL.init(string:)).map(address)
                    }
                    continue
                }
                if text.link == nil, let link { text.link = link }
                if text.link != nil {
                    text = shortened(text)
                    text.foregroundColor = .attention
                } else if !piece.intent.contains(.code) {
                    text = referring(text)
                }
                // Blanks after a picture count once, as in a browser.
                if words.characters.isEmpty, !piece.intent.contains(.code), case .media? = parts.last {
                    while text.characters.starts(with: "  ") { text.characters.removeFirst() }
                }
                words += text
            }
            return Markdown.trimmed(parts + [.text(words.sparingCode)])
        }

        // An address without a beginning starts from the file it is written in, or from its project.
        private func address(_ url: URL) -> URL {
            guard let file = home?.file, url.scheme == nil, url.host == nil else { return url }
            let text = url.absoluteString
            guard text.hasPrefix("/") else { return URL(string: text, relativeTo: file)?.absoluteURL ?? url }
            // The project and the commit are the first four parts of the address of a file.
            let root = file.absoluteString.split(separator: "/", omittingEmptySubsequences: false).prefix(7)
            return URL(string: root.joined(separator: "/") + text) ?? url
        }

        // A bare address of GitHub says as much with a number.
        private func shortened(_ text: AttributedString) -> AttributedString {
            guard let home, let url = text.link, String(text.characters) == url.absoluteString,
                let name = Destination(url)?.name(in: home.project)
            else { return text }
            var short = AttributedString(name)
            short.link = url
            return short
        }

        private static let reference = try! NSRegularExpression(
            pattern: [
                #"(?<![\w/#&@`.-])(?:"#, #"([\w.-]+/[\w.-]+)?#(\d{1,9})"#, #"|@([A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))"#,
                #"|([0-9a-f]{7,40})"#, #")(?![\w-]|/\w)"#,
            ].joined())

        // GitHub makes links of numbers, names and commits by itself.
        private func referring(_ text: AttributedString) -> AttributedString {
            guard let home else { return text }
            let string = String(text.characters)
            let matches = Self.reference.matches(in: string, range: NSRange(string.startIndex..., in: string))
            guard !matches.isEmpty else { return text }
            var text = text
            for match in matches {
                func part(_ index: Int) -> String? {
                    Range(match.range(at: index), in: string).map { String(string[$0]) }
                }
                let url: URL
                if let number = part(2) {
                    guard let project = part(1).map(Project.init) ?? home.project else { continue }
                    url = project.url.appending(path: "issues/\(number)")
                } else if let login = part(3) {
                    url = Person.url(login)
                } else if let commit = part(4), commit.contains(where: \.isLetter), commit.contains(where: \.isNumber) {
                    url = home.project.url.appending(path: "commit/\(commit)")
                } else {
                    continue
                }
                guard let range = Range(match.range, in: string) else { continue }
                let start = text.index(
                    text.startIndex, offsetByCharacters: string.distance(from: string.startIndex, to: range.lowerBound))
                let end = text.index(
                    start, offsetByCharacters: string.distance(from: range.lowerBound, to: range.upperBound))
                (text[start..<end].link, text[start..<end].foregroundColor) = (url, .attention)
            }
            return text
        }

        private func attributes(of tag: String) -> [String: String] {
            var values: [String: String] = [:]
            for match in tag.matches(of: /([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/) {
                values[match.1.lowercased()] = decoded(String(match.2 ?? match.3 ?? match.4 ?? ""))
            }
            return values
        }

        private func media(in tag: String, link: URL?) -> (media: Media?, title: String) {
            let values = attributes(of: tag)
            // A share of the page is not a size.
            func measure(_ name: String) -> CGFloat? {
                guard let value = values[name], !value.hasSuffix("%") else { return nil }
                return Double(value.prefix { $0.isNumber || $0 == "." }).flatMap { $0 > 0 ? CGFloat($0) : nil }
            }
            let title = values["alt"] ?? ""
            let source = values["src"].flatMap(URL.init(string:)).map(address)
            let media = ReviewMedia.url(source?.absoluteString ?? values["src"]).map {
                Media(title: title, url: $0, width: measure("width"), height: measure("height"), link: link)
            }
            return (media, title)
        }

        private func decoded(_ text: String) -> String {
            [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")]
                .reduce(text) { $0.replacing($1.0, with: $1.1) }
        }

        private func html(_ source: String, _ stack: inout [(title: String, nodes: [Node])]) {
            var rest = source.replacing(/<!--[\s\S]*?(?:-->|\z)/, with: "")[...]
            var parts: [Part] = []
            var link: URL?
            func plain(_ value: Substring) -> String {
                decoded(String(value).replacing(/<[^>]*>/, with: "").replacing(/[ \t]*\n\s*/, with: "\n"))
            }
            func add(_ value: String) {
                guard !value.isEmpty else { return }
                // The line breaks between tags only set the source in order.
                var text = AttributedString(value.allSatisfy(\.isWhitespace) ? " " : value)
                if let link { (text.link, text.foregroundColor) = (link, .attention) } else { text = referring(text) }
                parts.append(.text(text))
            }
            func flush() {
                let content = Markdown.trimmed(parts)
                if !content.isEmpty { stack[stack.count - 1].nodes.append(.text(content)) }
                parts = []
            }
            let tag = /<(\/?)(details|summary|img|a|br)\b(?:"[^"]*"|'[^']*'|[^>"'])*>/.ignoresCase()
            while let match = rest.firstMatch(of: tag) {
                add(plain(rest[..<match.range.lowerBound]))
                rest = rest[match.range.upperBound...]
                let isClosing = !match.1.isEmpty
                switch match.2.lowercased() {
                case "img":
                    let (media, title) = media(in: String(match.0), link: link)
                    if let media { parts.append(.media(media)) } else { add(title) }
                case "a": link = attributes(of: String(match.0))["href"].flatMap(URL.init(string:)).map(address)
                case "br": parts.append(.text(AttributedString("\n")))
                case "summary":
                    guard !isClosing else { continue }
                    let end = rest.firstMatch(of: /<\/summary>/.ignoresCase())?.range ?? rest.endIndex..<rest.endIndex
                    if stack.count > 1 {
                        stack[stack.count - 1].title = plain(rest[..<end.lowerBound])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    rest = rest[end.upperBound...]
                default:
                    flush()
                    if !isClosing {
                        stack.append(("Details", []))
                    } else if stack.count > 1 {
                        let last = stack.removeLast()
                        stack[stack.count - 1].nodes.append(.details(last.title, last.nodes))
                    }
                }
            }
            add(plain(rest))
            flush()
        }
    }
}

// What was opened stays open when it scrolls out of sight and its view goes away.
@MainActor @Observable
final class Opened {
    private var names: Set<String> = []

    func contains(_ name: String) -> Bool { names.contains(name) }

    func toggle(_ name: String) {
        if names.remove(name) == nil { names.insert(name) }
    }
}

struct Prose: View {
    let source: String
    // Names the text among everything that can be opened.
    let id: String
    var budget = 1400
    @Environment(Opened.self) private var opened
    @Environment(\.home) private var home

    var body: some View {
        let markdown = Markdown(source, home)
        let opening = markdown.opening(budget)
        let isLong = opening.count < markdown.nodes.count
        let isOpen = opened.contains(id)
        VStack(alignment: .leading, spacing: 10) {
            NodeStack(nodes: isOpen ? markdown.nodes : opening, id: id)
            if isLong {
                Button(isOpen ? "Show less" : "Show more") { opened.toggle(id) }
                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.attention)
                    .frame(minHeight: 32).contentShape(.rect)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.ink)
    }
}

extension EnvironmentValues { @Entry var home: Markdown.Home? }

// A text that has a page to itself.
struct ProsePage: View {
    let markdown: Markdown
    let place: FileModel.Place
    // The heading to go to, counted from the first one.
    @Binding var heading: Int?
    @State private var opened = Opened()
    @Environment(\.openURL) private var openURL

    var body: some View {
        let nodes = markdown.nodes
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(nodes.indices, id: \.self) { NodeView(node: nodes[$0], id: "page/\($0)") }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
                .foregroundStyle(Color.ink)
            }
            .hidesUnderBar(Theme.surface)
            .onChange(of: heading, initial: true) {
                guard let heading else { return }
                self.heading = nil
                guard let index = markdown.headings[safe: heading] else { return }
                withAnimation(.snappy) { proxy.scrollTo(index, anchor: .top) }
            }
        }
        .environment(opened)
        .environment(\.home, Markdown.Home(project: place.project, file: place.url))
        .environment(\.openURL, OpenURLAction(handler: follow))
    }

    // An address with a heading of this page stays on it.
    private func follow(_ url: URL) -> OpenURLAction.Result {
        let parts = url.absoluteString.split(separator: "#", maxSplits: 1)
        if parts.count == 2, parts[0] == place.url.absoluteString.prefix(while: { $0 != "#" }),
            let name = url.fragment?.removingPercentEncoding?.lowercased(),
            let index = markdown.headings.firstIndex(where: { markdown.anchor($0) == name })
        {
            heading = index
        } else {
            openURL(url)
        }
        return .handled
    }
}

private struct NodeStack: View {
    let nodes: [Markdown.Node]
    let id: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(nodes.indices, id: \.self) { NodeView(node: nodes[$0], id: "\(id)/\($0)") }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NodeView: View {
    let node: Markdown.Node
    let id: String

    var body: some View {
        switch node {
        case .text(let parts): Phrase(parts: parts)
        case .heading(let level, let parts):
            Phrase(parts: parts, style: level == 1 ? .title3 : level == 2 ? .headline : .subheadline, weight: .semibold)
                .padding(.top, 4).accessibilityAddTraits(.isHeader)
        case .code(let code, let language): CodeBlock(code: code, language: language)
        case .quote(let nodes, let title):
            VStack(alignment: .leading, spacing: 6) {
                if let title {
                    Text(title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(["Warning", "Caution"].contains(title) ? Color.warning : .ink)
                }
                NodeStack(nodes: nodes, id: id).foregroundStyle(title == nil ? Color.muted : .ink)
            }
            .padding(.leading, 12)
            .overlay(alignment: .leading) { Capsule().fill(Color.faint.opacity(0.4)).frame(width: 3) }
        case .list(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Marker(text: items[index].marker)
                        NodeStack(nodes: items[index].content, id: "\(id).\(index)")
                    }
                }
            }
        case .table(let rows): table(rows)
        case .details(let title, let nodes): Details(title: title, nodes: nodes, id: id)
        case .rule: Rectangle().fill(Color.hairline).frame(height: 1).padding(.vertical, 4)
        }
    }

    // A table is the one thing that has a width of its own, so it scrolls while the page around it stays.
    private func table(_ rows: [[[Markdown.Part]]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { column in
                            Narrow(limit: 240) {
                                Phrase(
                                    parts: rows[row][column], style: .footnote, weight: row == 0 ? .semibold : .regular)
                            }
                        }
                    }
                    if row < rows.count - 1 {
                        Rectangle().fill(Color.hairline).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
}

private struct Marker: View {
    let text: String

    var body: some View {
        Group {
            switch text {
            case "☑": Image(systemName: "checkmark.square").accessibilityLabel("Completed")
            case "☐": Image(systemName: "square").accessibilityLabel("Not completed")
            default: Text(text)
            }
        }
        .font(.subheadline).foregroundStyle(Color.muted).frame(minWidth: 12, alignment: .trailing)
    }
}

private struct Details: View {
    let title: String
    let nodes: [Markdown.Node]
    let id: String
    @Environment(Opened.self) private var opened

    var body: some View {
        let isOpen = opened.contains(id)
        VStack(alignment: .leading, spacing: 10) {
            Button {
                opened.toggle(id)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text(title.isEmpty ? "Details" : title).font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.muted)
                .frame(minHeight: 32)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen { NodeStack(nodes: nodes, id: id).padding(.leading, 14) }
        }
    }
}

private struct CodeBlock: View {
    let code: String
    let language: String

    private var isSuggestion: Bool { language == "suggestion" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isSuggestion {
                Text("Suggested change").font(.footnote.weight(.medium)).foregroundStyle(Color.added)
            }
            Text(Self.highlight(code, language)).font(.caption.monospaced()).lineSpacing(3).typesettingLanguage(.code)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSuggestion ? Color(uiColor: Theme.addedRow) : Color.primary.opacity(0.05),
            in: .rect(cornerRadius: 8, style: .continuous))
    }

    private static let names = [
        "typescript": "ts", "javascript": "js", "python": "py", "ruby": "rb", "rust": "rs", "golang": "go",
        "kotlin": "kt", "csharp": "cs", "c++": "cpp", "shell": "sh", "console": "sh", "objc": "m", "objective-c": "m",
    ]

    private static func highlight(_ code: String, _ language: String) -> AttributedString {
        let name = language.lowercased()
        let isPatch = name == "diff" || name == "patch"
        var inker = Inker(path: "code.\(names[name] ?? name)", unit: 4)
        var result = AttributedString()
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        // The indentation that all lines share says nothing and takes the room of the code.
        let shared = lines.filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        for (index, line) in lines.enumerated() {
            if index > 0 { result += AttributedString("\n") }
            let line = String(line.dropFirst(min(shared, line.prefix { $0 == " " }.count)))
            var text = AttributedString(line)
            if isPatch {
                if line.hasPrefix("+") { text.foregroundColor = .added }
                if line.hasPrefix("-") { text.foregroundColor = .removed }
            } else {
                let ink = inker.ink(line, kind: .context, old: nil, new: nil)
                guard ink.count == line.utf16.count else {
                    result += text
                    continue
                }
                for span in ink.spans {
                    let start = String.Index(utf16Offset: Int(span.start), in: line)
                    let end = String.Index(utf16Offset: Int(span.end), in: line)
                    guard let from = AttributedString.Index(start, within: text),
                        let to = AttributedString.Index(end, within: text)
                    else { continue }
                    text[from..<to].foregroundColor = Color(uiColor: Theme.color(span.token))
                }
            }
            result += text
        }
        return result
    }
}
