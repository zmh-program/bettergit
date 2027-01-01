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
    }

    private static let cache = NSCache<NSString, Entry>()
    private final class Entry {
        let nodes: [Node]
        init(_ nodes: [Node]) { self.nodes = nodes }
    }

    let nodes: [Node]

    // The first line of prose without its markup, for a one-line preview.
    var opening: String { Self.line(nodes) ?? "" }

    private static func line(_ nodes: [Node]) -> String? {
        for node in nodes {
            let prose: String? =
                switch node {
                case .text(let text), .heading(_, let text): String(text.characters)
                case .code(let text, _), .image(let text, _): text
                case .quote(let content, _), .details(_, let content): line(content)
                case .list(let items): items.lazy.compactMap { line($0.content) }.first
                case .table(let rows): rows.first?.first.map { String($0.characters) }
                case .rule: nil
                }
            let lines = prose?.split(whereSeparator: \.isNewline).lazy.map { $0.split(whereSeparator: \.isWhitespace) }
            if let words = lines?.first(where: { !$0.isEmpty }) { return words.joined(separator: " ") }
        }
        return nil
    }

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
            stack[stack.count - 1].nodes.append(
                contentsOf: node(piece.path[depth].kind, pieces[index..<end], depth: depth))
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
            guard pieces.contains(where: { $0.image == nil && !$0.string.allSatisfy(\.isWhitespace) }) else {
                return pieces.compactMap { piece in piece.image.map { .image(piece.string, $0) } }
            }
            return [.text(inline(pieces))]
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
        pieces.chunked { $0.path[safe: depth]?.identity == $1.path[safe: depth]?.identity }
    }

    private static func inline(_ pieces: some Sequence<Piece>) -> AttributedString {
        var result = AttributedString()
        for piece in pieces {
            var text = piece.text
            text.presentationIntent = nil
            if piece.image != nil {
                text.foregroundColor = .muted
                text.imageURL = nil
            }
            if piece.intent.contains(.softBreak) || piece.intent.contains(.lineBreak) {
                text = AttributedString("\n")
            } else if piece.intent.contains(.inlineHTML) {
                guard piece.string.lowercased().hasPrefix("<br") else { continue }
                text = AttributedString("\n")
            }
            if piece.intent.contains(.code) { text.backgroundColor = Color(nsColor: Theme.hover) }
            result += text
        }
        while let first = result.characters.first, first.isWhitespace { result.characters.removeFirst() }
        return result
    }

    private static func html(_ source: String, _ stack: inout [(title: String, nodes: [Node])]) {
        var rest = source[...]
        var text = ""
        func strip(_ value: some StringProtocol) -> String {
            String(value).replacing(/<[^>]*>/, with: "").replacing("&nbsp;", with: " ").replacing("&lt;", with: "<")
                .replacing("&gt;", with: ">")
                .replacing("&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func flush() {
            let content = strip(text)
            if !content.isEmpty { stack[stack.count - 1].nodes.append(.text(AttributedString(content))) }
            text = ""
        }
        while let match = rest.firstMatch(of: /<(\/?)(details|summary)\b[^>]*>/.ignoresCase()) {
            text += rest[..<match.range.lowerBound]
            rest = rest[match.range.upperBound...]
            let isClosing = !match.1.isEmpty
            if match.2.lowercased() == "summary" {
                if !isClosing {
                    let end = rest.firstMatch(of: /<\/summary>/.ignoresCase())?.range ?? rest.endIndex..<rest.endIndex
                    if stack.count > 1 { stack[stack.count - 1].title = strip(rest[..<end.lowerBound]) }
                    rest = rest[end.upperBound...]
                }
                continue
            }
            flush()
            if !isClosing {
                stack.append(("Details", []))
            } else if stack.count > 1 {
                let last = stack.removeLast()
                stack[stack.count - 1].nodes.append(.details(last.title, last.nodes))
            }
        }
        text += rest
        flush()
    }
}

extension Collection {
    fileprivate func chunked(by belongs: (Element, Element) -> Bool) -> [SubSequence] {
        var result: [SubSequence] = []
        var start = startIndex
        while start < endIndex {
            var end = index(after: start)
            while end < endIndex, belongs(self[start], self[end]) { end = index(after: end) }
            result.append(self[start..<end])
            start = end
        }
        return result
    }
}

struct MarkdownView: View {
    private let nodes: [Markdown.Node]
    private let limit: Int?

    init(_ source: String, limit: Int? = nil) {
        nodes = Markdown(source).nodes
        self.limit = limit
    }

    static func isLong(_ source: String, limit: Int) -> Bool { Markdown(source).nodes.count > limit }

    var body: some View { NodeStack(nodes: limit.map { Array(nodes.prefix($0)) } ?? nodes) }
}

