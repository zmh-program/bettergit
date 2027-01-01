import Foundation
import Testing

@testable import PocketCore

@Suite private struct ReviewMediaTests {
    private let url = URL(string: "https://img.shields.io/badge/P2-yellow?style=flat")!
    private let saved = URLCache(memoryCapacity: 1 << 20, diskCapacity: 0)

    @Test func arbitraryImageHostsAndQueries() {
        #expect(ReviewMedia.url(url.absoluteString) == url)
        #expect(
            ReviewMedia.url(" //example.org:8443/image.png?size=46&v=2 ")?.absoluteString
                == "https://example.org:8443/image.png?size=46&v=2")
        #expect(ReviewMedia.url("http://cdn.example/photos/a.jpg") != nil)
        #expect(ReviewMedia.url("file:///private") == nil)
        #expect(ReviewMedia.url("javascript:void(0)") == nil)
        #expect(ReviewMedia.url("https://a:b@example.org/image") == nil)
    }

    @Test func embeddedImagesAreAvailableOffline() async throws {
        let source = try #require(ReviewMedia.url("data:image/svg+xml;base64,PHN2Zy8+"))
        let media = ReviewMedia(saved: saved, offline: true)
        let result = await media.load(source) { data, _ in .init(image: data) }
        #expect(result == Data("<svg/>".utf8))
    }

    @Test func validResponseReplacesBadCacheAndRenderedBadgeSurvivesOffline() async throws {
        let request = URLRequest(url: url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        saved.storeCachedResponse(CachedURLResponse(response: response, data: Data("error".utf8)), for: request)
        let media = online()
        let first = await media.load(url) { data, _ -> ReviewMedia.Decoded<String>? in
            guard data == Data("<svg/>".utf8) else { return nil }
            return .init(image: "badge", renderedPNG: Data("rendered".utf8))
        }
        #expect(first == "badge")
        let offline = ReviewMedia(saved: saved, offline: true)
        let second = await offline.load(url) { data, rendered in
            ReviewMedia.Decoded(image: rendered && data == Data("rendered".utf8))
        }
        #expect(second == true)
    }

    @Test func blockedPlaintextImagesUseHTTPSWithoutLosingQueriesOrOfflineAccess() async throws {
        let source = try #require(ReviewMedia.url("http://images.example:80/a.png?part=3&name=b%20c"))
        let result = await online().load(source) { bytes, _ in .init(image: bytes) }
        #expect(result == Data("<svg/>".utf8))
        let offline = ReviewMedia(saved: saved, offline: true)
        let restored = await offline.load(source) { bytes, _ in .init(image: bytes) }
        #expect(restored == result)
    }

    @Test func brokenImagesAreNotCached() async {
        let media = online()
        let invalid: Data? = await media.load(url) { _, _ in nil }
        #expect(invalid == nil)
        #expect(saved.cachedResponse(for: URLRequest(url: url)) == nil)
        let good = await media.load(url) { bytes, _ in .init(image: bytes) }
        #expect(good == Data("<svg/>".utf8))
        let offline = ReviewMedia(saved: saved, offline: true)
        let restored = await offline.load(url) { bytes, rendered in
            ReviewMedia.Decoded(image: !rendered && bytes == Data("<svg/>".utf8))
        }
        #expect(restored == true)
    }

    private func online() -> ReviewMedia {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageStub.self]
        configuration.httpAdditionalHeaders = ["Authorization": "test", "Cookie": "test"]
        return ReviewMedia(configuration: configuration, saved: saved, offline: false)
    }

    private final class ImageStub: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            if request.url?.scheme == "http" {
                client?.urlProtocol(self, didFailWithError: URLError(.appTransportSecurityRequiresSecureConnection))
                return
            }
            if request.url?.host == "images.example" {
                #expect(request.url?.absoluteString == "https://images.example/a.png?part=3&name=b%20c")
            }
            let response = HTTPURLResponse(
                url: URL(string: "https://cdn.example.org/redirect")!, statusCode: 200, httpVersion: nil,
                headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("<svg/>".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
