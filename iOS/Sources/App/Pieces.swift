import SwiftUI
import UIKit

extension View {
    // The one thing to do on a page.
    func prominent() -> some View { modifier(Prominent()) }
}

extension View {
    // Hides what scrolls under the bar at the top. The system fades or blurs it there, and large letters can still be
    // read. Where it blurs, it also keeps the bar in the old colours after a change between light and dark. Just below
    // the bar it fades, as a card that is cut off there would look square. At the bottom nothing stands but a few
    // buttons, so the page goes on behind them to the end of the screen.
    func hidesUnderBar(_ color: UIColor = .systemBackground) -> some View { modifier(BarGround(color: color)) }
}

private struct BarGround: ViewModifier {
    let color: UIColor
    // How much of the fade there is. It comes with the first points, so nothing changes at once.
    @State private var depth: CGFloat = 0

    private static let fade: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectHidden(for: [.top, .bottom])
            // At rest the bar has the colour of the page, which shows a pull to refresh.
            .onScrollGeometryChange(for: CGFloat.self) {
                let passed = $0.contentOffset.y + $0.contentInsets.top
                return passed > 0.5 ? min(passed / Self.fade, 1) : 0
            } action: {
                depth = $1
            }
            .overlay(alignment: .top) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).background { Color(color).ignoresSafeArea(edges: .top) }
                        .opacity(depth > 0 ? 1 : 0)
                    LinearGradient(
                        colors: [1, 0.85, 0.5, 0.15, 0].map { Color(color).opacity($0) }, startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: Self.fade).opacity(depth)
                }
                .allowsHitTesting(false)
            }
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

extension View {
    // A finger reaches it from further away than it is large.
    func reachable(_ distance: CGFloat = 12) -> some View {
        padding(distance).contentShape(.rect).padding(-distance)
    }
}

// Something to press that stands in the content and not in a bar.
struct Pressable: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
            .animation(configuration.isPressed ? nil : .easeOut(duration: 0.25), value: configuration.isPressed)
    }
}

// A plate in a list row to press and to hold, with a menu of its own. A list gives the first menu in a row to the whole
// row, whichever part was held, so this one comes from UIKit, which lifts what was held and nothing else.
struct Holdable<Label: View>: UIViewRepresentable {
    let name: String
    // Above and below the plate, where a finger still reaches it.
    var room: CGFloat = 0
    // What stands side by side below the rest of the menu.
    var row: [Act] = []
    let acts: () -> [[Act]]
    // A finger has come down on it.
    var onTouch: () -> Void = {}
    let action: () -> Void
    @ViewBuilder let label: Label

    func makeUIView(context: Context) -> Hold { Hold() }

    // The label is drawn by a page of its own, which hears of what is around it a moment late and has no say in how
    // much room this gets. So it is handed what is around it here, and measured right away.
    func updateUIView(_ hold: Hold, context: Context) {
        hold.host.rootView = AnyView(label.environment(\.self, context.environment))
        (hold.room, hold.acts, hold.row, hold.onTouch, hold.action) = (room, acts, row, onTouch, action)
        hold.accessibilityLabel = name
        let most = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let fit = hold.host.sizeThatFits(in: most)
        guard fit != hold.fit else { return }
        hold.fit = fit
        hold.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView hold: Hold, context: Context) -> CGSize? { hold.fit }

    // SwiftUI takes a view of UIKit away at once, whatever goes on around it. What it showed fades where it stood,
    // as what SwiftUI draws does.
    static func dismantleUIView(_ hold: Hold, coordinator: ()) {
        guard hold.window != nil, let place = hold.superview, let ground = place.superview else { return }
        let host = hold.host
        host.view.autoresizingMask = []
        host.view.frame = hold.convert(hold.bounds, to: ground)
        ground.insertSubview(host.view, belowSubview: place)
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut) {
            host.view.alpha = 0
        } completion: { _ in
            host.view.removeFromSuperview()
        }
    }

    final class Hold: UIButton {
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        var room: CGFloat = 0
        var fit = CGSize.zero
        var acts: () -> [[Act]] = { [] }
        var row: [Act] = []
        var onTouch: () -> Void = {}
        var action: () -> Void = {}

        init() {
            super.init(frame: .zero)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.isUserInteractionEnabled = false
            host.view.frame = bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(host.view)
            addAction(UIAction { [unowned self] _ in onTouch() }, for: .touchDown)
            addAction(UIAction { [unowned self] _ in action() }, for: .primaryActionTriggered)
            // Not the menu of a button, which opens on top of it and hides what it is about.
            addInteraction(UIContextMenuInteraction(delegate: self))
        }

        required init?(coder: NSCoder) { fatalError() }

        override var intrinsicContentSize: CGSize { fit }

        // It is there at once and takes its time to come back, like what is pressed in SwiftUI.
        override var isHighlighted: Bool {
            didSet {
                guard isHighlighted != oldValue else { return }
                guard !isHighlighted else {
                    alpha = 0.5
                    return
                }
                UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                    self.alpha = 1
                }
            }
        }

        // The menu is out of reach for who does not hold, so it is read out as what can be done here.
        override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
            get {
                (acts().flatMap(\.self) + row).map { act in
                    UIAccessibilityCustomAction(name: act.spoken ?? act.title) { _ in
                        MainActor.assumeIsolated { act.run() }
                        return true
                    }
                }
            }
            set {}
        }

        private var lifted: UITargetedPreview? {
            guard window != nil else { return nil }
            let plate = bounds.insetBy(dx: 0, dy: room)
            let look = UIPreviewParameters()
            look.visiblePath = UIBezierPath(roundedRect: plate, cornerRadius: plate.height / 2)
            look.backgroundColor = .systemBackground
            return UITargetedPreview(view: self, parameters: look)
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            UIContextMenuConfiguration(actionProvider: { [unowned self] _ in UIMenu(acts(), row: row) })
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? { lifted }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? { lifted }
    }
}

