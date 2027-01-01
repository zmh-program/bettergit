import SwiftUI
import UIKit

extension Remark {
    private var symbol: String {
        switch self {
        case .empty: "circle.fill"
        case .reviewed: "checkmark.circle.fill"
        case .doubted: "questionmark.circle.fill"
        case .important: "exclamationmark.circle.fill"
        case .later: "clock.circle.fill"
        case .skipped: "minus.circle.fill"
        }
    }

    // One for light and dark, as it stands out from rows of either as well as from the white sign on it.
    private var color: UIColor? {
        switch self {
        case .empty: nil
        case .reviewed: UIColor(light: 0x28924F, dark: 0x28924F)
        case .doubted: UIColor(light: 0xCC6A0A, dark: 0xCC6A0A)
        case .important: UIColor(light: 0xE2474D, dark: 0xE2474D)
        case .later: UIColor(light: 0x3C7DE8, dark: 0x3C7DE8)
        case .skipped: UIColor(light: 0x7F7F88, dark: 0x7F7F88)
        }
    }

    // For a menu, which would give a symbol colors of its own. An empty one has a clear picture, so its name lines up
    // with the others.
    @MainActor fileprivate var picture: UIImage {
        let look = UIImage.SymbolConfiguration(textStyle: .body, scale: .large)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, color ?? .clear]))
        guard let symbol = UIImage(systemName: symbol, withConfiguration: look) else { return UIImage() }
        return UIGraphicsImageRenderer(size: symbol.size).image { _ in
            if color != nil { symbol.draw(at: .zero) }
        }
        .withRenderingMode(.alwaysOriginal)
    }

    fileprivate var sign: some View {
        Image(systemName: symbol).symbolRenderingMode(.palette).foregroundStyle(.white, Color(uiColor: color ?? .clear))
    }
}

// The corner of a row that says what was made of it. It keeps its room when there is nothing to say, so the rest of the
// row stays as it is.
struct RemarkCorner: View {
    let id: PullID
    @Environment(Pocket.self) private var pocket
    @ScaledMetric(relativeTo: .footnote) private var size = 17

    var body: some View {
        let remark = pocket.remark(on: id)
        let size = min(size, 30)
        Color.clear.frame(width: size + 2, height: 1)
            .overlay {
                if remark != .empty {
                    remark.sign.font(.system(size: size)).fixedSize()
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.26), value: remark)
            .accessibilityHidden(true)
    }
}

// Says the same in words where there is room for them, and changes it.
struct RemarkTag: View {
    let id: PullID
    @Environment(Pocket.self) private var pocket
    private let reach: CGFloat = 13

    var body: some View {
        let remark = pocket.remark(on: id)
        if remark != .empty {
            Menu {
                RemarkChoice(id: id)
            } label: {
                HStack(spacing: 5) {
                    remark.sign
                    Text(remark.title).fontWeight(.medium).foregroundStyle(Color.ink)
                }
                .padding(reach).contentShape(.rect)
            }
            .buttonStyle(Pressable())
            // Only taken back out here, as a menu that closes puts its label where its own bounds are.
            .padding(-reach)
            .accessibilityLabel("Mark")
            .accessibilityValue(remark.title)
        }
    }
}

// Names every remark and checks the one that the pull request has.
struct RemarkChoice: View {
    let id: PullID
    @Environment(Pocket.self) private var pocket

    var body: some View {
        Picker(
            "Mark", selection: Binding(get: { pocket.remark(on: id) }, set: { pocket.setRemark($0, on: id) })
        ) {
            ForEach(Remark.allCases) { remark in
                Label {
                    Text(remark.title)
                } icon: {
                    Image(uiImage: remark.picture)
                }
                .tag(remark)
            }
        }
        .pickerStyle(.inline)
        // It is the picture that tells them apart, so it is there even where menus leave pictures out.
        .labelStyle(.titleAndIcon)
    }
}
