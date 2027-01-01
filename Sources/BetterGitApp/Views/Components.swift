import BetterGitCore
import SwiftUI

enum Chrome {
    static let titlebar: CGFloat = 52
    static let radius: CGFloat = 14
    static let controls: CGFloat = 84
}

struct IconButton: View {
    let title: String
    let symbol: String
    var isOn = false
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(PressStyle(isOn: isOn, isHovered: isHovered))
            .onHover { isHovered = $0 && isEnabled }
            .opacity(isEnabled ? 1 : 0.35)
            .help(title)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            // A checkmark symbol alone would read as selected.
            .accessibilityRemoveTraits(isOn ? [] : .isSelected)
    }

    // The press shows at once and lets go softly. Hovering fades, so a pointer passing over does not flicker.
    private struct PressStyle: ButtonStyle {
        let isOn, isHovered: Bool
        func makeBody(configuration: Configuration) -> some View {
            let isPressed = configuration.isPressed
            configuration.label
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isOn || isHovered ? Color.ink : Color.muted)
                .scaleEffect(isPressed && !Motion.isReduced ? 0.92 : 1)
                .frame(width: 30, height: 28)
                .background(
                    Color.primary.opacity(isPressed ? 0.12 : isOn ? 0.08 : isHovered ? 0.05 : 0),
                    in: .rect(cornerRadius: 7, style: .continuous)
                )
                .contentShape(.rect)
                .animation(isPressed ? nil : Motion.snap ?? Motion.fade, value: isPressed)
                .animation(Motion.fade, value: isHovered)
                .animation(Motion.fade, value: isOn)
        }
    }
}

// The one place that says there is no connection. Pressing it asks again at once.
struct OfflineBadge: View {
    @Environment(Browser.self) private var browser
    @State private var isHovered = false

    var body: some View {
        Button {
            browser.recover()
        } label: {
            Label("Offline", systemImage: "wifi.slash")
        }
        .buttonStyle(PressStyle(isHovered: isHovered))
        .onHover { isHovered = $0 }
        .help("Offline. Click to try again.")
        .accessibilityHint("Tries again")
        .transition(.opacity)
    }

    private struct PressStyle: ButtonStyle {
        let isHovered: Bool
        func makeBody(configuration: Configuration) -> some View {
            let isPressed = configuration.isPressed
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? Color.ink : Color.muted)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(
                    Color.primary.opacity(isPressed ? 0.12 : isHovered ? 0.05 : 0),
                    in: .rect(cornerRadius: 6, style: .continuous)
                )
                .scaleEffect(isPressed && !Motion.isReduced ? 0.96 : 1)
                .contentShape(.rect)
                .animation(isPressed ? nil : Motion.snap ?? Motion.fade, value: isPressed)
                .animation(Motion.fade, value: isHovered)
        }
    }
}

// Words that have a color behind them, such as code, stand on a plate with round corners. A text fills that color
// square, so it is taken out of the text and drawn behind it. Choosing and copying the words stay up to the text.
struct PlatedText: View {
    private struct Plate: TextAttribute {}

    let text: AttributedString

    init(_ text: AttributedString) { self.text = text }

    var body: some View {
        if let color = text.runs.lazy.compactMap(\.backgroundColor).first {
            Text(LocalizedStringKey(stringInterpolation: parts))
                .backgroundPreferenceValue(Text.LayoutKey.self) { texts in
                    GeometryReader { proxy in
                        Path { path in
                            for text in texts {
                                let origin = proxy[text.origin]
                                for plate in Self.plates(in: text.layout) {
                                    path.addRoundedRect(
                                        in: plate.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1.5, dy: 0),
                                        cornerSize: CGSize(width: 4, height: 4))
                                }
                            }
                        }
                        .fill(color)
                    }
                }
        } else {
            Text(text)
        }
    }

    private var parts: LocalizedStringKey.StringInterpolation {
        var parts = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: 0)
        for (color, range) in text.runs[\.backgroundColor] {
            var words = AttributedString(text[range])
            words.backgroundColor = nil
            parts.appendInterpolation(color == nil ? Text(words) : Text(words).customAttribute(Plate()))
        }
        return parts
    }

    // Words in several fonts are several runs, and still one plate on each of their lines.
    private static func plates(in layout: Text.Layout) -> [CGRect] {
        var plates: [CGRect] = []
        for line in layout {
            var isOpen = false
            for run in line {
                let isPlated = run[Plate.self] != nil
                let box = run.typographicBounds.rect
                if isPlated { plates.append(isOpen ? plates.removeLast().union(box) : box) }
                isOpen = isPlated
            }
        }
        return plates
    }
}

