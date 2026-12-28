import AppKit

// One piece of a document that is laid out by itself: a paragraph, a line of code or a row of a table.
struct Leaf: @unchecked Sendable {
    enum Kind: Hashable, Sendable {
        case text, code, row, rule, image
        case heading(Int)
    }

    var kind = Kind.text
    var text = NSAttributedString()
    var cells: [NSAttributedString] = []
    var alignments: [NSTextAlignment] = []
    var marker = ""
    var depth = 0
    var quotes: [Int] = []
    var group = 0
    var lines: ClosedRange<Int>?
    var style: NSParagraphStyle?
    var isHeader = false
    var picture: CGImage?

    private(set) var plain = ""
    private(set) var key = 0

    // The number of an ordered item follows from its place, so it does not tell items apart. A ticked box does.
    mutating func seal() {
        if kind == .row {
            let joined = NSMutableAttributedString()
            for (index, cell) in cells.enumerated() {
                if index > 0 { joined.append(NSAttributedString(string: "\t")) }
                joined.append(cell)
            }
            text = joined
        }
        plain = text.string
        var hasher = Hasher()
        hasher.combine(kind)
        hasher.combine(plain)
        hasher.combine(depth)
        hasher.combine(quotes.count)
        hasher.combine(marker.last == "." ? "." : marker)
        if kind != .code {
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
                hasher.combine(range.length)
                if let font = attributes[.font] as? NSFont {
                    hasher.combine(font.fontDescriptor.symbolicTraits.rawValue)
                    hasher.combine(font.pointSize)
                }
                hasher.combine((attributes[.link] as? URL)?.absoluteString)
                hasher.combine(attributes[.strikethroughStyle] as? Int)
            }
        }
        key = hasher.finalize()
    }
}

enum Writing {
    static let size: CGFloat = 15

