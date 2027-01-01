import BetterGitCore
import SwiftUI

struct InlineAnnotation {
    let segment: ReviewSegment
    let location: ReviewLocation
}

// Everything that the height of a note depends on, next to the width it is given.
struct AnnotationKey: Hashable {
    let block: ObjectIdentifier
    let segment: ReviewSegment
    let folded: Bool
    let size: CGFloat
    var reach: Canvas.Reach?
}

private func lines(_ line: Int, _ endLine: Int, on side: Side) -> String {
    (side == .left ? "− " : "+ ") + (line == endLine ? "L\(line)" : "L\(line)–\(endLine)")
}

extension Side {
    fileprivate var color: Color { self == .left ? .removed : .added }
}

extension ReviewSegment {
    var reference: String { lines(line, endLine, on: side) }
}

extension ReviewLink {
    var reference: String { lines(line, line + quote.count { $0 == "\n" }, on: side) }
}

// The words of a note. They speak about code, where a star, an underscore or a pair of angle brackets is seldom
// meant as markup, so only what stands between backticks is set as code. A link stays the text it is.
enum NoteText {
    struct Span: Equatable {
        let text: String
        let isCode: Bool
    }

    static func spans(of source: String) -> [Span] {
        let marks = source.ranges(of: /`+/).map { ($0, source[$0].count) }
        var spans: [Span] = []
        var start = source.startIndex
        var index = 0
        func add(_ text: Substring, isCode: Bool = false) {
            if !text.isEmpty { spans.append(Span(text: String(text), isCode: isCode)) }
        }
        // Code ends at as many backticks as it began with. Without them, those that are there are only text.
        while index < marks.count {
            let (open, count) = marks[index]
            guard let end = marks[(index + 1)...].firstIndex(where: { $0.1 == count }) else {
                index += 1
                continue
            }
            add(source[start..<open.lowerBound])
            add(code(source[open.upperBound..<marks[end].0.lowerBound], isFenced: count > 2), isCode: true)
            start = marks[end].0.upperBound
            index = end + 1
        }
        add(source[start...])
        return spans
    }

    // A fence names its language on a line of its own.
    private static func code(_ text: Substring, isFenced: Bool) -> Substring {
        guard isFenced, let line = text.firstIndex(of: "\n") else { return text }
        let body = text[text.index(after: line)...]
        return body.hasSuffix("\n") ? body.dropLast() : body
    }

    static func styled(_ source: String, size: CGFloat) -> AttributedString {
        spans(of: source).reduce(into: AttributedString()) { result, span in
            var text = AttributedString(span.text)
            if span.isCode {
                text.font = .system(size: size - 1, design: .monospaced)
                text.backgroundColor = Color(nsColor: Theme.plate)
            }
            result += text
        }
    }

    // The first paragraph on one line, for where there is only room for that.
    static func opening(of source: String) -> String {
        let line = source.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) } ?? ""
        return spans(of: String(line)).map(\.text).joined().trimmingCharacters(in: .whitespaces)
    }
}

struct InlineReview: View {
    let key: AnnotationKey
    let path: String
    var isNew = false
    // Says whether all notes are meant.
    let toggle: (Bool) -> Void
    let locate: () -> Void
    let follow: () -> Void

    var body: some View { if isNew { card.emerging() } else { card } }

    private var card: some View {
        let mark = key.segment
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Image(systemName: "sparkles").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(nsColor: Theme.attention)).accessibilityHidden(true)
                Text("Agent").fontWeight(.semibold).foregroundStyle(Color.ink)
                Button(action: locate) {
                    Text(mark.reference).font(.system(size: 12.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(mark.side.color)
                }
                .buttonStyle(.plain)
                .help("Highlight the annotated code")
                .fixedSize()
                if key.folded {
                    Button(action: fold) {
                        Text(verbatim: NoteText.opening(of: mark.explanation)).foregroundStyle(Color.muted)
                            .lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                Button(action: fold) {
                    Image(systemName: key.folded ? "chevron.down" : "chevron.up")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.muted)
                        .frame(width: 24, height: 18).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(key.folded ? "Expand Agent note" : "Collapse Agent note")
                .help((key.folded ? "Expand note" : "Collapse note") + ". Hold ⌥ for all notes.")
            }
            .font(.system(size: 13))
            if !key.folded {
                let size = max(14, key.size + 0.5)
                PlatedText(NoteText.styled(mark.explanation, size: size))
                    .font(.system(size: size)).lineSpacing(3)
                    .foregroundStyle(Color.ink).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let link = mark.related, let reach = key.reach {
                    RelatedNote(link: link, name: link.path == path ? nil : link.path, reach: reach, follow: follow)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, key.folded ? 6 : 11)
        .background(Color(nsColor: Theme.attention).opacity(0.055), in: .rect(cornerRadius: 9))
        .padding(.vertical, 7)
    }

    private func fold() { toggle(NSEvent.modifierFlags.contains(.option)) }
}

// Leads from one of two connected notes to the other. The code there says why it is worth the way.
private struct RelatedNote: View {
    let link: ReviewLink
    // The file at the other end, unless it is the same one.
    let name: String?
    let reach: Canvas.Reach
    let follow: () -> Void
    @State private var isHovered = false

    var body: some View {
        Group {
            if reach == .hidden {
                Text(verbatim: "Connected with \(target), which your filters hide")
                    .font(.system(size: 13)).foregroundStyle(Color.muted).lineLimit(1).truncationMode(.middle)
            } else {
                Button(action: follow) {
                    HStack(spacing: 7) {
                        Image(systemName: reach == .above ? "arrow.up" : "arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                        if let file { Text(file).lineLimit(1).truncationMode(.middle).layoutPriority(1) }
                        Text(link.reference).font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(link.side.color).fixedSize()
                        Text(verbatim: quote).font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(isHovered ? Color.ink : Color.muted).lineLimit(1).truncationMode(.tail)
                    }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Color(nsColor: Theme.attention))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { isHovered = $0 }
                .animation(Motion.fade, value: isHovered)
                .help(Text(verbatim: "Go to the connected note in \(name ?? "this file") (L)"))
                .accessibilityLabel(Text(verbatim: "Go to the connected note, \(target)"))
            }
        }
        .padding(.top, 3)
    }

    private var file: String? { name.map { ($0 as NSString).lastPathComponent } }
    private var target: String { [file, link.reference].compactMap { $0 }.joined(separator: " ") }
    private var quote: String {
        let lines = link.quote.split(whereSeparator: \.isNewline)
        let first = lines.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return lines.count > 1 ? first + " …" : first
    }
}
