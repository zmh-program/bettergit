import BetterGitCore
import SwiftUI

// How two versions of an image are held against each other.
enum Contrast: String, CaseIterable {
    case beside = "Side by Side"
    case swipe = "Swipe"
    case difference = "Difference"
}

// Where the images of an exhibit go for a width. The canvas needs the height before there is a view.
struct Staging: Equatable {
    static let margin: CGFloat = 24
    static let mat: CGFloat = 16
    static let gap: CGFloat = 16
    static let caption: CGFloat = 30
    static let controls: CGFloat = 42
    static let tallest: CGFloat = 560

    let mode: Contrast
    let isCompared: Bool
    let frame: CGSize
    let old, new: CGSize
    let height: CGFloat

    init(_ exhibit: Exhibit, width: CGFloat, mode: Contrast) {
        self.mode = mode
        isCompared = exhibit.isCompared
        let room = max(120, width - 2 * Self.margin)
        let (first, second) = (exhibit.old?.size ?? .zero, exhibit.new?.size ?? .zero)
        let tall = max(first.height, second.height)
        let wide = max(first.width, second.width)
        let column = isCompared && mode == .beside ? ((room - Self.gap) / 2).rounded(.down) : min(room, 1100)
        // Both versions share one scale, so a change of size shows as one.
        let scale = min(1, (column - 2 * Self.mat) / max(wide, 1), Self.tallest / max(tall, 1))
        func scaled(_ size: CGSize) -> CGSize {
            CGSize(
                width: size == .zero ? 0 : max(1, (size.width * scale).rounded()),
                height: size == .zero ? 0 : max(1, (size.height * scale).rounded()))
        }
        (old, new) = (scaled(first), scaled(second))
        let inner = max(old.height, new.height) + 2 * Self.mat
        frame = CGSize(
            width: isCompared && mode == .beside ? column : max(old.width, new.width) + 2 * Self.mat,
            height: max(inner, 72))
        height = 18 + (isCompared ? Self.controls : 0) + frame.height + Self.caption + 14
    }
}

struct ExhibitView: View {
    @Environment(Preferences.self) private var preferences
    let exhibit: Exhibit
    let width: CGFloat

    var body: some View {
        let stage = Staging(exhibit, width: width, mode: preferences.comparison)
        VStack(alignment: .leading, spacing: 0) {
            if exhibit.isCompared {
                Segments(
                    items: Contrast.allCases.map { ($0, $0.rawValue) }, selection: preferences.comparison,
                    isCompact: true
                ) { preferences.comparison = $0 }
                .frame(height: Staging.controls, alignment: .top)
            }
            if let old = exhibit.old, let new = exhibit.new {
                switch stage.mode {
                case .beside:
                    HStack(alignment: .top, spacing: Staging.gap) {
                        panel(old, stage.old, stage.frame, "Before")
                        panel(new, stage.new, stage.frame, "After")
                    }
                case .swipe:
                    captioned(caption(old, "Before") + "   →   " + caption(new, "After")) {
                        Swipe(old: old, new: new, stage: stage)
                    }
                case .difference:
                    captioned("What stays the same is black") { Difference(old: old, new: new, stage: stage) }
                }
            } else if let shot = exhibit.new ?? exhibit.old {
                panel(shot, exhibit.new == nil ? stage.old : stage.new, stage.frame, nil)
            }
        }
        .padding(.horizontal, Staging.margin)
        .padding(.top, 18)
        .frame(width: width, height: stage.height, alignment: .topLeading)
        .background(Color.surface)
    }

