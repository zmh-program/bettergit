import BetterGitCore
import SwiftUI

// Says how much of the change there is to read, and opens the rules that keep the rest out of the way.
struct ReadingControl: View {
    @Environment(Browser.self) private var browser
    @Environment(Preferences.self) private var preferences
    let isWide: Bool
    @State private var isOpen = false
    @State private var isHovered = false

    var body: some View {
        let remaining = remaining
        Button {
            isOpen.toggle()
        } label: {
            HStack(spacing: 6) {
                if let remaining {
                    Text(remaining == 0 ? "Nothing to read" : "\(remaining.grouped) to read")
                        .font(.system(size: 13, weight: .medium)).monospacedDigit().lineLimit(1).fixedSize()
                        .contentTransition(.numericText(value: Double(remaining)))
                        .transition(.opacity)
                }
                Image(systemName: "eyeglasses").font(.system(size: 14, weight: .medium))
            }
        }
        .buttonStyle(PressStyle(isOn: isOpen, isHovered: isHovered, isLabelled: remaining != nil))
        .onHover { isHovered = $0 }
        .animation(Motion.fade, value: remaining)
        .help(help)
        .accessibilityLabel("Smart Reading")
        .accessibilityValue(remaining.map { "\(Subject.count($0, "line")) to read" } ?? "")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { ReadingRules() }
    }

    // Without anything folded the number would only repeat the size of the change.
    private var remaining: Int? {
        guard isWide, preferences.rules.isOn, let tally = browser.book?.tally, tally.isComplete, tally.folded > 0
        else { return nil }
        return tally.remaining
    }

    private var help: String {
        guard preferences.rules.isOn else { return "Smart Reading is off (D)" }
        guard let tally = browser.book?.tally, tally.isComplete, tally.folded > 0 else { return "Smart Reading (D)" }
        return "\(tally.folded.grouped) of \(Subject.count(tally.changed, "changed line")) need no reading (D)"
    }

    private struct PressStyle: ButtonStyle {
        let isOn, isHovered, isLabelled: Bool
        func makeBody(configuration: Configuration) -> some View {
            let isPressed = configuration.isPressed
            configuration.label
                .foregroundStyle(isOn || isHovered || isLabelled ? Color.ink : Color.muted)
                .padding(.horizontal, isLabelled ? 8 : 0)
                .frame(minWidth: 30, minHeight: 28, maxHeight: 28)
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

struct ReadingRules: View {
    @Environment(Browser.self) private var browser
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences
        let tally = browser.book?.tally ?? Tally(isComplete: false)
        let isOn = preferences.rules.isOn
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: $preferences.rules.isOn) {
                Text("Smart Reading").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            .help("Turn it off to see the exact diff (D)")
            summary(tally, isOn: isOn).padding(.top, 10)
            Rectangle().fill(Color.hairline).frame(height: 1).padding(.top, 14).padding(.bottom, 6)
            VStack(spacing: 0) {
                ForEach(ReadingGroup.Kind.all, id: \.self) { kind in
                    RuleRow(
                        kind: kind, share: tally.shares[kind], isCounted: tally.isComplete,
                        level: preferences.rules[kind], onShow: { browser.canvas?.showNext(kind) },
                        onSelect: { preferences.rules[kind] = $0 })
                }
            }
            .disabled(!isOn)
            .opacity(isOn ? 1 : 0.4)
            .animation(Motion.fade, value: isOn)
            Text("Safe folds spacing, wrapping and imports of the same names. A click opens anything that is folded.")
                .font(.system(size: 12)).foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            let spared = browser.canvas?.spared.count ?? 0
            if isOn, spared > 0 {
                Button("Mark \(Subject.count(spared, "file")) with nothing to read as viewed") {
                    browser.canvas?.markSpared()
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    @ViewBuilder private func summary(_ tally: Tally, isOn: Bool) -> some View {
        let remaining = isOn ? tally.remaining : tally.changed
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if !tally.isComplete {
                    Text("Counting lines").font(.system(size: 13)).foregroundStyle(Color.muted)
                } else if tally.changed == 0 {
                    Text("No changed lines").font(.system(size: 13)).foregroundStyle(Color.muted)
                } else {
                    Text(remaining.grouped).font(.system(size: 26, weight: .semibold)).foregroundStyle(Color.ink)
                        .contentTransition(.numericText(value: Double(remaining)))
                    Text("of \(Subject.count(tally.changed, "changed line")) to read")
                        .font(.system(size: 13)).foregroundStyle(Color.muted)
                }
            }
            .monospacedDigit()
            .frame(height: 30, alignment: .bottomLeading)
            GeometryReader { proxy in
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule().fill(Color(nsColor: Theme.attention))
                    .frame(width: proxy.size.width * CGFloat(remaining) / CGFloat(max(tally.changed, 1)))
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
        .animation(Motion.glide, value: remaining)
    }
}

private struct RuleRow: View {
    let kind: ReadingGroup.Kind
    let share: Tally.Share?
    let isCounted: Bool
    let level: Rules.Level
    let onShow: () -> Void
    let onSelect: (Rules.Level) -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onShow) {
                HStack(spacing: 10) {
                    Image(systemName: kind.symbol).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.muted).frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(kind.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink)
                        Text(detail).font(.system(size: 12)).monospacedDigit()
                            .foregroundStyle(isHovered && share != nil ? Color.ink : Color.muted)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(share == nil)
            .onHover { isHovered = $0 }
            .help(share == nil ? "" : "Go to the next one")
            Segments(
                items: [(.show, "Off"), (.safe, "Safe"), (.all, "All")], selection: level, isCompact: true,
                onSelect: onSelect
            )
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(kind.title)
        }
        .frame(height: 46)
    }

    private var detail: String {
        guard level != .show else { return "Shown like any change" }
        guard let share else { return isCounted ? "None here" : " " }
        guard share.lines > 0 else { return Subject.count(share.places, "place") }
        let lines = Subject.count(share.lines, "line")
        if share.folded == 0 { return "\(lines) shown" }
        return share.folded == share.lines ? "\(lines) folded" : "\(share.folded.grouped) of \(lines) folded"
    }
}