    static func font(bold: Bool = false, italic: Bool = false, code: Bool = false, size: CGFloat = size) -> NSFont {
        let weight = bold ? NSFont.Weight.semibold : .regular
        let font =
            code
            ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: weight) : .systemFont(ofSize: size, weight: weight)
        guard italic else { return font }
        let traits = font.fontDescriptor.symbolicTraits.union(.italic)
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
    }

    static func heading(_ level: Int) -> CGFloat { size + [11, 6, 3, 1][safe: level - 1, or: 0] }

    static func isIdeograph(_ unit: UInt16) -> Bool {
        (0x3040...0x30FF).contains(unit) || (0x3400...0x9FFF).contains(unit) || (0xAC00...0xD7A3).contains(unit)
            || (0xF900...0xFAFF).contains(unit)
    }

    // MARK: Markdown

    static func markdown(_ source: String, pictures: [String: CGImage] = [:]) -> [Leaf] {
        var lines = source.replacing("\r\n", with: "\n").components(separatedBy: "\n")
        var leaves: [Leaf] = []
        if let end = matter(in: lines) {
            leaves = code(Array(lines[1..<end]), language: "yaml", group: -1, first: 2)
            for index in 0...end { lines[index] = "" }
        }
        var options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        options.appliesSourcePositionAttributes = true
        let text = lines.joined(separator: "\n")
        let parsed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        var pieces: [Piece] = []
        for run in parsed.runs {
            let path = run.presentationIntent?.components ?? []
            let place = run.markdownSourcePosition
            let piece = Piece(
                path: path, text: String(parsed[run.range].characters), intent: run.inlinePresentationIntent ?? [],
                link: run.link, image: run.imageURL, lines: place.map { $0.startLine...max($0.startLine, $0.endLine) })
            if let first = pieces.first, first.path.first?.identity != path.first?.identity || path.isEmpty {
                leaves += read(pieces, lines, pictures)
                pieces = []
            }
            pieces.append(piece)
        }
        if !pieces.isEmpty { leaves += read(pieces, lines, pictures) }
        return rows(leaves)
    }

    private struct Piece {
        let path: [PresentationIntent.IntentType]
        let text: String
        let intent: InlinePresentationIntent
        let link, image: URL?
        let lines: ClosedRange<Int>?
    }

    private static func matter(in lines: [String]) -> Int? {
        guard lines.first == "---" else { return nil }
        return lines.prefix(200).dropFirst().firstIndex { $0 == "---" || $0 == "..." }.flatMap { $0 > 1 ? $0 : nil }
    }

    private static func read(_ pieces: [Piece], _ source: [String], _ pictures: [String: CGImage]) -> [Leaf] {
        guard let first = pieces.first else { return [] }
        guard let kind = first.path.first?.kind else {
            return pieces.flatMap { html($0.text, first: $0.lines?.lowerBound, pictures) }
        }
        var leaf = Leaf()
        for piece in pieces {
            guard let lines = piece.lines else { continue }
            leaf.lines =
                min(
                    lines.lowerBound, leaf.lines?.lowerBound ?? .max)...max(
                    lines.upperBound, leaf.lines?.upperBound ?? 0)
        }
        var isMarked = false
        for (index, step) in first.path.enumerated() {
            switch step.kind {
            case .blockQuote: leaf.quotes.insert(step.identity, at: 0)
            case .listItem(let ordinal):
                leaf.depth += 1
                guard !isMarked else { continue }
                isMarked = true
                leaf.group = step.identity
                if case .orderedList? = first.path[safe: index + 1]?.kind {
                    leaf.marker = "\(ordinal)."
                } else {
                    leaf.marker = "•"
                }
            default: continue
            }
        }
        switch kind {
        case .thematicBreak:
            leaf.kind = .rule
            leaf.lines = nil
            leaf.seal()
            return [leaf]
        case .codeBlock(let language):
            let start = leaf.lines?.lowerBound
            let isFenced = start.flatMap { source[safe: $0 - 1] }.map {
                $0.contains("```") || $0.contains("~~~")
            }
            var lines = pieces.map(\.text).joined().components(separatedBy: "\n")
            if lines.count > 1, lines.last == "" { lines.removeLast() }
            return code(
                lines, language: language ?? "", group: first.path[0].identity,
                first: start.map { isFenced == true ? $0 + 1 : $0 }, like: leaf)
        case .header(let level):
            leaf.kind = .heading(level)
            leaf.text = inline(pieces, size: heading(level), bold: true)
        case .tableCell(let column):
            leaf.kind = .row
            leaf.group = first.path[safe: 2]?.identity ?? 0
            if case .tableHeaderRow? = first.path[safe: 1]?.kind { leaf.isHeader = true }
            guard case .table(let columns)? = first.path[safe: 2]?.kind else { return [] }
            leaf.alignments = columns.map { [.center: .center, .right: .right][$0.alignment] ?? .left }
            leaf.cells = Array(repeating: NSAttributedString(), count: columns.count)
            if column < columns.count { leaf.cells[column] = inline(pieces, size: size - 1, bold: leaf.isHeader) }
            leaf.depth = first.path[1].identity
            return [leaf]
        default:
            let images = pieces.filter { $0.image != nil }
            if !images.isEmpty, pieces.allSatisfy({ $0.image != nil || $0.text.allSatisfy(\.isWhitespace) }) {
                return images.map { figure($0.image, title: $0.text, link: $0.link, pictures, like: leaf) }
            }
            leaf.text = inline(pieces, size: size)
        }
        if !leaf.marker.isEmpty, let box = ["[ ] ": "☐", "[x] ": "☑", "[X] ": "☑"][String(leaf.text.string.prefix(4))] {
            let text = NSMutableAttributedString(attributedString: leaf.text)
            text.deleteCharacters(in: NSRange(location: 0, length: 4))
            (leaf.text, leaf.marker) = (text, box)
        }
        leaf.seal()
        return [leaf]
    }

    // Cells arrive one by one. Those of a row become one leaf, and only the first paragraph of an item keeps its mark.
    private static func rows(_ leaves: [Leaf]) -> [Leaf] {
        var result: [Leaf] = []
        var marked: Int?
        for var leaf in leaves {
            guard leaf.kind == .row, leaf.plain.isEmpty else {
                if !leaf.marker.isEmpty {
                    if marked == leaf.group { leaf.marker = "" } else { marked = leaf.group }
                    leaf.group = 0
                    leaf.seal()
                }
                result.append(leaf)
                continue
            }
            if let last = result.last, last.kind == .row, last.group == leaf.group, last.depth == leaf.depth {
                for (index, cell) in leaf.cells.enumerated() where cell.length > 0 {
                    result[result.count - 1].cells[index] = cell
                }
            } else {
                result.append(leaf)
            }
        }
        return result.map { leaf in
            guard leaf.kind == .row else { return leaf }
            var row = leaf
            row.depth = 0
            row.seal()
            return row
        }
    }

    private static func inline(_ pieces: [Piece], size: CGFloat, bold: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, piece) in pieces.enumerated() {
            var text = piece.text
            if piece.intent.contains(.softBreak) {
                let next = pieces[safe: index + 1]?.text.utf16.first
                let last = result.length > 0 ? (result.string as NSString).character(at: result.length - 1) : nil
                let isJoined = last.map(isIdeograph) == true && next.map(isIdeograph) == true
                text = isJoined ? "" : " "
            } else if piece.intent.contains(.lineBreak) {
                text = "\u{2028}"
            } else if piece.intent.contains(.inlineHTML) {
                guard text.lowercased().hasPrefix("<br") else { continue }
                text = "\u{2028}"
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(
                    bold: bold || piece.intent.contains(.stronglyEmphasized),
                    italic: piece.intent.contains(.emphasized), code: piece.intent.contains(.code), size: size),
                .foregroundColor: piece.image == nil ? Theme.text : Theme.secondary,
            ]
            if piece.intent.contains(.code) { attributes[.backgroundColor] = Theme.hover }
            if piece.intent.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            if let link = piece.link ?? piece.image { attributes[.link] = link }
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        return result
    }

    private static func figure(
        _ image: URL?, title: String, link: URL?, _ pictures: [String: CGImage], like model: Leaf
    ) -> Leaf {
        var leaf = model
        leaf.picture = image.flatMap { pictures[$0.relativeString] }
        leaf.kind = leaf.picture == nil ? .text : .image
        let name = title.isEmpty ? image?.lastPathComponent ?? "Image" : title
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(size: size - 1), .foregroundColor: Theme.secondary,
        ]
        if let target = link ?? image { attributes[.link] = target }
        leaf.text = NSAttributedString(string: name, attributes: attributes)
        leaf.seal()
        return leaf
    }

    static func code(_ lines: [String], language: String, group: Int, first: Int?, like model: Leaf = Leaf()) -> [Leaf]
    {
        let diff = Diff(file: lines.joined(separator: "\n"), path: "code." + Diff.fileExtension(of: language))
        return lines.enumerated().map { index, line in
            let text = NSMutableAttributedString(
                string: line, attributes: [.font: font(code: true), .foregroundColor: Theme.text])
            if let source = diff.lines[safe: index] {
                for span in diff.spans[source.spans] where Int(span.end) <= text.length {
                    text.addAttribute(
                        .foregroundColor, value: Theme.color(span.token),
                        range: NSRange(location: Int(span.start), length: Int(span.end - span.start)))
                }
            }
            var leaf = model
            (leaf.kind, leaf.text, leaf.group) = (.code, text, group)
            leaf.marker = ""
            leaf.lines = first.map { $0 + index...$0 + index }
            leaf.seal()
            return leaf
        }
    }

    private static func html(_ source: String, first: Int?, _ pictures: [String: CGImage]) -> [Leaf] {
        var leaves: [Leaf] = []
        let bare = source.replacing(/<!--[\s\S]*?-->/) {
            String(repeating: "\n", count: $0.output.filter { $0 == "\n" }.count)
        }
        for (index, line) in bare.components(separatedBy: "\n").enumerated() {
            var model = Leaf()
            model.lines = first.map { $0 + index...$0 + index }
            for tag in line.matches(of: /<img\b[^>]*>/.ignoresCase()) {
                func value(_ name: String) -> String? {
                    guard let pattern = try? Regex("\\b\(name)\\s*=\\s*[\"']([^\"']*)[\"']").ignoresCase(),
                        let found = tag.output.firstMatch(of: pattern)
                    else { return nil }
                    return found.output[1].substring.map(String.init)
                }
                leaves.append(
                    figure(
                        value("src").flatMap(URL.init(string:)), title: value("alt") ?? "", link: nil, pictures,
                        like: model))
            }
            let words = plain(line)
            guard !words.isEmpty else { continue }
            var leaf = model
            leaf.text = NSAttributedString(
                string: words,
                attributes: [
                    .font: font(bold: line.lowercased().contains("<summary")), .foregroundColor: Theme.text,
                ])
            leaf.seal()
            leaves.append(leaf)
        }
        return leaves
    }

    private static func plain(_ html: String) -> String {
        var text = html.replacing(/<[^>]*>/, with: "")
        for (name, character) in ["nbsp": " ", "lt": "<", "gt": ">", "quot": "\"", "#39": "'", "amp": "&"] {
            text = text.replacing("&\(name);", with: character)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    // The addresses of the images a document shows that belong to its repository.
    static func pictures(in source: String) -> [String] {
        var found: [String] = []
        let marks = source.matches(of: /!\[[^\]]*\]\(\s*<?([^)\s>]+)/).map { String($0.output.1) }
        let tags = source.matches(of: /<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["']/.ignoresCase()).map {
            String($0.output.1)
        }
        for address in marks + tags where !found.contains(address) && !address.contains(":") && !address.hasPrefix("//")
        {
            found.append(address)
        }
        return found
    }

    // The place in the repository an address in a document points to.
    static func resolve(_ address: String, from path: String) -> String? {
        let bare = String(address.prefix { $0 != "#" && $0 != "?" })
        guard !bare.isEmpty, !bare.contains(":"), !bare.hasPrefix("//") else { return nil }
        let name = bare.removingPercentEncoding ?? bare
        var parts = name.hasPrefix("/") ? [] : path.split(separator: "/").dropLast().map(String.init)
        for part in name.split(separator: "/") {
            switch part {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(String(part))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    // MARK: Rich text

    struct Unreadable: LocalizedError { var errorDescription: String? { "This document could not be read." } }

    // The words and their emphasis, set in the type of the reader. Sizes keep their proportions.
    static func rich(_ data: Data) throws -> [Leaf] {
        guard let source = NSAttributedString(rtf: data, documentAttributes: nil) else { throw Unreadable() }
        let whole = NSRange(location: 0, length: source.length)
        var sizes: [CGFloat: Int] = [:]
        source.enumerateAttribute(.font, in: whole) { value, range, _ in
            if let font = value as? NSFont { sizes[font.pointSize, default: 0] += range.length }
        }
        let body = sizes.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? 12
        let scale = size / body
        let text = source.string as NSString
        var leaves: [Leaf] = []
        var table: (id: ObjectIdentifier, row: Int)?
        var cursor = 0
        while cursor < text.length {
            let full = text.paragraphRange(for: NSRange(location: cursor, length: 0))
            cursor = NSMaxRange(full)
            var range = full
            while range.length > 0, [10, 13, 12, 0x2029].contains(text.character(at: NSMaxRange(range) - 1)) {
                range.length -= 1
            }
            let style = source.attribute(.paragraphStyle, at: full.location, effectiveRange: nil) as? NSParagraphStyle
            let words = restyled(source.attributedSubstring(from: range), scale: scale)
            if let cell = style?.textBlocks.last as? NSTextTableBlock {
                let id = ObjectIdentifier(cell.table)
                if table?.id != id || table?.row != cell.startingRow {
                    var leaf = Leaf()
                    leaf.kind = .row
                    leaf.group = id.hashValue
                    leaf.cells = Array(repeating: NSAttributedString(), count: max(cell.table.numberOfColumns, 1))
                    leaf.alignments = Array(repeating: .left, count: leaf.cells.count)
                    leaves.append(leaf)
                    table = (id, cell.startingRow)
                }
                let index = leaves.count - 1
                guard cell.startingColumn < leaves[index].cells.count else { continue }
                let content = NSMutableAttributedString(attributedString: leaves[index].cells[cell.startingColumn])
                if content.length > 0, words.length > 0 { content.append(NSAttributedString(string: "\u{2028}")) }
                content.append(words)
                leaves[index].cells[cell.startingColumn] = content
                leaves[index].alignments[cell.startingColumn] = style?.alignment ?? .left
                continue
            }
            table = nil
            guard words.string.contains(where: { !$0.isWhitespace }) else { continue }
            var leaf = Leaf()
            leaf.text = words
            leaf.style = style.map { shaped($0, scale: scale) }
            leaves.append(leaf)
        }
        return leaves.map { leaf in
            var leaf = leaf
            leaf.seal()
            return leaf
        }
    }

    private static func shaped(_ style: NSParagraphStyle, scale: CGFloat) -> NSParagraphStyle {
        let result = NSMutableParagraphStyle()
        result.alignment = style.alignment
        result.headIndent = max(0, style.headIndent * scale)
        result.firstLineHeadIndent = max(0, style.firstLineHeadIndent * scale)
        result.tabStops = style.tabStops.map { NSTextTab(textAlignment: $0.alignment, location: $0.location * scale) }
        return result
    }

    private static func restyled(_ text: NSAttributedString, scale: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text.string)
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            let old = attributes[.font] as? NSFont
            let traits = old?.fontDescriptor.symbolicTraits ?? []
            let isCode = traits.contains(.monoSpace)
            let points = ((old?.pointSize ?? size / scale) * scale * 2).rounded() / 2
            var fresh: [NSAttributedString.Key: Any] = [
                .font: font(
                    bold: traits.contains(.bold), italic: traits.contains(.italic), code: isCode,
                    size: isCode ? points + 1 : points),
                .foregroundColor: legible(attributes[.foregroundColor] as? NSColor),
            ]
            for key in [NSAttributedString.Key.strikethroughStyle, .underlineStyle, .superscript] {
                fresh[key] = attributes[key]
            }
            if let link = attributes[.link] {
                fresh[.link] = link as? URL ?? (link as? String).flatMap(URL.init(string:))
            }
            result.addAttributes(fresh, range: range)
        }
        return result
    }

    // Colours were chosen for white paper. Greys give way to the ink of the reader, and others lighten in the dark.
    private static func legible(_ color: NSColor?) -> NSColor {
        guard let color = color?.usingColorSpace(.sRGB), color.saturationComponent > 0.15 else { return Theme.text }
        let bright = color.blended(withFraction: 0.45, of: .white) ?? color
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? bright : color }
    }
}

extension Diff {
    private static let names = [
        "typescript": "ts", "javascript": "js", "python": "py", "bash": "sh", "shell": "sh", "console": "sh",
        "golang": "go", "rust": "rs", "ruby": "rb", "kotlin": "kt", "csharp": "cs", "c++": "cpp",
    ]

    static func fileExtension(of language: String) -> String {
        let name = language.lowercased()
        return names[name] ?? name
    }
}