struct Segments<Value: Hashable>: View {
    let items: [(value: Value, title: String)]
    let selection: Value
    var isCompact = false
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.value) { item in
                let isSelected = item.value == selection
                Button {
                    onSelect(item.value)
                } label: {
                    // The heavier weight sets the width, so choosing a segment does not move its neighbours.
                    Text(item.title).fontWeight(.semibold).hidden()
                        .overlay {
                            Text(item.title).fontWeight(isSelected ? .semibold : .medium)
                                .foregroundStyle(isSelected ? Color.ink : Color.muted)
                        }
                        .font(.system(size: 12.5))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, isCompact ? 10 : 5)
                        .frame(maxWidth: isCompact ? nil : .infinity, minHeight: 26)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .anchorPreference(key: SegmentBounds.self, value: .bounds) { [AnyHashable(item.value): $0] }
            }
        }
        // One marker slides to the chosen segment instead of one vanishing while another appears.
        .backgroundPreferenceValue(SegmentBounds.self) { bounds in
            GeometryReader { proxy in
                if let anchor = bounds[AnyHashable(selection)] {
                    let frame = proxy[anchor]
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.08))
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .animation(Motion.snap, value: selection)
                }
            }
        }
    }
}

private struct SegmentBounds: PreferenceKey {
    static var defaultValue: [AnyHashable: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [AnyHashable: Anchor<CGRect>], nextValue: () -> [AnyHashable: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

struct Field: NSViewRepresentable {
    let prompt: String
    @Binding var text: String
    var size: CGFloat = 13
    var takesFocus = false
    var onCommand: (Selector) -> Bool = { _ in false }

    final class Input: NSTextField {
        var takesFocus = false

        // SwiftUI leaves the focus alone while an AppKit view such as the canvas holds it.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if takesFocus { window?.makeFirstResponder(self) }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var field: Field

        init(_ field: Field) { self.field = field }

        func controlTextDidChange(_ notification: Notification) {
            if let input = notification.object as? NSTextField { field.text = input.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if field.onCommand(selector) { return true }
            guard selector == #selector(NSResponder.cancelOperation) else { return false }
            field.text = ""
            control.window?.makeFirstResponder(nil)
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Input {
        let input = Input()
        input.delegate = context.coordinator
        input.takesFocus = takesFocus
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.usesSingleLineMode = true
        input.cell?.isScrollable = true
        input.font = .systemFont(ofSize: size)
        input.textColor = Theme.text
        input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return input
    }

    func updateNSView(_ input: Input, context: Context) {
        context.coordinator.field = self
        input.isEnabled = context.environment.isEnabled
        if !input.isEnabled, input.currentEditor() != nil { input.window?.makeFirstResponder(nil) }
        if input.placeholderString != prompt { input.placeholderString = prompt }
        if input.stringValue != text { input.stringValue = text }
    }
}

struct FilterField: View {
    let prompt: String
    @Binding var text: String
    var takesFocus = false
    var onCommand: (Selector) -> Bool = { _ in false }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.faint)
            Field(prompt: prompt, text: $text, takesFocus: takesFocus, onCommand: onCommand)
            if !text.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(Color.faint)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 30)
        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 8, style: .continuous))
    }
}

struct FloatingScroller: NSViewRepresentable {
    static var style: NSScroller.Style {
        UserDefaults.standard.string(forKey: "AppleShowScrollBars") == "Always" ? .legacy : .overlay
    }

    final class Probe: NSView {
        private var observer: (any NSObjectProtocol)?

        override func viewWillMove(toWindow window: NSWindow?) {
            super.viewWillMove(toWindow: window)
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
        }

        // Scroll views return to the system style whenever a pointing device is connected or found after launch.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            apply()
            observer = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { RunLoop.main.perform { MainActor.assumeIsolated { self?.apply() } } }
            }
        }

