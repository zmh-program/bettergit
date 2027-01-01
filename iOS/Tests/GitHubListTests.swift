import Foundation
import Testing

@testable import PocketCore

@Suite private struct GitHubListTests {
    private let since = Date(timeIntervalSince1970: 1_798_000_000)

    private func client(_ token: String? = "example") -> GitHub {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return GitHub(token: token, session: URLSession(configuration: configuration), offline: false)
    }

    @Test func oneRequestFillsTheInboxAndMissingFieldsDoNotLoseARow() async throws {
        let projects = (1...7).map { Project("team/app\($0)")! }
        let feed = try await client().inbox(projects, closedSince: since)
        let requested = try #require(feed.requested?.first)
        #expect(requested.id == PullID(project: Project("team/app1")!, number: 1))
        #expect(requested.checks == .failing && requested.decision == .changesRequested)
        #expect(requested.commentCount == 5 && requested.additions == 822 && requested.head == "head")
        #expect(requested.author == "sam" && requested.commitCount == 4)
        // The last one who said something comes last. Somebody took a review back, and somebody else is gone.
        #expect(requested.reviewers?.map(\.name) == ["ghost", "jo", "mia"])
        #expect(requested.reviewers?.map(\.verdict) == [.approved, .approved, .changesRequested])
        // The token may not read the checks of this one, and its author is gone.
        let authored = try #require(feed.authored?.first)
        #expect(authored.checks == nil && authored.decision == nil && authored.author == "ghost")
        #expect(authored.state == .draft && authored.reviewers == nil && authored.commitCount == nil)
        // A row that cannot be read leaves the others.
        #expect(feed.projects?.map(\.id.number) == [3, 4])
        #expect(feed.closedProjects?.map(\.state) == [.merged, .closed])
        #expect(feed.cut == [.projects])
        #expect(feed.warnings.isEmpty)
    }

