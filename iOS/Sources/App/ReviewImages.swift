import UIKit
import WebKit

@MainActor
final class ReviewImages {
    static let shared = ReviewImages()

    private let media = ReviewMedia()
    private let images = NSCache<NSURL, UIImage>()
    private var requests: [URL: Task<UIImage?, Never>] = [:]
    // Goes up when everything is cleared, so nothing that was on its way comes back.
    private var edition = 0
    private lazy var svg = SVGRenderer()

    private init() {
        images.totalCostLimit = 48 << 20
    }

    func cached(_ url: URL) -> UIImage? { images.object(forKey: url as NSURL) }

    func image(_ url: URL, width: CGFloat) async -> UIImage? {
        if let image = cached(url) { return image }
        if let request = requests[url] { return await request.value }
        let request = Task { await load(url, width: width) }
        requests[url] = request
        let asked = edition
        let image = await request.value
        guard asked == edition else { return nil }
        requests[url] = nil
        if let image {
            let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
            images.setObject(image, forKey: url as NSURL, cost: cost)
        }
        return image
    }

    // As sharp as it is, to look at it closely. It is too large to be kept.
    func large(_ url: URL) async -> UIImage? { await load(url, width: 1_200) }

    func picture(_ data: Data, width: CGFloat) async -> UIImage? { await decode(data, false, width)?.image }

    // Reads a file of a repository for an account, as only the API lets it see those of a private one.
    var files: (@Sendable (FileModel.Place) async throws -> Data)?

    private func load(_ url: URL, width: CGFloat) async -> UIImage? {
        // A picture beside a text is named by the page it has on GitHub.
        if url.host == "github.com", case .file(let place)? = Destination(url) {
            if let files {
                return if let data = try? await files(place) { await picture(data, width: width) } else { nil }
            }
            let raw = place.project.url.appending(path: "raw/\(place.commit ?? "HEAD")/\(place.path)")
            return await media.load(raw) { await self.decode($0, $1, width) }
        }
        return await media.load(url) { await self.decode($0, $1, width) }
    }

    private func decode(_ data: Data, _ rendered: Bool, _ width: CGFloat) async -> ReviewMedia.Decoded<UIImage>? {
        if rendered { return UIImage(data: data, scale: 3).map { .init(image: $0) } }
        if let image = UIImage(data: data) {
            let scale = min(width * 3 / max(image.size.width * image.scale, 1), 1)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            return .init(image: await image.byPreparingThumbnail(ofSize: size) ?? image)
        }
        guard data.range(of: Data("<svg".utf8)) != nil, let png = await svg.render(data),
            let image = UIImage(data: png, scale: 3)
        else { return nil }
        return .init(image: image, renderedPNG: png)
    }

    #if DEBUG
        func seed(_ image: UIImage, for url: URL) { images.setObject(image, forKey: url as NSURL) }
    #endif

    var bytes: Int { media.bytes }

    func clear() {
        edition += 1
        for request in requests.values { request.cancel() }
        requests = [:]
        images.removeAllObjects()
        media.clear()
    }
}

// WebKit handles SVG text, fonts and filters that UIImage cannot decode.
// Only a local image is drawn. No document from a review is loaded or evaluated.
@MainActor
private final class SVGRenderer {
    private let view: WKWebView

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        view = WKWebView(frame: .zero, configuration: configuration)
    }

    func render(_ data: Data) async -> Data? {
        let draw = """
            const image = new Image();
            image.src = 'data:image/svg+xml;base64,' + source;
            await image.decode();
            const w = image.naturalWidth, h = image.naturalHeight;
            if (!w || !h) return null;
            const scale = Math.min(1, 400 / w, 2048 / h);
            const canvas = document.createElement('canvas');
            canvas.width = Math.max(1, Math.round(w * scale * 3));
            canvas.height = Math.max(1, Math.round(h * scale * 3));
            canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height);
            return canvas.toDataURL('image/png').split(',')[1];
            """
        guard
            let encoded = try? await view.callAsyncJavaScript(
                draw, arguments: ["source": data.base64EncodedString()], in: nil, contentWorld: .defaultClient)
                as? String
        else { return nil }
        return Data(base64Encoded: encoded)
    }
}