        private func apply() { enclosingScrollView?.scrollerStyle = FloatingScroller.style }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

// Lets what SwiftUI scrolls be read with the keys, the way the code is: arrows, Page Up and Down, Space, Home and
// End. It takes the keys when it arrives and nothing else holds them.
struct KeyScrolling: NSViewRepresentable {
    final class Probe: NSView {
        private var glide: Spring?
        private var glided: CGFloat = 0
        private var pressMonitor: Any?
        private lazy var ticker = Ticker(self) { [weak self] in self?.glide(by: $0) ?? false }

        override var acceptsFirstResponder: Bool { true }
        var isGliding: Bool { glide != nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            glide = nil
            pressMonitor.map(NSEvent.removeMonitor)
            pressMonitor = nil
            guard let window else { return }
            if window.firstResponder === window { window.makeFirstResponder(self) }
            let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            pressMonitor = NSEvent.addLocalMonitorForEvents(matching: presses) { [weak self] event in
                self?.catches(event) == true ? nil : event
            }
        }

        // A press on what is read stops a page on its way where it is. Returns whether the page was still well on
        // its way, and the press is the catch and nothing else.
        func catches(_ event: NSEvent) -> Bool {
            guard let spring = glide, let window, event.window === window,
                let document = enclosingScrollView?.documentView,
                window.contentView?.superview?.hitTest(event.locationInWindow)?.isDescendant(of: document) == true
            else { return false }
            glide = nil
            return abs(spring.target - spring.value) > Motion.arrival
        }

        override func keyDown(with event: NSEvent) {
            if !read(event) { super.keyDown(with: event) }
        }

        // Moves by the keys that go through something that is read. Returns whether the key was one of them.
        func read(_ event: NSEvent) -> Bool {
            guard let clip = enclosingScrollView?.contentView else { return false }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let page = max(clip.bounds.height - 64, 40)
            if event.charactersIgnoringModifiers == " ", flags.isSubset(of: .shift) {
                turn(by: flags == .shift ? -page : page)
                return true
            }
            guard flags.isSubset(of: .command), let key = event.specialKey else { return false }
            let isCommand = flags == .command
            switch key {
            case .downArrow: move(by: isCommand ? .greatestFiniteMagnitude : 66)
            case .upArrow: move(by: isCommand ? -.greatestFiniteMagnitude : -66)
            case .pageDown where !isCommand: turn(by: page)
            case .pageUp where !isCommand: turn(by: -page)
            case .home where !isCommand: move(by: -.greatestFiniteMagnitude)
            case .end where !isCommand: move(by: .greatestFiniteMagnitude)
            default: return false
            }
            return true
        }

        // A step or a jump starts from where a page on its way has come to, and ends it.
        private func move(by distance: CGFloat) {
            guard let clip = enclosingScrollView?.contentView else { return }
            glide = nil
            show(reachable(clip.bounds.minY + distance))
        }

        // A page turns as a glide, which goes on from where it is and at the speed it has when it is sent somewhere
        // else, so pages turned in a row add up.
        private func turn(by distance: CGFloat) {
            guard !Motion.isReduced, let clip = enclosingScrollView?.contentView else { return move(by: distance) }
            let place = clip.bounds.minY
            var spring = (isLeft(at: place) ? glide : nil) ?? Spring(value: place, target: place, response: 0.24)
            spring.target = reachable(spring.target + distance)
            (glide, glided) = (spring.isSettled ? nil : spring, place)
            if glide != nil { ticker.start() }
        }

        @discardableResult func glide(by time: Double) -> Bool {
            guard var spring = glide, let clip = enclosingScrollView?.contentView else { return false }
            guard isLeft(at: clip.bounds.minY) else {
                glide = nil
                return false
            }
            spring.target = reachable(spring.target)
            spring.advance(by: time)
            glide = spring.isSettled ? nil : spring
            let scale = window?.backingScaleFactor ?? 2
            show(spring.isSettled ? spring.target : (spring.value * scale).rounded() / scale)
            glided = clip.bounds.minY
            return glide != nil
        }

        // Whether a glide is still where its last step left it. Anything else that moves what is read, such as a
        // hand on the trackpad, ends it.
        private func isLeft(at place: CGFloat) -> Bool { abs(place - glided) < 0.01 }

