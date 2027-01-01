import SwiftUI
import UIKit

// A picture in a description or a comment.
struct Media: Hashable, Sendable {
    let title: String
    let url: URL
    // What its tag asks for.
    var width, height: CGFloat?
    var link: URL?

    var name: String { title.isEmpty ? "Image" : title }

    // The size it is meant to have, which is known before the picture is there when its tag has both measures.
    func size(_ image: UIImage?) -> CGSize? {
        let own = image?.size ?? CGSize(width: width ?? 0, height: height ?? 0)
        guard own.width > 0, own.height > 0 else { return nil }
        let ratio = own.width / own.height
        let width = width ?? height.map { $0 * ratio } ?? own.width
        return CGSize(width: width, height: width / ratio)
    }

    // Badges, buttons and symbols stand in a line like words.
    static func isSmall(_ size: CGSize) -> Bool { size.height <= 36 && size.width <= 260 }
}

// Words with the pictures among them. Small ones stand in the line, and larger ones have the page to themselves.
struct Phrase: View {
    let parts: [Markdown.Part]
    var style = Font.TextStyle.subheadline
    var weight = Font.Weight.regular
    @ScaledMetric(relativeTo: .subheadline) private var scale: CGFloat = 1
    @State private var images: [URL: UIImage] = [:]
    @State private var missing: Set<URL> = []

    private enum Stretch {
        case words([Markdown.Part])
        case row([Media])
        case picture(Media)
    }

    var body: some View {
        let urls = parts.compactMap { if case .media(let media) = $0 { media.url } else { nil } }
        if urls.isEmpty {
            words(parts)
        } else {
            let stretches = stretches
            VStack(alignment: .leading, spacing: 10) {
                ForEach(stretches.indices, id: \.self) { index in
                    switch stretches[index] {
                    case .words(let parts): words(parts)
                    case .row(let media): Flow { ForEach(media.indices, id: \.self) { small(media[$0]) } }
                    case .picture(let media): Picture(media: media, image: image(media))
                    }
                }
            }
            .task(id: urls) {
                await withTaskGroup(of: Void.self) { group in
                    for url in Set(urls) where images[url] == nil { group.addTask { await load(url) } }
                }
            }
        }
    }

    private func image(_ media: Media) -> UIImage? { images[media.url] ?? ReviewImages.shared.cached(media.url) }

    private func load(_ url: URL) async {
        let image = await ReviewImages.shared.image(url, width: 400)
        guard !Task.isCancelled else { return }
        if let image { images[url] = image } else { missing.insert(url) }
    }

    // A picture inside a text can't be pressed, so one that leads somewhere has a row beside the words.
    private var stretches: [Stretch] {
        var result: [Stretch] = []
        var line: [Markdown.Part] = []
        var media: [Media] = []
        func close() {
            let isBlank = Markdown.trimmed(line).isEmpty
            if !media.isEmpty, media.contains(where: { $0.link != nil }) || !line.contains(where: \.isText) {
                result.append(.row(media))
            } else if !isBlank {
                result.append(.words(Markdown.trimmed(line)))
            }
            (line, media) = ([], [])
        }
        for part in parts {
            switch part {
            case .text:
                if part.hasWords, media.contains(where: { $0.link != nil }) { close() }
            case .media(let next):
                if !missing.contains(next.url), let size = next.size(image(next)), !Media.isSmall(size) {
                    close()
                    result.append(.picture(next))
                    continue
                }
                if next.link != nil, line.contains(where: \.hasWords) { close() }
                media.append(next)
            }
            line.append(part)
        }
        close()
        return result
    }

    private func words(_ parts: [Markdown.Part]) -> some View {
        parts.dropFirst().reduce(parts.first.map(text) ?? Text(verbatim: "")) { Text("\($0)\(text($1))") }
            .font(.system(style).weight(weight)).lineSpacing(3).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func text(_ part: Markdown.Part) -> Text {
        switch part {
        case .text(let text): return Text(text)
        case .media(let media):
            if let picture = fitted(media) {
                // Its middle is level with the middle of the capitals.
                let capitals = UIFont.preferredFont(forTextStyle: style.uiKit).capHeight
                return Text(Image(uiImage: picture)).baselineOffset((capitals - picture.size.height) / 2)
                    .accessibilityLabel(media.name)
            }
            var name = AttributedString(media.name)
            name.foregroundColor = .muted
            if missing.contains(media.url) { (name.link, name.foregroundColor) = (media.url, .attention) }
            return Text(name)
        }
    }

    @ViewBuilder private func small(_ media: Media) -> some View {
        if let picture = fitted(media) {
            if let link = media.link {
                Link(destination: link) { Image(uiImage: picture) }.accessibilityLabel(media.name)
            } else {
                Image(uiImage: picture).accessibilityLabel(media.name)
            }
        } else if missing.contains(media.url) {
            Link(destination: media.link ?? media.url) { label(media).foregroundStyle(Color.attention) }
        } else {
            Patience { label(media).foregroundStyle(Color.muted) }
        }
    }

    // A label of the system has another shape in the row of a table.
    private func label(_ media: Media) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "photo").imageScale(.small)
            Text(media.name).multilineTextAlignment(.leading)
        }
        .font(.system(style))
    }

    // A small picture grows with the text, up to the width of a narrow page.
    private func fitted(_ media: Media) -> UIImage? {
        guard let image = image(media), let size = media.size(image) else { return nil }
        let scale = min(scale, 300 / size.width)
        guard let picture = image.cgImage else { return image }
        return UIImage(
            cgImage: picture, scale: image.scale * image.size.width / (size.width * scale),
            orientation: image.imageOrientation)
    }
}

private struct Picture: View {
    let media: Media
    let image: UIImage?
    @Environment(Stage.self) private var stage
    @Environment(\.openURL) private var openURL

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let size = media.size(image) ?? CGSize(width: 1, height: 1)
        let share = min(420 / size.height, 1)
        Button {
            // One that leads nowhere is there to be looked at.
            if let link = media.link { openURL(link) } else { stage.sheet = .picture(media) }
        } label: {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().transition(.opacity)
                } else {
                    Color.primary.opacity(0.05)
                }
            }
            .aspectRatio(size, contentMode: .fit)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.hairline) }
            .frame(maxWidth: size.width * share, maxHeight: size.height * share, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(Pressable())
        .accessibilityLabel(media.name)
        .accessibilityAddTraits(.isImage)
    }
}

// Keeps what is inside from getting wider, also where there is no end to the room.
struct Narrow: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(narrowed(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: narrowed(proposal))
    }

    private func narrowed(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? limit, limit), height: proposal.height)
    }
}

extension Markdown.Part {
    fileprivate var isText: Bool {
        guard case .text(let text) = self else { return false }
        return !text.characters.allSatisfy(\.isWhitespace)
    }
}

extension Font.TextStyle {
    fileprivate var uiKit: UIFont.TextStyle {
        switch self {
        case .title3: .title3
        case .headline: .headline
        case .footnote: .footnote
        default: .subheadline
        }
    }
}
