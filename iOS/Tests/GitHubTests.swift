import Foundation
import Testing

@testable import PocketCore

@Suite private struct GitHubTests {
    let project = Project("reader/project")!
    var id: PullID { PullID(project: project, number: 7) }

    private func client(_ token: String? = nil, offline: Bool = false) -> GitHub {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return GitHub(token: token, session: URLSession(configuration: configuration), offline: offline)
    }

    @Test func offlineStopsEvenAnAvailableHost() async {
        let api = client("example", offline: true)
        await #expect(throws: ReaderError.offline) { try await api.viewer() }
        await #expect(throws: ReaderError.offline) { try await api.pull(id) }
        await #expect(throws: ReaderError.offline) { try await api.comments(id) }
        await #expect(throws: ReaderError.offline) { try await api.files(id) }
    }

    @Test func openAndClosedPulls() async throws {
        let items = try await client().pulls(project, page: 2)
        #expect(items.map(\.state) == [.open, .draft, .closed, .merged])
        #expect(items.allSatisfy { $0.body.isEmpty && $0.additions == nil && $0.id.project == project })
        #expect(items.first?.author == "ghost")
        let pull = try await client().pull(id)
        #expect(pull.id == id)
        #expect(pull.revision == "base...head")
        // It answers how much was said, but leaves out the reviews.
        #expect(pull.commentCount == nil)
        #expect(pull.fileCount == 2)
        #expect(pull.author == "sam")
        #expect(pull.avatar?.host == "avatars.githubusercontent.com")
    }

