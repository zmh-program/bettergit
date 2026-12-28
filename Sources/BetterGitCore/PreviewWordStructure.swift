import AppKit

struct PreviewWordStructure {
    let document: Data
    let numbering: Data?

    // textutil keeps inline runs but discards paragraph styles and generated list markers.
    func restore(in value: NSMutableAttributedString) throws {
        guard let root = Self.root(document),
            let paragraphs = try? root.nodes(forXPath: "w:body//w:p") as? [XMLElement],
            !paragraphs.isEmpty, paragraphs.count <= 10_000
        else { return }
        let text = value.string as NSString
        let rules = numbering.flatMap(Self.root).map(Self.rules) ?? [:]
        var counts: [String: Int] = [:]
        let output = NSMutableAttributedString()
        var cursor = 0
        for paragraph in paragraphs {
            try Task.checkCancellation()
            guard cursor < text.length else { return }
            let range = text.paragraphRange(for: NSRange(location: cursor, length: 0))
            cursor = NSMaxRange(range)
            let line = NSMutableAttributedString(attributedString: value.attributedSubstring(from: range))
            let visible = line.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let properties = paragraph.child("pPr"), !visible.isEmpty,
                visible == paragraph.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            {
                let style = properties.child("pStyle")?.val?.lowercased() ?? ""
                if let size = Self.headingSize(style) {
                    Self.emphasize(line, size: size)
                }
                if let rule = Self.list(style, properties.child("numPr"), rules) {
                    let index = counts[rule.key, default: rule.start]
                    counts[rule.key] = index + 1
                    let marker = rule.bullet ? "• " : "\(index). "
                    let alreadyMarked = visible.range(of: #"^(?:[•◦‣▪●○]|[0-9]+[.)]\s)"#, options: .regularExpression)
                    if alreadyMarked == nil {
                        let prefix = String(repeating: "\u{2003}", count: rule.depth) + marker
                        line.insert(
                            NSAttributedString(string: prefix, attributes: line.attributes(at: 0, effectiveRange: nil)),
                            at: 0)
                    }
                }
            }
            output.append(line)
        }
        guard cursor == text.length, output.length <= 1_000_000 else { return }
        value.setAttributedString(output)
    }

    private static func root(_ data: Data) -> XMLElement? {
        guard !data.contains(0), data.range(of: Data("<!DOCTYPE".utf8)) == nil,
            data.lazy.filter({ $0 == 60 }).prefix(80_000).count < 80_000
        else { return nil }
        return try? XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever).rootElement()
    }

    private static func headingSize(_ style: String) -> CGFloat? {
        if style == "title" { return 26 }
        guard style.hasPrefix("heading"), let level = Int(style.dropFirst(7)), (1...9).contains(level) else {
            return nil
        }
        return [20, 16, 14, 13, 12][min(level, 5) - 1]
    }

    private static func emphasize(_ line: NSMutableAttributedString, size: CGFloat) {
        line.enumerateAttribute(.font, in: NSRange(location: 0, length: line.length)) { value, range, _ in
            guard let old = value as? NSFont else { return }
            let descriptor = old.fontDescriptor.withSymbolicTraits(old.fontDescriptor.symbolicTraits.union(.bold))
            let points = max(old.pointSize, size)
            line.addAttribute(
                .font, value: NSFont(descriptor: descriptor, size: points) ?? .boldSystemFont(ofSize: points),
                range: range)
        }
    }

    private struct Rule {
        let key: String
        let depth: Int
        let bullet: Bool
        let start: Int
    }

    private static func list(_ style: String, _ num: XMLElement?, _ rules: [String: Rule]) -> Rule? {
        if let id = num?.child("numId")?.val {
            guard id != "0" else { return nil }
            let depth = num?.child("ilvl")?.val ?? "0"
            if let rule = rules[id + ":" + depth] { return rule }
        }
        let bullet = style.hasPrefix("listbullet")
        guard bullet || style.hasPrefix("listnumber") else { return nil }
        let suffix = style.dropFirst(10)
        guard let depth = suffix.isEmpty ? 1 : Int(suffix), (1...9).contains(depth) else { return nil }
        return Rule(key: style, depth: depth - 1, bullet: bullet, start: 1)
    }

    private static func rules(_ root: XMLElement) -> [String: Rule] {
        var levels: [String: ArraySlice<XMLElement>] = [:]
        for abstract in root.elements(forName: "w:abstractNum") {
            if let id = abstract.attribute(forName: "w:abstractNumId")?.stringValue {
                levels[id] = abstract.elements(forName: "w:lvl").prefix(9)
            }
        }
        var result: [String: Rule] = [:]
        for list in root.elements(forName: "w:num").prefix(1024) {
            guard let id = list.attribute(forName: "w:numId")?.stringValue,
                let abstract = list.child("abstractNumId")?.val, let definition = levels[abstract]
            else { continue }
            let overrides = list.elements(forName: "w:lvlOverride").prefix(9)
            for level in definition {
                guard let ordinal = level.attribute(forName: "w:ilvl")?.stringValue, let depth = Int(ordinal),
                    (0...8).contains(depth), let format = level.child("numFmt")?.val,
                    format == "decimal" || format == "bullet"
                else { continue }
                let override = overrides.first { $0.attribute(forName: "w:ilvl")?.stringValue == ordinal }
                let start = Int(override?.child("startOverride")?.val ?? level.child("start")?.val ?? "1") ?? 1
                let key = id + ":" + ordinal
                result[key] = Rule(
                    key: key, depth: depth, bullet: format == "bullet", start: min(999_999, max(0, start)))
            }
        }
        return result
    }
}

extension XMLElement {
    fileprivate func child(_ name: String) -> XMLElement? { elements(forName: "w:" + name).first }
    fileprivate var val: String? { attribute(forName: "w:val")?.stringValue }
}