private struct NodeStack: View {
    let nodes: [Markdown.Node]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(nodes.indices, id: \.self) { NodeView(node: nodes[$0]) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NodeView: View {
    @Environment(Preferences.self) private var preferences
    let node: Markdown.Node

    var body: some View {
        let size = preferences.fontSize
        switch node {
        case .text(let text): prose(text, size: size)
        case .heading(let level, let text):
            prose(text, size: size + [6, 4, 2][safe: level - 1, or: 0], weight: .semibold).padding(.top, 4)
        case .code(let code, let language): CodeBlock(code: code, language: language)
        case .quote(let nodes, let title):
            VStack(alignment: .leading, spacing: 8) {
                if let title {
                    let isWarning = title == "Warning" || title == "Caution"
                    Text(title).font(.system(size: size, weight: .semibold))
                        .foregroundStyle(isWarning ? Color(nsColor: Theme.warning) : .ink)
                }
                NodeStack(nodes: nodes).foregroundStyle(title == nil ? Color.muted : .ink)
            }
            .padding(.leading, 12)
            .overlay(alignment: .leading) { Capsule().fill(Color.hairline).frame(width: 3) }
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(items.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(items[index].marker).font(.system(size: size)).foregroundStyle(Color.muted)
                            .frame(minWidth: 14, alignment: .trailing)
                        NodeStack(nodes: items[index].content)
                    }
                }
            }
        case .table(let rows): table(rows, size: size)
        case .details(let title, let nodes): Details(title: title, nodes: nodes)
        case .image(let title, let url):
            Link(destination: url) { Label(title.isEmpty ? "Image" : title, systemImage: "photo") }
                .font(.system(size: size - 1))
        case .rule: Rectangle().fill(Color.hairline).frame(height: 1).padding(.vertical, 4)
        }
    }

    private func prose(_ text: AttributedString, size: CGFloat, weight: Font.Weight = .regular) -> some View {
        PlatedText(text).font(.system(size: size, weight: weight)).lineSpacing(4).textSelection(.enabled).fixedSize(
            horizontal: false, vertical: true)
    }

    private func table(_ rows: [[AttributedString]], size: CGFloat) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 8) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row].indices, id: \.self) {
                        prose(rows[row][$0], size: size - 1, weight: row == 0 ? .semibold : .regular)
                    }
                }
                if row < rows.count - 1 {
                    Rectangle().fill(Color.hairline).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                }
            }
        }
    }
}

private struct Details: View {
    @Environment(Preferences.self) private var preferences
    @State private var isExpanded = false
    let title: String
    let nodes: [Markdown.Node]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(
                        .degrees(isExpanded ? 90 : 0))
                    Text(title.isEmpty ? "Details" : title).font(.system(size: preferences.fontSize, weight: .medium))
                        .multilineTextAlignment(.leading)
                }
                .foregroundStyle(Color.muted)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isExpanded { NodeStack(nodes: nodes).padding(.leading, 16) }
        }
    }
}

struct CodeBlock: View {
    @Environment(Preferences.self) private var preferences
    let code: String
    let language: String

    private var isSuggestion: Bool { language == "suggestion" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isSuggestion {
                Text("Suggested change").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.added)
            }
            Text(Self.highlight(code, language))
                .font(.system(size: preferences.fontSize - 1, design: .monospaced))
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: isSuggestion ? Theme.addedRow : Theme.hover).opacity(isSuggestion ? 1 : 0.6),
            in: .rect(cornerRadius: 8, style: .continuous))
    }

    static func highlight(_ code: String, _ language: String) -> AttributedString {
        let name = language.lowercased()
        var result = AttributedString()
        if name == "diff" || name == "patch" {
            for (index, line) in code.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                var text = AttributedString((index > 0 ? "\n" : "") + line)
                if line.hasPrefix("+") { text.foregroundColor = .added }
                if line.hasPrefix("-") { text.foregroundColor = .removed }
                result += text
            }
            return result
        }
        let diff = Diff(file: code, path: "code." + Diff.fileExtension(of: name))
        for (index, line) in diff.lines.enumerated() {
            if index > 0 { result += AttributedString("\n") }
            result += diff.attributed(line)
        }
        return result
    }
}

extension Diff {
    func attributed(_ line: Line) -> AttributedString {
        var result = AttributedString()
        let units = Array(line.text.utf16)
        var cursor = 0
        func append(_ end: Int, _ token: Token?) {
            guard end > cursor else { return }
            var piece = AttributedString(String(decoding: units[cursor..<end], as: UTF16.self))
            if let token { piece.foregroundColor = Color(nsColor: Theme.color(token)) }
            result += piece
            cursor = end
        }
        for span in spans[line.spans] {
            append(Int(span.start), nil)
            append(Int(span.end), span.token)
        }
        append(units.count, nil)
        return result
    }
}

extension Array {
    subscript(safe index: Int, or fallback: Element) -> Element { self[safe: index] ?? fallback }
}