// Whoever is named somewhere is one tap away.
struct PersonLink<Label: View>: View {
    let login: String
    @ViewBuilder let label: Label
    @Environment(\.openURL) private var openURL

    var body: some View {
        if Person.isKnown(login) {
            Button {
                openURL(Person.url(login))
            } label: {
                label.reachable()
            }
            .buttonStyle(Pressable())
            .accessibilityLabel(login)
            .accessibilityHint("Shows what they work on")
        } else {
            label
        }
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
enum Icon {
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

// A symbol with a place of its own in front of a name. It grows with the text, but not until there is no room left for
// the name.
struct Glyph: View {
    let symbol: String
    var size: CGFloat = 14
    var width: CGFloat = 22
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let scale = min(scale, 1.6)
        Image(systemName: symbol).font(.system(size: size * scale)).frame(width: width * scale)
            .accessibilityHidden(true)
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
    private static var delay: TimeInterval { 0.2 }
    private let content: Content
    @State private var isShown: Bool

    // One that takes the place of another goes on with its wait, so it is told when that began.
    init(since start: Date = .now, @ViewBuilder content: () -> Content) {
        self.content = content()
        _isShown = State(initialValue: -start.timeIntervalSinceNow > Self.delay)
    }

    var body: some View {
        content.opacity(isShown ? 1 : 0)
            .accessibilityHidden(!isShown)
            .task {
                guard !isShown, (try? await Task.sleep(for: .seconds(Self.delay))) != nil else { return }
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
            if let detail { Text(detail).font(.callout).foregroundStyle(Color.muted) }
            if let action { Button(action.title, action: action.run).buttonStyle(.bordered).padding(.top, 12) }
            if let other { Button(other.title, action: other.run).buttonStyle(.borderless).frame(minHeight: 44) }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
        .padding(.vertical, 48)
        .frame(maxWidth: .infinity)
    }
}

// The parts of a page, in its bar. The segments of the system show the title of the open part through a lens, which stays
// behind while the bar slides along with the page, and the title is there twice.
struct Segments<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    @State private var size = CGSize(width: 1, height: 44)
    // Where a finger set out, and what was open then if it went sideways.
    @State private var slide: (start: CGPoint, origin: Item?)?
    @Namespace private var space

    // How far above and below the row a finger may stray.
    private static var reach: CGFloat { 32 }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.self) { item in
                let isSelected = item == selection
                Button {
                    selection = item
                } label: {
                    Text(title(item)).font(.subheadline.weight(.medium)).foregroundStyle(Color.primary).lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if isSelected {
                                Capsule().fill(Color(.secondarySystemFill)).matchedGeometryEffect(id: "open", in: space)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityShowsLargeContentViewer { Text(title(item)) }
            }
        }
        .animation(.snappy(duration: 0.26), value: selection)
        .padding(4)
        .frame(minWidth: 220, idealWidth: 252, maxWidth: 264, minHeight: 44, maxHeight: 44)
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .glassEffect(.regular, in: .capsule)
        .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged(follow).onEnded { _ in slide = nil })
        .dynamicTypeSize(.large)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
    }

    // A finger can also slide from one to the next. It has to set out sideways, as one that only crosses the row on
    // its way down the page means something else. Away from the row it lets go, and what was open stays open.
    private func follow(_ drag: DragGesture.Value) {
        // One that was taken away never said that it ended.
        if slide?.start != drag.startLocation {
            let way = drag.translation
            slide = (drag.startLocation, abs(way.width) > abs(way.height) ? selection : nil)
        }
        guard let origin = slide?.origin else { return }
        let isNear = (-Self.reach...size.height + Self.reach).contains(drag.location.y)
        let index = Int(drag.location.x / max(size.width, 1) * CGFloat(items.count))
        let item = isNear ? items[safe: min(max(index, 0), items.count - 1)] ?? origin : origin
        if item != selection { selection = item }
    }
}
