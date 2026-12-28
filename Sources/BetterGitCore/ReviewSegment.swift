import Foundation

package struct ReviewSegment: Codable, Equatable, Hashable, Sendable {
    package let side: Side
    package let line, endLine, start, end: Int
    package let quote, explanation: String
    package var related: ReviewLink?

    package init(side: Side, line: Int, endLine: Int, start: Int, end: Int, quote: String, explanation: String) {
        self.side = side
        self.line = line
        self.endLine = endLine
        self.start = start
        self.end = end
        self.quote = quote
        self.explanation = explanation
    }

    static func resolve(
        quote: String, explanation: String, in patch: String, visible: String, side: Side?, line: Int?, within: String?
    ) -> ReviewSegment? {
        guard !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !explanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !quote.hasPrefix("\n"), !quote.hasSuffix("\n"), !visible.isEmpty
        else { return nil }
        // The 48 KB excerpt scan may end in a number. Keep its following bytes for token boundaries.
        let raw = String(decoding: patch.utf8.prefix(65_536), as: UTF8.self) as NSString
        let window = raw.range(of: visible, options: .literal)
        guard window.location != NSNotFound, raw.range(of: visible, options: [.literal, .backwards]) == window else {
            return nil
        }
        let parts = quote.components(separatedBy: "\n")
        let numeric = parts.count == 1 && quote.first?.isNumber == true && quote.last?.isNumber == true
        var found: ReviewSegment?
        for choice in side.map({ [$0] }) ?? [.left, .right] {
            let rows = rows(in: raw, visible: window, side: choice)
            for (index, first) in rows.enumerated() where line == nil || first.number == line {
                guard parts.count <= rows.count - index else { break }
                let slice = rows[index..<(index + parts.count)]
                let last = rows[slice.endIndex - 1]
                guard first.hunk == last.hunk else { continue }
                var from = 0
                while from < first.text.length {
                    let span = first.text.range(
                        of: parts[0], options: .literal,
                        range: NSRange(location: from, length: first.text.length - from))
                    if span.location == NSNotFound { break }
                    from = span.location + 1
                    let end = parts.count == 1 ? span.upperBound : parts[parts.count - 1].utf16.count
                    guard window.location <= first.origin + span.location, last.origin + end <= window.upperBound,
                        !numeric || first.isNumberToken(span),
                        first.matches(within, around: span, visible: window),
                        parts.count == 1 || (span.upperBound == first.text.length && matchesTail(parts, in: slice)),
                        slice.contains(where: \.changed)
                    else { continue }
                    guard found == nil else { return nil }
                    found = ReviewSegment(
                        side: choice, line: first.number, endLine: last.number, start: span.location, end: end,
                        quote: quote, explanation: explanation)
                }
            }
        }
        return found
    }

    private static func matchesTail(_ parts: [String], in rows: ArraySlice<Row>) -> Bool {
        for i in parts.indices.dropFirst() {
            let text = rows[rows.startIndex + i].text
            let isLast = i == parts.count - 1
            if !isLast && text.length != parts[i].utf16.count { return false }
            if !parts[i].isEmpty && text.range(of: parts[i], options: [.literal, .anchored]).location != 0 {
                return false
            }
        }
        return true
    }

    private struct Row {
        let hunk, number, origin: Int
        let changed: Bool
        let text: NSString

        func matches(_ within: String?, around span: NSRange, visible: NSRange) -> Bool {
            guard let within else { return true }
            let size = within.utf16.count
            guard size >= span.length else { return false }
            let start = max(0, visible.location - origin, span.upperBound - size)
            let end = min(text.length, visible.upperBound - origin, span.location + size)
            guard end - start >= size else { return false }
            return text.range(of: within, options: .literal, range: NSRange(location: start, length: end - start))
                .location != NSNotFound
        }

        func isNumberToken(_ span: NSRange) -> Bool {
            func attached(_ index: Int, step: Int) -> Bool {
                guard index >= 0, index < text.length, let scalar = UnicodeScalar(text.character(at: index)) else {
                    return false
                }
                if scalar == "." {
                    let next = index + step
                    return next >= 0 && next < text.length && (48...57).contains(text.character(at: next))
                }
                return scalar == "_" || CharacterSet.alphanumerics.contains(scalar)
            }
            return !attached(span.location - 1, step: -1) && !attached(span.upperBound, step: 1)
        }
    }

    // Resolve against the original hunk coordinates even when only its middle was sent to the model.
    private static func rows(in raw: NSString, visible: NSRange, side: Side) -> [Row] {
        var result: [Row] = []
        var old = 0..<0
        var new = 0..<0
        var offset = 0
        var hunk = 0
        while offset < visible.upperBound {
            let newline = raw.range(of: "\n", range: NSRange(location: offset, length: raw.length - offset))
            var end = newline.location == NSNotFound ? raw.length : newline.location
            let start = offset
            offset = end + 1
            if end > start, raw.character(at: end - 1) == 13 { end -= 1 }
            guard end > start, let marker = UnicodeScalar(raw.character(at: start)) else { continue }
            if marker == "@" {
                let header = raw.substring(with: NSRange(location: start, length: end - start))
                    .split(separator: " ", maxSplits: 3)
                guard header.count == 4, header[0] == "@@", header[3].hasPrefix("@@"),
                    let left = range(header[1], "-"), let right = range(header[2], "+")
                else { return [] }
                old = left
                new = right
                hunk += 1
                continue
            }
            guard !old.isEmpty || !new.isEmpty, marker != "\\" else { continue }
            let left = marker == "-" || marker == " "
            let right = marker == "+" || marker == " "
            guard left || right, !left || !old.isEmpty, !right || !new.isEmpty else { return [] }
            if end > visible.location, side == .left ? left : right {
                result.append(
                    Row(
                        hunk: hunk, number: side == .left ? old.lowerBound : new.lowerBound, origin: start + 1,
                        changed: marker != " ",
                        text: raw.substring(with: NSRange(location: start + 1, length: end - start - 1)) as NSString))
            }
            if left { old = old.dropFirst() }
            if right { new = new.dropFirst() }
        }
        return result
    }

    private static func range(_ field: Substring, _ sign: Character) -> Range<Int>? {
        let values = field.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
        guard field.first == sign, (1...2).contains(values.count), let start = Int(values[0]), start >= 0,
            let count = values.count == 2 ? Int(values[1]) : 1, count >= 0, start > 0 || count == 0,
            start <= Int.max - count
        else { return nil }
        return start..<(start + count)
    }
}