    @Test func aPartThatFailsIsNamedAndTheRestIsKept() async throws {
        let feed = try await client("partial").inbox([], closedSince: since)
        #expect(feed.requested == nil && feed.authored?.count == 1)
        #expect(feed.warnings.count == 1)
        await #expect(throws: ReaderError.message("API rate limit exceeded")) {
            try await client("empty").inbox([], closedSince: since)
        }
        await #expect(throws: ReaderError.rejected) {
            try await client("revoked").inbox([], closedSince: since)
        }
    }

    @Test func aGuestSearchesPinnedProjects() async throws {
        let projects = (1...6).map { Project("team/app\($0)")! }
        let feed = try await client(nil).inbox(projects, closedSince: since)
        #expect(feed.requested == [] && feed.authored == [])
        #expect(feed.projects?.map(\.id.number) == [1, 2])
        #expect(feed.projects?.map(\.state) == [.open, .draft])
        #expect(feed.closedProjects?.map(\.state) == [.merged])
        // It only counts the conversation, which would pass for everything that was said.
        #expect(feed.projects?.first?.commentCount == nil && feed.projects?.first?.head.isEmpty == true)
        // The sixth was deleted, which GitHub answers with an error for the whole search.
        #expect(feed.warnings == ["GitHub can’t find team/app6."])
    }

    @Test func aProjectIsReadPageByPage() async throws {
        let project = Project("team/app1")!
        let api = client()
        let first = try await api.pulls(project, .past, after: nil)
        #expect(first.items.map(\.id.number) == [1] && first.next == "Y3Vyc29y")
        let last = try await api.pulls(project, .past, after: first.next)
        #expect(last.items.map(\.id.number) == [2] && last.next == nil)
        await #expect(throws: ReaderError.offline) {
            try await client("offline").pulls(project, .open, after: nil)
        }
        // GraphQL gave up on it, and the plain list answers.
        let plain = try await client("slow").pulls(project, .past, after: nil)
        #expect(plain.items.map(\.state) == [.closed, .merged] && plain.next == nil)
    }

    @Test func repositoriesAndTheirSearch() async throws {
        let api = client()
        let page = try await api.repositories(page: 1)
        #expect(page.items.map(\.project.slug) == ["sam/notes", "team/app1"])
        #expect(page.items.map(\.isPrivate) == [true, false] && page.next == "2")
        #expect(try await api.repositories(matching: "Swift-T").map(\.id) == ["found/plain"])
        #expect(try await api.repositories(matching: "team/ap").map(\.id) == ["found/owner"])
        #expect(try await api.repositories(matching: "nobody/ap").isEmpty)
        #expect(try await api.repositories(matching: " / ").isEmpty)
    }

    @Test func marksInATitleAreNotReadAsSyntax() async throws {
        #expect(GitHub.words(#"fix(memory): "retry" NOT_failed #271"#) == "fix memory retry not_failed 271")
        let found = try await client().pulls(matching: "fix(memory):", in: [Project("team/app1")!])
        #expect(found.map(\.id.number) == [7, 8, 9])
        #expect(try await client(nil).pulls(matching: "fix(memory):", in: []).map(\.id.number) == [1])
        for token in ["example", nil] {
            let project = Project("team/app1")!
            #expect(try await client(token).pulls(matching: "fix(memory):", only: project).map(\.id.number) == [6])
        }
    }

    @Test func aProfileCarriesTheEndOfItsToken() async throws {
        let profile = try await client().profile()
        #expect(profile.login == "sam" && profile.name == "Sam Doe")
        #expect(profile.expires == Date(timeIntervalSince1970: 1_798_761_600))
        #expect(GitHub.date("2027-01-01 02:00:00 +0200") == profile.expires)
        #expect(GitHub.date("soon") == nil)
    }

    @Test func anApprovalWithoutTextIsKept() async throws {
        let comments = try await client().comments(PullID(project: Project("team/app1")!, number: 1))
        #expect(comments.items.map(\.verdict) == [.approved, .changesRequested, nil, .dismissed])
        #expect(comments.items.map(\.hasText) == [false, true, true, false])
    }

    private final class Stub: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        private var body: Data {
            guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                data.append(contentsOf: buffer[..<count])
            }
            return data
        }

        private func finish(_ body: String, status: Int = 200, headers: [String: String] = [:]) {
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        private func row(_ number: Int, _ project: String, state: String = "OPEN", _ more: String = "") -> String {
            """
            {"number":\(number),"title":"A","state":"\(state)","updatedAt":"2026-12-01T12:00:00Z",
            "repository":{"nameWithOwner":"\(project)"},"headRefOid":"head"\(more.isEmpty ? "" : ",")\(more)}
            """
        }

        private func results(_ rows: [String], count: Int? = nil) -> String {
            #"{"issueCount":\#(count ?? rows.count),"nodes":[\#(rows.joined(separator: ","))]}"#
        }

        override func startLoading() {
            let url = request.url!
            guard url.scheme == "https", url.host == "api.github.com" else { return finish("", status: 418) }
            let auth = request.value(forHTTPHeaderField: "Authorization")?.replacing("Bearer ", with: "")
            if auth == "revoked" { return finish("", status: 401) }
            if auth == "offline" {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            if url.path == "/graphql" { return graph(auth) }
            guard request.httpMethod == "GET" else { return finish("", status: 418) }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            switch url.path {
            case "/user":
                finish(
                    #"{"login":"sam","name":"Sam Doe","avatar_url":"https://example.org/a.png"}"#,
                    headers: ["github-authentication-token-expiration": "2027-01-01 00:00:00 UTC"])
            case "/user/repos":
                guard value("sort") == "pushed", value("page") == "1" else { return finish("", status: 418) }
                finish(
                    """
                    [{"full_name":"sam/notes","private":true},{"full_name":"team/app1","private":false,"description":"A"}]
                    """, headers: ["Link": #"<https://example.org>; rel="next""#])
            case "/search/repositories":
                switch value("q") {
                case "swift-t in:name fork:true": finish(#"{"items":[{"full_name":"found/plain"}]}"#)
                case "ap in:name user:team fork:true": finish(#"{"items":[{"full_name":"found/owner"}]}"#)
                default: finish("", status: 422)
                }
            case "/search/issues": issues(value("q") ?? "", isAdvanced: value("advanced_search") == "true")
            case "/repos/team/app1/pulls":
                guard value("state") == "closed" else { return finish("", status: 418) }
                let info = #""base":{"ref":"main","sha":"a"},"head":{"ref":"b","sha":"b"},"title":"A""#
                finish(
                    """
                    [{"number":1,"state":"closed","updated_at":"2026-12-01T12:00:00Z",\(info)},
                    {"number":2,"state":"closed","merged_at":"2026-12-01T12:00:00Z",
                    "updated_at":"2026-12-01T12:00:00Z",\(info)}]
                    """)
            case "/repos/team/app1/pulls/1/reviews":
                finish(
                    """
                    [{"id":1,"state":"APPROVED","body":"","submitted_at":"2026-12-01T12:00:01Z"},
                    {"id":2,"state":"CHANGES_REQUESTED","body":"No","submitted_at":"2026-12-01T12:00:02Z"},
                    {"id":3,"state":"COMMENTED","body":"Hm","submitted_at":"2026-12-01T12:00:03Z"},
                    {"id":4,"state":"DISMISSED","body":null,"submitted_at":"2026-12-01T12:00:04Z"},
                    {"id":5,"state":"COMMENTED","body":"","submitted_at":"2026-12-01T12:00:05Z"}]
                    """)
            case "/repos/team/app1/pulls/1/comments", "/repos/team/app1/issues/1/comments": finish("[]")
            default: finish("", status: 404)
            }
        }

        private func issues(_ text: String, isAdvanced: Bool) {
            guard isAdvanced else { return finish("", status: 418) }
            func hit(_ number: Int, _ state: String, _ more: String = "", merged: String = "null") -> String {
                """
                {"number":\(number),"title":"A","state":"\(state)","comments":4,"updated_at":"2026-12-01T12:00:00Z",
                "repository_url":"https://api.github.com/repos/team/app1","user":{"login":"sam"},
                "pull_request":{"merged_at":\(merged)}\(more)}
                """
            }
            let first = (1...5).map { "repo:team/app\($0)" }.joined(separator: " OR ")
            switch text {
            case "is:pr (is:open OR closed:>=2026-12-23) (\(first))":
                let merged = hit(3, "closed", merged: #""2026-12-01T12:00:00Z""#)
                finish(
                    #"{"total_count":3,"items":[\#(hit(1, "open")),\#(hit(2, "open", #","draft":true"#)),\#(merged)]}"#)
            case "is:pr fix memory": finish(#"{"total_count":1,"items":[\#(hit(1, "open"))]}"#)
            case "is:pr fix memory repo:team/app1": finish(#"{"total_count":1,"items":[\#(hit(6, "open"))]}"#)
            default: finish("", status: 422)
            }
        }

        private func graph(_ auth: String?) {
            struct Question: Decodable {
                struct Variables: Decodable {
                    let requested, authored, closed, open0, open1, closed0, a, b, c, after: String?
                    let states: [String]?
                }
                let query: String
                let variables: Variables
            }
            guard request.httpMethod == "POST", let ask = try? JSONDecoder().decode(Question.self, from: body),
                !ask.query.contains("mutation")
            else { return finish("", status: 418) }
            let sent = ask.variables
            if auth == "slow" { return finish("", status: 502) }
            if auth == "empty" {
                return finish(#"{"errors":[{"type":"RATE_LIMITED","message":"API rate limit exceeded"}]}"#)
            }
            if auth == "partial" {
                let row = row(2, "team/app2")
                return finish(
                    #"{"data":{"requested":null,"authored":\#(results([row])),"closed":\#(results([]))},"#
                        + #""errors":[{"message":"Something went wrong"}]}"#)
            }
            if let states = sent.states {
                guard states == ["MERGED", "CLOSED"] else { return finish("", status: 418) }
                let isFirst = sent.after == nil
                return finish(
                    """
                    {"data":{"repository":{"pullRequests":{"nodes":[\(row(isFirst ? 1 : 2, "team/app1", state: "MERGED"))],
                    "pageInfo":{"hasNextPage":\(isFirst),"endCursor":"Y3Vyc29y"}}}}}
                    """)
            }
            if sent.a == "is:pr fix memory repo:team/app1 sort:updated-desc" {
                return finish(#"{"data":{"a":\#(results([row(6, "team/app1")]))}}"#)
            }
            if let text = sent.a {
                guard text == "is:pr involves:@me fix memory sort:updated-desc", sent.c == "is:pr fix memory",
                    sent.b == "is:pr fix memory repo:team/app1 sort:updated-desc"
                else { return finish("", status: 418) }
                let (one, two, three) = (row(7, "team/app1"), row(8, "team/app1"), row(9, "team/app2"))
                return finish(
                    #"{"data":{"a":\#(results([one])),"b":\#(results([one, two])),"c":\#(results([two, three]))}}"#)
            }
            // Six repositories fit into one search, and the seventh goes into the next.
            guard sent.requested == "is:pr is:open review-requested:@me archived:false sort:updated-desc",
                sent.open0?.contains("repo:team/app6)") == true, sent.open0?.contains("app7") == false,
                sent.open1 == "is:pr is:open repo:team/app7 sort:updated-desc",
                sent.closed0?.contains("closed:>=2026-12-23") == true
            else { return finish("", status: 418) }
            let full = row(
                1, "team/app1",
                """
                "author":{"login":"sam"},"statusCheckRollup":{"state":"FAILURE"},"additions":822,"deletions":243,
                "reviewDecision":"CHANGES_REQUESTED","totalCommentsCount":5,"commits":{"totalCount":4},
                "latestOpinionatedReviews":{"nodes":[
                {"state":"CHANGES_REQUESTED","submittedAt":"2026-12-02T12:00:00Z","author":{"login":"mia"}},
                {"state":"APPROVED","submittedAt":"2026-12-01T12:00:00Z","author":{"login":"jo"}},
                {"state":"DISMISSED","submittedAt":"2026-12-01T12:00:00Z","author":{"login":"ann"}},
                {"state":"APPROVED","author":null},{"state":7}]}
                """)
            let bare = row(2, "team/app2", #""isDraft":true,"author":null,"statusCheckRollup":null"#)
            finish(
                """
                {"data":{"requested":\(results([full])),"authored":\(results([bare])),"closed":\(results([])),
                "open0":\(results([row(3, "team/app3"), #"{"number":"x"}"#, "null"], count: 80)),
                "open1":\(results([row(4, "team/app7")])),
                "closed0":\(results([row(5, "team/app1", state: "MERGED"), row(6, "team/app1", state: "CLOSED")])),
                "closed1":\(results([]))},
                "errors":[{"type":"FORBIDDEN","path":["authored","nodes",0,"statusCheckRollup"],
                "message":"Resource not accessible by personal access token"}]}
                """)
        }
    }
}