        private func reachable(_ y: CGFloat) -> CGFloat {
            guard let scroll = enclosingScrollView else { return y }
            let (clip, insets) = (scroll.contentView, scroll.contentInsets)
            let end = (scroll.documentView?.frame.height ?? 0) + insets.bottom - clip.bounds.height
            return max(-insets.top, min(y, end))
        }

        private func show(_ y: CGFloat) {
            guard let scroll = enclosingScrollView else { return }
            scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

struct Delta: View {
    let additions, deletions: Int
    var size: CGFloat = 12

    var body: some View {
        HStack(spacing: 6) {
            if additions > 0 || deletions == 0 { Text("+\(additions.grouped)").foregroundStyle(Color.added) }
            if deletions > 0 { Text("−\(deletions.grouped)").foregroundStyle(Color.removed) }
        }
        .font(.system(size: size, weight: .medium)).monospacedDigit().lineLimit(1).fixedSize()
    }
}

struct Message: View {
    let title: String
    var detail: String?
    var action: (title: String, run: () -> Void)?

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.ink)
            if let detail {
                Text(detail).font(.system(size: 13)).foregroundStyle(Color.muted).multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
            if let action { Button(action.title, action: action.run).padding(.top, 8) }
        }
        .frame(maxWidth: 340)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Message {
    // Stands in a pane that could not be filled.
    init(_ trouble: Trouble, title: String, retry: @escaping () -> Void) {
        self.init(title: trouble.title(or: title), detail: trouble.detail, action: ("Try Again", retry))
    }
}

// Says that work is going on behind content that is already there, once it has taken a while.
struct Lingering<Content: View>: View {
    let isActive: Bool
    @ViewBuilder let content: Content
    @State private var isShown = false

    var body: some View {
        ZStack { if isShown, isActive { content.transition(.opacity) } }
            .animation(.easeOut(duration: 0.2), value: isShown && isActive)
            .task(id: isActive) {
                isShown = false
                guard isActive else { return }
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { isShown = true }
            }
    }
}

// A placeholder comes in gradually, so content that arrives right behind it does not flash.
private struct Emerging: ViewModifier {
    @State private var isShown = false

    func body(content: Content) -> some View {
        content.opacity(isShown ? 1 : 0).onAppear { withAnimation(.easeIn(duration: 0.25)) { isShown = true } }
    }
}

extension View {
    func emerging() -> some View { modifier(Emerging()) }
}

struct Bone: View {
    var width: CGFloat?
    var height: CGFloat = 11

    var body: some View {
        RoundedRectangle(cornerRadius: height / 2.5, style: .continuous)
            .fill(Color.primary.opacity(0.07)).frame(width: width, height: height)
    }
}

struct RowBones: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            ForEach(0..<9, id: \.self) { index in
                VStack(alignment: .leading, spacing: 9) {
                    Bone(width: [210, 170, 230, 190][index % 4])
                    Bone(width: [110, 140, 90, 120][index % 4], height: 9)
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityLabel("Loading")
        .emerging()
    }
}

extension Int {
    var grouped: String { (-999...999).contains(self) ? String(self) : formatted() }

    // About as much, for where there is no room for every digit: 1.2k, 11k, 3M.
    var rough: String {
        let size = abs(self)
        guard size > 999 else { return String(self) }
        let (value, unit) = size < 999_500 ? (Double(self) / 1_000, "k") : (Double(self) / 1_000_000, "M")
        let places = abs(value) < 9.95 ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(0...places))) + unit
    }
}

// A time says the most after the title it stands under, so it is the strongest of the details around it.
struct TimeLabel: View {
    let date: Date
    var note = ""

    var body: some View {
        Text(Timekeeper.shared.moment(of: date).text)
            .fontWeight(.bold).foregroundStyle(Color.ink)
            .lineLimit(1).fixedSize()
            .help(note.isEmpty ? date.full : "\(note) \(date.full)")
            .accessibilityLabel(note.isEmpty ? date.spoken : "\(note), \(date.spoken)")
    }
}

extension URL {
    var abbreviated: String { (path as NSString).abbreviatingWithTildeInPath }
}
