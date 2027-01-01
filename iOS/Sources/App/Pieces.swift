import SwiftUI

extension View {
    // The one thing to do on a page.
    func prominent() -> some View { modifier(Prominent()) }
}

extension View {
    // Hides what scrolls under a bar. The system fades or blurs it there, and large letters can still be read. Where it
    // blurs, it also keeps the bar in the old colours after a change between light and dark.
    func hidesUnderBar(_ color: UIColor = .systemBackground, edges: Edge.Set = .top) -> some View {
        modifier(BarGround(color: color, edges: edges))
    }
}

private struct BarGround: ViewModifier {
    let color: UIColor
    let edges: Edge.Set
    @State private var isPassed = false

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectHidden(for: edges)
            // A large title scrolls as well, and until it is gone nothing else is under the bar.
            .onScrollGeometryChange(for: Bool.self) {
                $0.contentOffset.y + $0.contentInsets.top > 0.5
            } action: {
                isPassed = $1
            }
            .overlay(alignment: .top) { ground(.top).opacity(isPassed ? 1 : 0) }
            .overlay(alignment: .bottom) { if edges.contains(.bottom) { ground(.bottom) } }
    }

    private func ground(_ edge: Edge.Set) -> some View {
        // It goes on behind the keyboard, where a field for the search can stand as well.
        Color.clear.frame(height: 0).background { Color(color).ignoresSafeArea(edges: edge) }.allowsHitTesting(false)
    }
}

extension View {
    // The field is there when the page opens, and scrolls away with the list. The system would hide it from the start.
    func searchesBelowTitle(_ text: Binding<String>, prompt: String) -> some View {
        modifier(SearchBelowTitle(text: text, prompt: prompt))
    }
}

private struct SearchBelowTitle: ViewModifier {
    @Binding var text: String
    let prompt: String
    @State private var isMoved = false

    func body(content: Content) -> some View {
        content
            .searchable(
                text: $text, placement: .navigationBarDrawer(displayMode: isMoved ? .automatic : .always),
                prompt: prompt
            )
            .onScrollPhaseChange { if $1 != .idle { isMoved = true } }
    }
}

private struct Prominent: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        // Several lines of text would make an egg of a capsule.
        content.buttonStyle(.borderedProminent).tint(Color.filled)
            .buttonBorderShape(size.isAccessibilitySize ? .roundedRectangle(radius: 28) : .capsule)
    }
}

// Lays its views out like words, so details go on in the next line when the text is large.
struct Flow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        return CGSize(
            width: rows.map(\.width).max() ?? 0,
            height: rows.reduce(0) { $0 + $1.height } + CGFloat(max(rows.count - 1, 0)) * lineSpacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            for (index, size) in row.items {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Line {
        var items: [(Int, CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var rows = [Line()]
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            if size.width > width { size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            let isFirst = rows[rows.count - 1].items.isEmpty
            // A width that was rounded to pixels still fits what it was measured for.
            if !isFirst, rows[rows.count - 1].width + spacing + size.width > width + 0.5 { rows.append(Line()) }
            let last = rows.count - 1
            rows[last].width += (rows[last].items.isEmpty ? 0 : spacing) + size.width
            rows[last].height = max(rows[last].height, size.height)
            rows[last].items.append((index, size))
        }
        return rows
    }
}

// A comment is one thing that somebody said, and a thread is all that was said in one place.
enum Symbol {
    static let comment = "bubble"
    static let thread = "bubble.left.and.bubble.right"
}

struct Count: View {
    let value: Int
    let symbol: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).imageScale(.small)
            Text(value.grouped).monospacedDigit()
        }
        .whole()
    }
}

// A title in one font, with what stands between backticks set as code.
struct Title: View {
    let text: String
    // Only for a title that can't be copied, as the places for a new line would come along.
    var breaksCode = false

    var body: some View { Text(styled).accessibilityLabel(text.replacing("`", with: "")) }

    private var styled: AttributedString {
        let parts = text.split(separator: "`", omittingEmptySubsequences: false)
        // An odd backtick has no partner and is meant as it is.
        guard parts.count > 2, !parts.count.isMultiple(of: 2) else { return AttributedString(text) }
        var result = AttributedString()
        for (index, part) in parts.enumerated() {
            let isCode = !index.isMultiple(of: 2)
            var piece = AttributedString(isCode && breaksCode ? String(part).breakable : String(part))
            if isCode { piece.inlinePresentationIntent = .code }
            result += piece
        }
        return result.sparingCode
    }
}

