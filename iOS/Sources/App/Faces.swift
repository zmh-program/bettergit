import SwiftUI
import UIKit

// Pictures from GitHub, kept on the phone so they are there without a connection.
@MainActor
final class Faces {
    static let shared = Faces()

    private let images = NSCache<NSURL, UIImage>()
    private var requests: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession
    private let saved = URLCache(
        memoryCapacity: 4 << 20, diskCapacity: 80 << 20, directory: URL.cachesDirectory.appending(path: "Pictures"))

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
        images.totalCostLimit = 48 << 20
    }

    func cached(_ url: URL) -> UIImage? { images.object(forKey: url as NSURL) }

    // A picture that several views wait for is asked for once.
    func image(_ url: URL, width: CGFloat) async -> UIImage? {
        if let image = cached(url) { return image }
        if let request = requests[url] { return await request.value }
        let request = Task { [session, saved] () -> UIImage? in
            guard let data = await Self.data(url, session, saved), let image = UIImage(data: data) else { return nil }
            let scale = min(width * 3 / max(image.size.width * image.scale, 1), 1)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            return await image.byPreparingThumbnail(ofSize: size) ?? image
        }
        requests[url] = request
        let image = await request.value
        requests[url] = nil
        if let image {
            let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
            images.setObject(image, forKey: url as NSURL, cost: cost)
        }
        return image
    }

    // A picture is kept under the address that was asked for, as the one of a project leads on to another.
    @concurrent private static func data(_ url: URL, _ session: URLSession, _ saved: URLCache) async -> Data? {
        let request = URLRequest(url: url)
        if let found = saved.cachedResponse(for: request) { return found.data }
        guard ProcessInfo.processInfo.environment["BETTERGIT_OFFLINE"] != "1",
            let (data, response) = try? await session.data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        saved.storeCachedResponse(CachedURLResponse(response: response, data: data), for: request)
        return data
    }

    static func owner(of project: Project) -> URL? {
        project.slug.split(separator: "/").first.flatMap { URL(string: "https://github.com/\($0).png?size=96") }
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
            if let image = image ?? url.flatMap(Faces.shared.cached) {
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
            image = url.flatMap(Faces.shared.cached)
            guard image == nil, let url else { return }
            let loaded = await Faces.shared.image(url, width: 40)
            guard !Task.isCancelled else { return }
            (image, isMissing) = (loaded, loaded == nil)
        }
    }

    private static func sized(_ url: URL) -> URL {
        guard url.host() == "avatars.githubusercontent.com" else { return url }
        return url.appending(queryItems: [URLQueryItem(name: "s", value: "96")])
    }
}

// A picture in a description or a comment. Only GitHub is asked for one, as any other host would learn who reads.
struct Picture: View {
    let title: String
    let url: URL
    @State private var image: UIImage?
    @State private var isMissing = false

    private var isOnGitHub: Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }

    var body: some View {
        Link(destination: url) {
            if let image = image ?? Faces.shared.cached(url) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(maxWidth: image.size.width, maxHeight: 420, alignment: .leading)
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.hairline)
                    }
            } else {
                Label(title.isEmpty ? "Image" : title, systemImage: "photo").font(.subheadline)
                    .foregroundStyle(Color.attention)
            }
        }
        .accessibilityLabel(title.isEmpty ? "Image" : title)
        .task(id: url) {
            guard isOnGitHub, image == nil else { return }
            image = await Faces.shared.image(url, width: 400)
        }
    }
}