    private func panel(_ shot: Shot, _ size: CGSize, _ frame: CGSize, _ title: String?) -> some View {
        captioned(caption(shot, title)) {
            Picture(shot: shot, size: size)
                .frame(width: frame.width, height: frame.height)
                .background { Ground(isClear: shot.isClear, isDark: shot.isLight) }
                .clipShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([title, "image", caption(shot, nil)].compactMap { $0 }.joined(separator: ", "))
    }

    private func captioned(_ text: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
            Text(text).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Color.muted).lineLimit(1)
                .frame(height: Staging.caption, alignment: .bottomLeading)
        }
    }

    private func caption(_ shot: Shot, _ title: String?) -> String {
        let size = shot.isExact ? "\(Int(shot.pixels.width)) × \(Int(shot.pixels.height))" : nil
        let bytes = Int64(shot.byteCount).formatted(.byteCount(style: .file))
        return [title, size, bytes].compactMap { $0 }.joined(separator: "  ")
    }
}

// What shows through an image is not its own colour, so it stands on squares that contrast with it.
private struct Ground: View {
    let isClear, isDark: Bool

    var body: some View {
        if isClear {
            SwiftUI.Canvas { context, size in
                let edge: CGFloat = 9
                context.fill(
                    Path(CGRect(origin: .zero, size: size)), with: .color(isDark ? Color(white: 0.13) : .white))
                var squares = Path()
                for row in 0...Int(size.height / edge) {
                    for column in stride(from: row % 2, through: Int(size.width / edge), by: 2) {
                        squares.addRect(
                            CGRect(x: CGFloat(column) * edge, y: CGFloat(row) * edge, width: edge, height: edge))
                    }
                }
                context.fill(squares, with: .color(isDark ? Color(white: 0.17) : Color(white: 0.955)))
            }
        } else {
            Color.raised
        }
    }
}

private struct Picture: View {
    @Environment(\.displayScale) private var scale
    let shot: Shot
    let size: CGSize
    @State private var image: CGImage?

    var body: some View {
        let edge = Int((max(size.width, size.height) * scale).rounded(.up))
        let shown = image ?? Darkroom.shared.image(shot, edge)
        ZStack {
            if let shown {
                Image(decorative: shown, scale: 1).resizable()
                    .interpolation(shot.pixels.width <= 64 && shot.pixels.height <= 64 ? .none : .high)
            }
        }
        .frame(width: size.width, height: size.height)
        .task(id: edge) {
            let ready = await Darkroom.shared.develop(shot, edge)
            if !Task.isCancelled { image = ready }
        }
    }
}

private struct Swipe: View {
    let old, new: Shot
    let stage: Staging
    @State private var share: CGFloat = 0.5

    var body: some View {
        let frame = stage.frame
        let place = (frame.width * share).rounded()
        ZStack {
            Ground(isClear: old.isClear || new.isClear, isDark: new.isLight)
            Picture(shot: old, size: stage.old).frame(width: frame.width, height: frame.height)
                .mask(alignment: .leading) { Rectangle().frame(width: place) }
            Picture(shot: new, size: stage.new).frame(width: frame.width, height: frame.height)
                .mask(alignment: .trailing) { Rectangle().frame(width: frame.width - place) }
        }
        .frame(width: frame.width, height: frame.height)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .leading) {
            Capsule().fill(Color(nsColor: Theme.attention)).frame(width: 3)
                .overlay {
                    Image(systemName: "arrow.left.and.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 28, height: 28)
                        .background(Color(nsColor: Theme.attention), in: .circle)
                }
                .offset(x: place - 1.5)
        }
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { share = min(1, max(0, $0.location.x / frame.width)) }
        )
        .pointerStyle(.columnResize)
        .accessibilityElement()
        .accessibilityLabel("Before and after")
        .accessibilityValue("\(Int((1 - share) * 100)) percent after")
        .accessibilityAdjustableAction { direction in
            share = min(1, max(0, share + (direction == .increment ? -0.1 : 0.1)))
        }
    }
}

private struct Difference: View {
    let old, new: Shot
    let stage: Staging

    var body: some View {
        ZStack {
            Color.black
            Picture(shot: old, size: stage.old)
            Picture(shot: new, size: stage.new).blendMode(.difference)
        }
        .compositingGroup()
        .frame(width: stage.frame.width, height: stage.frame.height)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Difference between before and after")
    }
}
