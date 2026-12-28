import Foundation
import ImageIO

struct Portrait: Codable {
    let url: URL
    let data: Data
    let saved: Date

    static let limit = 256 * 1024
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    static func source(_ string: String) -> URL? {
        guard let url = URL(string: string), url.scheme == "https", url.host == "avatars.githubusercontent.com",
            url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
            url.pathComponents.count == 3, ["u", "in"].contains(url.pathComponents[1]),
            url.lastPathComponent.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }
        return url
    }

    static func download(_ url: URL) async throws -> Data {
        try Connectivity.check()
        let (bytes, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= limit,
            response.mimeType?.hasPrefix("image/") == true
        else { throw GitHub.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw GitHub.unavailable }
            data.append(byte)
        }
        return data
    }

    static func thumbnail(_ data: Data) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        let output = NSMutableData()
        guard data.count <= limit, let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source) as String?,
            ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp"].contains(type),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let encoder = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
        else { throw GitHub.unavailable }
        CGImageDestinationAddImage(encoder, image, nil)
        guard CGImageDestinationFinalize(encoder) else { throw GitHub.unavailable }
        return output as Data
    }
}

extension Reader {
    package func avatar(for login: String, url: String? = nil) async -> Data? {
        await avatar(for: login, url: url, download: Portrait.download)
    }

    func avatar(
        for login: String, url: String?, download: @escaping @Sendable (URL) async throws -> Data
    ) async -> Data? {
        guard !Task.isCancelled, !login.isEmpty,
            login.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_[]".contains($0)) })
        else { return nil }
        let key = "avatar/" + login.lowercased()
        let prior: Portrait? = store.get(key)
        guard let url else { return prior?.data }
        guard let source = Portrait.source(url) else { return nil }
        if let prior, prior.url == source {
            if Date().timeIntervalSince(prior.saved) >= 86400 {
                Task(priority: .utility) { _ = try? await refreshPortrait(key, source, download) }
            }
            return prior.data
        }
        do {
            return try await refreshPortrait(key, source, download)
        } catch {
            // GitHub logins can change hands. Only reuse a previous image for the same account ID.
            return prior?.url.path == source.path ? prior?.data : nil
        }
    }

    private func refreshPortrait(
        _ key: String, _ source: URL, _ download: @escaping @Sendable (URL) async throws -> Data
    ) async throws -> Data {
        let started = Date()
        let data = try await portraits.value(source.absoluteString) {
            let bytes = try await download(source)
            try Task.checkCancellation()
            return try Portrait.thumbnail(bytes)
        }
        let current: Portrait? = store.get(key)
        if current?.saved ?? .distantPast < started {
            store.put(key, Portrait(url: source, data: data, saved: started))
        }
        return data
    }
}
