import SwiftUI
import UIKit

extension Project {
    // The picture of who it belongs to.
    var picture: URL? { URL(string: "https://github.com/\(owner).png?size=96") }
}

// Without a picture it is the first letter, and an empty round while that is not known, so that no letter shows up
// only to give way to the picture.
struct Avatar: View {
    private struct Face {
        let name: String
        let url: URL
        let image: UIImage
    }

    let name: String
    let url: URL?
    let isRound: Bool
    // Its address is still on the way.
    let isAwaited: Bool
    private let base: CGFloat
    @ScaledMetric private var scaled: CGFloat
    @State private var face: Face?
    @State private var isMissing = false

    init(name: String, url: URL?, size: CGFloat = 22, isRound: Bool = true, isAwaited: Bool = false) {
        self.name = name
        self.url = url.map(Self.sized)
        (self.isRound, self.isAwaited) = (isRound, isAwaited)
        base = size
        _scaled = ScaledMetric(wrappedValue: size, relativeTo: .subheadline)
    }

    // It grows with the text, but not until there is no room left for a name.
    private var size: CGFloat { min(scaled, base * 1.5) }

    // A list and a page have different addresses for the same face, so the old picture stays until the new one is here.
    private var image: UIImage? {
        if let face, face.url == url { return face.image }
        return url.flatMap(ReviewImages.shared.cached) ?? (face?.name == name ? face?.image : nil)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isRound ? size / 2 : size * 0.26, style: .continuous)
        ZStack {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high)
            } else if isMissing || (url == nil && !isAwaited) {
                Text(name.prefix(1).uppercased()).font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(Color.primary.opacity(0.08), in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5) }
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url, face?.url != url else { return }
            var image = ReviewImages.shared.cached(url)
            if image == nil { image = await ReviewImages.shared.image(url, width: 40) }
            guard !Task.isCancelled else { return }
            if let image { face = Face(name: name, url: url, image: image) }
            isMissing = image == nil
        }
    }

    private static func sized(_ url: URL) -> URL {
        guard url.host() == "avatars.githubusercontent.com" else { return url }
        return url.appending(queryItems: [URLQueryItem(name: "s", value: "96")])
    }
}
