import Foundation

struct ReviewMedia: Sendable {
    private let session: URLSession
    private let saved: URLCache
    private let offline: Bool

    static func url(_ value: String?) -> URL? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            let url = URL(string: value.hasPrefix("//") ? "https:" + value : value)
        else { return nil }
        if value.prefix(11).lowercased() == "data:image/" { return url }
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
            url.host?.isEmpty == false, url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    init(
        configuration: URLSessionConfiguration = .ephemeral,
        saved: URLCache = URLCache(
            memoryCapacity: 4 << 20, diskCapacity: 80 << 20,
            directory: URL.cachesDirectory.appending(path: "Pictures")),
        offline: Bool = ProcessInfo.processInfo.environment["BETTERGIT_OFFLINE"] == "1"
    ) {
        configuration.httpAdditionalHeaders = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration)
        self.saved = saved
        self.offline = offline
    }

    // The database takes some room by itself, also when there is nothing in it.
    var bytes: Int { max(saved.currentDiskUsage - 128 * 1_024, 0) }

    func clear() { saved.removeAllCachedResponses() }

    struct Decoded<Image: Sendable>: Sendable {
        let image: Image
        var renderedPNG: Data?
    }

    @concurrent func load<Image: Sendable>(
        _ source: URL, decode: @Sendable (Data, Bool) async -> Decoded<Image>?
    ) async -> Image? {
        guard let url = Self.url(source.absoluteString) else { return nil }
        if url.scheme?.lowercased() == "data" {
            guard let bytes = try? Data(contentsOf: url) else { return nil }
            return await decode(bytes, false)?.image
        }

        let request = URLRequest(url: url)
        if let entry = saved.cachedResponse(for: request) {
            let rendered = entry.userInfo?["renderedSVG"] as? Bool == true
            if let decoded = await decode(entry.data, rendered) { return decoded.image }
            saved.removeCachedResponse(for: request)
        }
        guard !offline, !Task.isCancelled,
            let (data, response) = try? await download(url),
            (response as? HTTPURLResponse)?.statusCode == 200,
            let decoded = await decode(data, false), !Task.isCancelled
        else { return nil }

        // Cache only decodable images, under the original URL even after a CDN redirect.
        let entry = CachedURLResponse(
            response: response, data: decoded.renderedPNG ?? data,
            userInfo: ["renderedSVG": decoded.renderedPNG != nil], storagePolicy: .allowed)
        saved.storeCachedResponse(entry, for: request)
        return decoded.image
    }

    private func download(_ url: URL) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(from: url)
        } catch let error as URLError where error.code == .appTransportSecurityRequiresSecureConnection {
            guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                parts.scheme?.lowercased() == "http"
            else { throw error }
            parts.scheme = "https"
            if parts.port == 80 { parts.port = nil }
            guard let secure = parts.url else { throw error }
            return try await session.data(from: secure)
        }
    }
}