    @Test func fullObjectsAndPaginationStayOnGitHub() async throws {
        let api = client(" example \n")
        #expect(try await api.viewer() == "sam")
        let files = try await api.files(id)
        #expect(files.items.map(\.path) == ["new.swift", "bytes"])
        #expect(files.warnings.isEmpty)
        let changed = try #require(files.items.first)
        #expect(changed.status == .renamed && changed.previousPath == "old.swift")
        #expect(files.items.last?.patch == nil)
        #expect(try await api.blob(project, sha: changed.sha) == Data("hello\n".utf8))
        let invalid = "refs/heads/main"
        await #expect(throws: ReaderError.message("No Git object is available for this file.")) {
            try await api.blob(project, sha: invalid)
        }
    }

    @Test func distinctGitPathsCanShareUnicodeSpelling() async throws {
        let files = try await client().files(PullID(project: project, number: 15))
        #expect(files.items.map { Array($0.path.utf8) } == [[0xC3, 0xA9], [0x65, 0xCC, 0x81]])
    }

    @Test func refreshOnlyRetainsMissingCommentsFromIncompleteChannels() async throws {
        let prior = client("example")
        let pull = try await prior.pull(id)
        let previous = try await Edition(pull: pull, changes: prior.files(id), comments: prior.comments(id))
        let cache = try JSONDecoder().decode(Edition.self, from: JSONEncoder().encode(previous))
        let reader = Reading(service: client("refresh"), disk: DiskStore(), scope: "test")
        let updated = try #require(try await reader.fetch(id, previous: cache, isForced: true))
        #expect(updated.comments.items.map(\.body) == ["New", "Review"])
        #expect(updated.comments.warnings.count == 2)

        let partial = Reading(service: client("missing-page"), disk: DiskStore(), scope: "test")
        let retried = try #require(try await partial.fetch(id, previous: cache, isForced: true))
        #expect(retried.comments.items.map(\.body) == ["Changed", "Reply", "Old", "Whole file"])
        #expect(retried.comments.warnings.count == 2)
    }

    @Test func distinctDiscussionsAndLines() async throws {
        let conversation = try await client().comments(id)
        #expect(conversation.warnings.isEmpty)
        try #require(conversation.items.map(\.body) == ["Discussion", "Review", "Code", "Reply", "Old", "Whole file"])
        let code = conversation.items[2]
        #expect(code.path == "new.swift" && code.line == 6 && code.startLine == 4 && code.isLeft)
        #expect(conversation.items[3].replyTo == code.id && !conversation.items[3].outdated)
        #expect(conversation.items[4].outdated && conversation.items[4].line == nil)
        #expect(!conversation.items[5].outdated && conversation.items[5].line == nil)
        #expect(conversation.items[0].url == nil)
        #expect(conversation.items[0].avatar?.absoluteString == "https://example.org:8443/avatar.png?size=128")
        #expect(conversation.items[1].url?.host == "github.com")
    }

    @Test func partialResultsAlwaysCarryWarnings() async throws {
        let api = client("example")
        let partial = PullID(project: project, number: 8)
        let files = try await api.files(partial)
        #expect(files.items.count == 1 && files.warnings.count == 1)
        let messages = try await api.comments(partial)
        #expect(messages.items.map(\.body) == ["Discussion"])
        #expect(messages.warnings.count == 2)
        await #expect(throws: ReaderError.offline) {
            try await api.comments(PullID(project: project, number: 9))
        }
    }

    @Test func rateLimitsAndMalformedResponsesAreDistinct() async throws {
        let api = client()
        await #expect(throws: ReaderError.message("GitHub rate limit reached. Try again in 60 seconds.")) {
            try await api.pull(PullID(project: project, number: 10))
        }
        await #expect(throws: ReaderError.message("GitHub returned an unreadable response.")) {
            try await api.pull(PullID(project: project, number: 11))
        }
        await #expect(throws: ReaderError.rejected) { _ = try await client("revoked").viewer() }
    }

    @Test func clippingAndRevisionChanges() async throws {
        let api = client("example")
        await #expect(throws: ReaderError.changed) {
            try await api.files(PullID(project: project, number: 13))
        }
        let batch = try await api.files(PullID(project: project, number: 14))
        #expect(batch.items.count == 30 && batch.warnings.count == 1)
    }

    @Test func largeAndCancelledDownloadsStop() async {
        let api = client("example")
        for character in ["b", "c"] {
            await #expect(throws: ReaderError.message("GitHub’s response exceeds the 5 MB reading limit.")) {
                try await api.blob(project, sha: String(repeating: character, count: 40))
            }
        }
        let loading = Task { try await api.pull(PullID(project: project, number: 12)) }
        try? await Task.sleep(for: .milliseconds(10))
        loading.cancel()
        await #expect(throws: CancellationError.self) { try await loading.value }
    }

    private final class Stub: URLProtocol, @unchecked Sendable {
        private static let sha = String(repeating: "a", count: 40)

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            let url = request.url!
            func finish(_ body: String, status: Int = 200, headers: [String: String] = [:]) {
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            guard url.scheme == "https", url.host == "api.github.com", request.httpMethod == "GET"
            else { return finish("", status: 418) }
            let auth = request.value(forHTTPHeaderField: "Authorization")
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let page = query.first { $0.name == "page" }?.value
            let next = ["Link": #"<https://example.org/untrusted>; rel="next""#]
            let route = String(url.path.dropFirst("/repos/reader/project/".count))
            let base = #""base":{"ref":"main","sha":"base"},"head":{"ref":"topic","sha":"head"}"#
            let updated = #""updated_at":"2026-12-01T12:00:00Z","title":"A","body":null"#
            let info = "\(base),\(updated)"
            let date = #""created_at":"2026-12-01T12:00:08Z""#
            switch route {
            case "" where url.path == "/user":
                if auth == "Bearer example" { return finish(#"{"login":"sam"}"#) }
                finish("", status: 401)
            case "pulls":
                guard auth == nil, page == "2", query.contains(URLQueryItem(name: "per_page", value: "30")),
                    query.contains(URLQueryItem(name: "state", value: "all")),
                    query.contains(URLQueryItem(name: "sort", value: "updated")),
                    query.contains(URLQueryItem(name: "direction", value: "desc"))
                else { return finish("", status: 418) }
                finish(
                    """
                    [{"number":1,"state":"open",\(info)},
                    {"number":2,"state":"open","draft":true,\(info)},
                    {"number":3,"state":"closed","draft":true,\(info)},
                    {"number":4,"state":"closed","merged_at":"2026-12-01T11:10:00Z",\(info)}]
                    """)
            case "pulls/7":
                finish(
                    """
                    {"number":7,"state":"open",\(info),"comments":2,"review_comments":4,"changed_files":2,
                    "user":{"login":"sam","avatar_url":"https://avatars.githubusercontent.com/u/88?v=4"}}
                    """)
            case "pulls/7/files", "pulls/8/files":
                guard auth == "Bearer example", query.contains(URLQueryItem(name: "per_page", value: "100")) else {
                    return finish("", status: 418)
                }
                if page == "1" {
                    finish(
                        """
                        [{"filename":"new.swift","status":"renamed","previous_filename":"old.swift",
                        "sha":"\(Self.sha)","patch":"+line","additions":1,"deletions":0}]
                        """, headers: next)
                } else if route == "pulls/7/files", page == "2" {
                    finish(#"[{"filename":"bytes","status":"removed","additions":0,"deletions":0}]"#)
                } else {
                    finish("", status: 503)
                }
            case "pulls/15/files":
                finish(
                    #"""
                    [{"filename":"\u00e9","status":"added","additions":1,"deletions":0},
                    {"filename":"e\u0301","status":"added","additions":1,"deletions":0}]
                    """#)
            case "pulls/7/reviews" where auth == "Bearer refresh":
                finish("", status: 503)
            case "pulls/7/comments" where auth == "Bearer refresh":
                finish("[]")
            case "issues/7/comments" where auth == "Bearer refresh":
                finish(#"[{"id":5,"body":"New","created_at":"2026-12-01T12:00:00Z"}]"#)
            case "pulls/7/reviews" where auth == "Bearer missing-page",
                "issues/7/comments" where auth == "Bearer missing-page":
                finish("[]")
            case "pulls/7/comments" where auth == "Bearer missing-page":
                if page == "1" {
                    finish(
                        #"[{"id":4,\#(date),"body":"Changed","path":"new.swift","side":"LEFT","line":6}]"#,
                        headers: next)
                } else {
                    finish("", status: 503)
                }
            case "issues/7/comments", "issues/8/comments":
                finish(
                    """
                    [{"id":4,"created_at":"2026-12-01T12:00:00Z","body":"Discussion","html_url":"file:///wrong",
                    "user":{"login":"someone","avatar_url":"https://example.org:8443/avatar.png?size=128"}}]
                    """)
            case "pulls/7/reviews":
                finish(
                    """
                    [{"id":2,"body":"Pending"},{"id":3,"body":"","submitted_at":"2026-12-01T12:00:02Z"},
                    {"id":4,"submitted_at":"2026-12-01T12:00:02Z","body":"Review",
                    "html_url":"https://github.com/reader/project/pull/7#review"}]
                    """)
            case "pulls/7/comments":
                finish(
                    """
                    [{"id":4,\(date),"body":"Code","path":"new.swift","side":"LEFT","start_line":4,"line":6},
                    {"id":5,\(date),"body":"Reply","in_reply_to_id":4},
                    {"id":6,\(date),"body":"Old","path":"old.swift","original_line":8,"line":null},
                    {"id":7,\(date),"body":"Whole file","path":"new.swift","subject_type":"file"}]
                    """)
            case "pulls/8/comments", "pulls/8/reviews":
                finish("", status: 403)
            case "pulls/13/files", "pulls/14/files":
                let duplicate = route == "pulls/13/files"
                let name = duplicate ? "file" : "file-" + (page ?? "")
                let body = #"[{"filename":"\#(name)","status":"modified","additions":1,"deletions":0}]"#
                finish(body, headers: duplicate && page == "2" ? [:] : next)
            case "pulls/10":
                finish("", status: 403, headers: ["Retry-After": "60"])
            case "pulls/11":
                finish("<html>")
            case "pulls/12":
                break
            case "git/blobs/\(Self.sha)":
                guard auth == "Bearer example",
                    request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.raw+json"
                else {
                    return finish("", status: 418)
                }
                finish("hello\n")
            case let route where route.hasPrefix("git/blobs/b"):
                finish("large", headers: ["Content-Length": "5242881"])
            case let route where route.hasPrefix("git/blobs/c"):
                finish(String(repeating: "x", count: 5_242_881))
            default:
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            }
        }
    }
}
