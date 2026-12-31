import SwiftUI

@MainActor
struct Markdown {
    indirect enum Node {
        case text(AttributedString)
        case heading(Int, AttributedString)
        case code(String, language: String)
        case quote([Node], title: String?)
        case list([(marker: String, content: [Node])])
        case table([[AttributedString]])
        case details(String, [Node])
        case image(String, URL)
        case rule

        // About how much room it takes, in characters.
        fileprivate var weight: Int {
            switch self {
            case .text(let text): text.characters.count
            case .heading(_, let text): text.characters.count + 40
            case .code(let code, _): code.split(separator: "\n", omittingEmptySubsequences: false).count * 42
            case .quote(let nodes, _): nodes.reduce(0) { $0 + $1.weight }
            case .list(let items): items.reduce(0) { $0 + max($1.content.reduce(0) { $0 + $1.weight }, 40) }
            case .table(let rows): rows.count * 60
            case .details: 40
            case .image: 260
            case .rule: 20
            }
        }
    }

    private final class Entry {
        let nodes: [Node]
        init(_ nodes: [Node]) { self.nodes = nodes }
    }

    private static let cache = NSCache<NSString, Entry>()

    let nodes: [Node]

    init(_ source: String) {
        if let entry = Self.cache.object(forKey: source as NSString) {
            nodes = entry.nodes
            return
        }
        let text = source.replacing("\r\n", with: "\n").replacing(/<!--[\s\S]*?-->/, with: "")
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        let parsed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        let pieces = parsed.runs.map { run in
            Piece(
                path: run.presentationIntent?.components.reversed() ?? [], text: AttributedString(parsed[run.range]),
                intent: run.inlinePresentationIntent ?? [], image: run.imageURL)
        }
        nodes = Self.build(pieces[...], depth: 0)
        Self.cache.setObject(Entry(nodes), forKey: source as NSString)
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

    private struct Piece {
        let path: [PresentationIntent.IntentType]
        let text: AttributedString
        let intent: InlinePresentationIntent
        let image: URL?
        var string: String { String(text.characters) }
    }

    private static func build(_ pieces: ArraySlice<Piece>, depth: Int) -> [Node] {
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

    private static func node(_ kind: PresentationIntent.Kind, _ pieces: ArraySlice<Piece>, depth: Int) -> [Node] {
        switch kind {
        case .paragraph:
            // A picture stands on its own wherever it is, and the words around it stay together.
            let images = pieces.compactMap { piece -> Node? in
                if let url = piece.image { return .image(piece.string == "\u{FFFC}" ? "" : piece.string, url) }
                return piece.intent.contains(.inlineHTML) ? image(in: piece.string) : nil
            }
            let text = inline(pieces.filter { $0.image == nil })
            return (text.characters.isEmpty ? [] : [.text(text)]) + images
        case .header(let level): return [.heading(level, inline(pieces))]
        case .codeBlock(let language):
            let code = pieces.map(\.string).joined()
            return [.code(code.hasSuffix("\n") ? String(code.dropLast()) : code, language: language ?? "")]
        case .blockQuote:
            var content = build(pieces, depth: depth + 1)
            guard case .text(var text)? = content.first,
                let alert = String(text.characters).prefixMatch(of: /\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*/)
            else { return [.quote(content, title: nil)] }
            text.removeSubrange(text.startIndex..<text.index(text.startIndex, offsetByCharacters: alert.0.count))
            if text.characters.isEmpty { content.removeFirst() } else { content[0] = .text(text) }
            return [.quote(content, title: alert.1.capitalized)]
        case .thematicBreak: return [.rule]
        case .orderedList, .unorderedList:
            let items = groups(pieces, depth: depth + 1).map { item in
                var content = build(item, depth: depth + 2)
                var marker = "•"
                if case .listItem(let ordinal) = item.first?.path[safe: depth + 1]?.kind, kind == .orderedList {
                    marker = "\(ordinal)."
                }
                if case .text(var text)? = content.first {
                    for (prefix, symbol) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")]
                    where String(text.characters.prefix(4)) == prefix {
                        text.removeSubrange(text.startIndex..<text.index(text.startIndex, offsetByCharacters: 4))
                        content[0] = .text(text)
                        marker = symbol
                    }
                }
                return (marker, content)
            }
            return [.list(items)]
        case .table:
            return [
                .table(groups(pieces, depth: depth + 1).map { row in groups(row, depth: depth + 2).map { inline($0) } })
            ]
        default: return build(pieces, depth: depth + 1)
        }
    }

    private static func groups(_ pieces: ArraySlice<Piece>, depth: Int) -> [ArraySlice<Piece>] {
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

    private static func inline(_ pieces: some Sequence<Piece>) -> AttributedString {
        var result = AttributedString()
        for piece in pieces {
            var text = piece.text
            text.presentationIntent = nil
            text.imageURL = nil
            if piece.intent.contains(.softBreak) || piece.intent.contains(.lineBreak) {
                text = AttributedString("\n")
            } else if piece.intent.contains(.inlineHTML) {
                guard piece.string.lowercased().hasPrefix("<br") else { continue }
                text = AttributedString("\n")
            }
            if piece.intent.contains(.code) { text.backgroundColor = .plate }
            if text.link != nil { text.foregroundColor = .attention }
            result += text
        }
        while let first = result.characters.first, first.isWhitespace { result.characters.removeFirst() }
        while let last = result.characters.last, last.isWhitespace { result.characters.removeLast() }
        return result
    }

    private static func image(in tag: String) -> Node? {
        guard tag.lowercased().hasPrefix("<img"),
            let source = tag.firstMatch(of: /src\s*=\s*["']([^"']+)["']/.ignoresCase()),
            let url = URL(string: String(source.1))
        else { return nil }
        let title = tag.firstMatch(of: /alt\s*=\s*["']([^"']*)["']/.ignoresCase()).map { String($0.1) }
        return .image(title ?? "", url)
    }

    private static func html(_ source: String, _ stack: inout [(title: String, nodes: [Node])]) {
        var rest = source[...]
        var text = ""
        func strip(_ value: some StringProtocol) -> String {
            String(value).replacing(/<[^>]*>/, with: "").replacing("&nbsp;", with: " ").replacing("&lt;", with: "<")
                .replacing("&gt;", with: ">").replacing("&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func flush() {
            let content = strip(text)
            if !content.isEmpty { stack[stack.count - 1].nodes.append(.text(AttributedString(content))) }
            text = ""
        }
        while let match = rest.firstMatch(of: /<(\/?)(details|summary|img)\b[^>]*>/.ignoresCase()) {
            text += rest[..<match.range.lowerBound]
            rest = rest[match.range.upperBound...]
            let isClosing = !match.1.isEmpty
            switch match.2.lowercased() {
            case "img":
                flush()
                if let node = image(in: String(match.0)) { stack[stack.count - 1].nodes.append(node) }
            case "summary":
                guard !isClosing else { continue }
                let end = rest.firstMatch(of: /<\/summary>/.ignoresCase())?.range ?? rest.endIndex..<rest.endIndex
                if stack.count > 1 { stack[stack.count - 1].title = strip(rest[..<end.lowerBound]) }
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
        text += rest
        flush()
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

    var body: some View {
        let markdown = Markdown(source)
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
        case .text(let text): prose(text, .subheadline)
        case .heading(let level, let text):
            prose(text, level == 1 ? .title3 : level == 2 ? .headline : .subheadline, .semibold).padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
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
                        Text(items[index].marker).font(.subheadline).foregroundStyle(Color.muted)
                            .frame(minWidth: 12, alignment: .trailing)
                        NodeStack(nodes: items[index].content, id: "\(id).\(index)")
                    }
                }
            }
        case .table(let rows): table(rows)
        case .details(let title, let nodes): Details(title: title, nodes: nodes, id: id)
        case .image(let title, let url): Picture(title: title, url: url)
        case .rule: Rectangle().fill(Color.hairline).frame(height: 1).padding(.vertical, 4)
        }
    }

    private func prose(_ text: AttributedString, _ font: Font, _ weight: Font.Weight = .regular) -> some View {
        Text(text).font(font.weight(weight)).lineSpacing(3).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    // A table is the one thing that has a width of its own, so it scrolls while the page around it stays.
    private func table(_ rows: [[AttributedString]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { column in
                            Text(rows[row][column]).font(.footnote.weight(row == 0 ? .semibold : .regular))
                                .frame(maxWidth: 240, alignment: .leading)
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
            Text(Self.highlight(code, language)).font(.caption.monospaced()).lineSpacing(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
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