// The name of a file, a project or a person. One that is too long goes on in the next line between its words.
struct Name: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text.breakable).typesettingLanguage(.code).accessibilityLabel(text)
    }
}

extension Locale.Language {
    // Code and names. A hyphen at the end of a line would look like a part of them, and this language has none.
    static let code = Locale.Language(identifier: "zxx")
}

extension AttributedString {
    // Words can be hyphenated, code and addresses can't. Where a line ends close to the end of the code, the system
    // goes by the language of the character after it.
    var sparingCode: AttributedString {
        var text = self
        for run in runs {
            let isCode = run.inlinePresentationIntent?.contains(.code) == true
            guard isCode || String(characters[run.range]).contains("://") else { continue }
            let end = run.range.upperBound < endIndex ? index(afterCharacter: run.range.upperBound) : endIndex
            text[run.range.lowerBound..<end].languageIdentifier = Locale.Language.code.minimalIdentifier
        }
        return text
    }
}

extension String {
    fileprivate var breakable: String {
        var (result, last) = ("", Character(" "))
        for letter in self {
            if "/._-".contains(last) || (letter.isUppercase && last.isLowercase) { result.append("\u{200B}") }
            result.append(letter)
            last = letter
        }
        return result
    }
}

extension View {
    // Large text takes all the lines it needs.
    func lines(_ limit: Int) -> some View { modifier(Lines(limit: limit)) }

    // Keeps its line beside others that can be cut short. Large text goes on in the next one before it leaves the page.
    func whole() -> some View { modifier(Whole()) }
}

private struct Lines: ViewModifier {
    let limit: Int
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View { content.lineLimit(size.isAccessibilitySize ? nil : limit) }
}

private struct Whole: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        content.lines(1).fixedSize(horizontal: !size.isAccessibilitySize, vertical: true)
    }
}

// Makes a row of a card as high as whole points. Rows that end within a pixel can be rounded apart, and what is behind
// the card shows as a line between them.
struct WholePoints: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(proposal)
        return CGSize(width: size.width, height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: proposal)
    }
}

struct Delta: View {
    let additions, deletions: Int

    var body: some View {
        // A file that was only renamed has neither.
        if additions + deletions > 0 {
            Flow(spacing: 5) {
                if additions > 0 { Text("+\(additions.grouped)").foregroundStyle(Color.added) }
                if deletions > 0 { Text("−\(deletions.grouped)").foregroundStyle(Color.removed) }
            }
            .fontWeight(.medium).monospacedDigit().whole()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(additions) added, \(deletions) removed")
        }
    }
}

// Shows a placeholder only when what it stands for takes a while. It goes away with the view that waited.
struct Patience<Content: View>: View {
    var delay = Duration.milliseconds(200)
    @ViewBuilder let content: Content
    @State private var isShown = false

    var body: some View {
        content.opacity(isShown ? 1 : 0)
            .accessibilityHidden(!isShown)
            .task {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.2)) { isShown = true }
            }
    }
}

struct Bone: View {
    var width: CGFloat?
    var height: CGFloat = 11

    var body: some View {
        RoundedRectangle(cornerRadius: height / 2.5, style: .continuous).fill(Color.primary.opacity(0.07))
            .frame(maxWidth: width ?? .infinity).frame(height: height)
    }
}

struct Notice: View {
    let text: String
    var symbol = "exclamationmark.triangle"
    var color = Color.warning
    var action: (title: String, run: () -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(text).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                if let action {
                    Button(action: action.run) {
                        Text(action.title).fontWeight(.medium).frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Stands in the page for what could not be shown, and looks like the empty pages of the system.
struct Message: View {
    let title, symbol: String
    var detail: String?
    var action: (title: String, run: () -> Void)?
    var other: (title: String, run: () -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(.secondary).padding(.bottom, 8)
                .accessibilityHidden(true)
            Text(title).font(.title2.bold())
            if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
            if let action { Button(action.title, action: action.run).buttonStyle(.bordered).padding(.top, 12) }
            if let other { Button(other.title, action: other.run).buttonStyle(.borderless).frame(minHeight: 44) }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.vertical, 48)
        .frame(maxWidth: .infinity)
    }
}
