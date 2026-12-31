import SwiftUI
import UIKit

extension Project {
    // The picture of who it belongs to.
    var picture: URL? {
        slug.split(separator: "/").first.flatMap { URL(string: "https://github.com/\($0).png?size=96") }
    }
}

// Without a picture it is the first letter, and an empty round while that is not known, so that no letter shows up
// only to give way to the picture.
struct Avatar: View {
    let name: String
    let url: URL?
    var isRound = true
    @ScaledMetric private var size: CGFloat
    @State private var image: UIImage?
    @State private var isMissing = false

    init(name: String, url: URL?, size: CGFloat = 22, isRound: Bool = true) {
        self.name = name
        self.url = url.map(Self.sized)
        self.isRound = isRound
        _size = ScaledMetric(wrappedValue: size, relativeTo: .subheadline)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isRound ? size / 2 : size * 0.26, style: .continuous)
        ZStack {
            if let image = image ?? url.flatMap(ReviewImages.shared.cached) {
                Image(uiImage: image).resizable().interpolation(.high)
            } else if isMissing || url == nil {
                Text(name.prefix(1).uppercased()).font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(Color.muted)
            }
        }
        .frame(width: size, height: size)
        .background(Color.primary.opacity(0.08), in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5) }
        .accessibilityHidden(true)
        .task(id: url) {
            image = url.flatMap(ReviewImages.shared.cached)
            guard image == nil, let url else { return }
            let loaded = await ReviewImages.shared.image(url, width: 40)
            guard !Task.isCancelled else { return }
            (image, isMissing) = (loaded, loaded == nil)
        }
    }

    private static func sized(_ url: URL) -> URL {
        guard url.host() == "avatars.githubusercontent.com" else { return url }
        return url.appending(queryItems: [URLQueryItem(name: "s", value: "96")])
    }
}
