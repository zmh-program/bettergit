import Foundation
import Testing

@testable import PocketCore

@Suite private struct GitHubCodeTests {
    private let project = Project("team/app")!

    private func client(_ token: String? = "example") -> GitHub {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return GitHub(token: token, session: URLSession(configuration: configuration), offline: false)
    }

    @Test func commitsOfABranchComeWithTheirChecks() async throws {
        let log = try await client().history(project, of: nil, path: nil, after: nil)
        #expect(log.branch == "trunk" && log.next == "Y3Vyc29y" && log.commits.map(\.sha) == ["a1", "a2"])
        let first = try #require(log.commits.first)
        #expect(first.author == "sam" && first.checks == .failing && first.pull?.number == 7 && first.parents == ["a2"])
        #expect([first.additions, first.deletions, first.fileCount] == [5, 1, 2])
        // An address that belongs to nobody on GitHub, and a commit that came without a pull request.
        #expect(log.commits[1].author == nil && log.commits[1].name == "Root" && log.commits[1].pull == nil)
        #expect(log.commits[1].checks == nil && log.commits[1].fileCount == nil)
    }

    @Test func aGuestReadsThePlainList() async throws {
        for token in [nil, "slow"] {
            let log = try await client(token).history(project, of: "fix/a+b", path: "a b.swift", after: nil)
            #expect(log.commits.map(\.sha) == ["b1", "b2"] && log.next == "2" && log.branch == nil)
            #expect(log.commits[0].author == "sam" && log.commits[1].author == nil && log.commits[1].isMerge)
            #expect(try await client(token).history(project, of: "fix/a+b", path: "a b.swift", after: "2").next == nil)
        }
        await #expect(throws: ReaderError.message("There is nothing in this repository yet.")) {
            try await client(nil).history(project, of: "empty", path: nil, after: nil)
        }
        await #expect(throws: ReaderError.message("This branch is not there any more.")) {
            try await client().history(project, of: "gone", path: nil, after: nil)
        }
    }

    @Test func aCommitIsReadToItsLastPage() async throws {
        let change = try await client(nil).commit(project, "b1")
        #expect(change.files.items.map(\.path) == ["one.swift", "two.swift"] && change.files.warnings.isEmpty)
        #expect(change.commits.first?.additions == 5 && change.commits.first?.title == "Fix it" && change.count == 1)
        #expect(change.standing == nil)
    }

    @Test func aComparisonBeginsWithTheNewestCommit() async throws {
        let change = try await client(nil).compare(project, "b2", "b1")
        #expect(change.commits.map(\.sha) == ["b1", "b2"] && change.count == 300 && change.standing == .ahead)
        #expect(change.files.items.map(\.path) == ["one.swift"])
    }

    @Test func aTreeHasFilesAndLinksButNoFolders() async throws {
        let tree = try await client(nil).tree(project, at: nil)
        #expect(tree.sha == "b1" && tree.isCut && tree.files.map(\.path) == ["README.md", "src/a.swift", "lib"])
        #expect(tree.files.map(\.size) == [12, 0, nil])
    }

    @Test func longListsComeTogetherAndInOrder() async throws {
        let names = try await client(nil).branches(project)
        #expect(names == (1...5).map { "branch-\($0)" })
        // One page is missing in the middle, so nothing behind it is shown.
        let batch = try await client().commits(PullID(project: project, number: 4))
        #expect(batch.items.map(\.sha) == ["p1"] && batch.warnings.count == 1)
        #expect(batch.items.first?.pull?.number == 4)
    }

    @Test func theFilesAndCommentsNameTheCommitTheyWereReadAt() async throws {
        let files = try await client(nil).files(PullID(project: project, number: 5))
        #expect(files.head == "h1" && files.items.count == 2)
        let comments = try await client(nil).comments(PullID(project: project, number: 5))
        #expect(comments.head == "h1" && comments.items.map(\.line) == [3, nil])
        // Only something was removed, which is there in the version before.
        #expect(try await client(nil).files(PullID(project: project, number: 6)).head == nil)
    }

    @Test func anIssueIsReadLikeAPullRequestThatChangesNothing() async throws {
        func issue(_ number: Int) async throws -> Edition {
            try await client(nil).issue(PullID(project: project, number: number))
        }
        let open = try await issue(8)
        #expect(open.pull.title == "It jumps" && open.pull.author == "sam" && open.pull.body.isEmpty)
        #expect(open.pull.issue == .open && open.pull.state == .open && open.pull.head.isEmpty)
        #expect(open.comments.items.map(\.id) == ["discussion-21"] && open.changes.items.isEmpty)
        #expect(try await issue(9).pull.issue == .done)
        // What was said is missing, and the rest can be read without it.
        let dropped = try await issue(10)
        #expect(dropped.pull.issue == .dropped && dropped.pull.state == .closed && dropped.comments.warnings.count == 1)
        // A pull request has the number of an issue as well, and is no issue.
        for number in [11, 404] {
            await #expect(throws: ReaderError.missing) { try await issue(number) }
        }
        await #expect(throws: ReaderError.missing) {
            try await client(nil).pull(PullID(project: project, number: 8))
        }
    }

    @Test func settledThreadsAndViewedFilesAreReadToTheEnd() async throws {
        let headway = try await client().headway(PullID(project: project, number: 5))
        #expect(headway.threads == ["inline-11": true, "inline-12": false, "inline-13": true])
        #expect(headway.viewed == ["one.swift"])
        #expect(try await client(nil).headway(PullID(project: project, number: 5)) == Headway())
    }

    @Test func checksAndStatusesAreOneList() async throws {
        let batch = try await client().checks(project, "b1")
        let checks = batch.items
        #expect(checks.map(\.name) == ["build", "lint", "docs", "deploy"] && batch.warnings.isEmpty)
        #expect(checks.map(\.result) == [.failed, .running, .skipped, .passed])
        #expect(checks[0].seconds == 90 && checks[0].note == "2 errors" && checks[3].url?.host == "example.org")
    }

    // Each of them is a permission, and all that is asked for is to read code and reviews.
    @Test func checksAreReadAsFarAsItIsAllowed() async throws {
        // What GitHub ran is another permission, and statuses are one as well.
        let runs = try await client("runs").checks(project, "private")
        #expect(runs.items.map(\.name) == ["CI"] && runs.warnings.count == 1)
        let statuses = try await client("statuses").checks(project, "private")
        #expect(statuses.items.map(\.name) == ["deploy"] && statuses.warnings.count == 1)
        for token in ["code", nil] {
            await #expect(throws: ReaderError.denied) { try await client(token).checks(project, "private") }
        }
        // Everyone else can see what is public, so this sign-in can as well.
        let open = try await client("code").checks(project, "b1")
        #expect(open.items.map(\.name) == ["build", "lint", "docs", "deploy"] && open.warnings.isEmpty)
        // That something is broken is not the same as not being allowed.
        await #expect(throws: ReaderError.message("GitHub returned HTTP 502. Try again later.")) {
            try await client("code").checks(project, "broken")
        }
    }

    @Test func anAppIsKnownByWhatIsPublic() async throws {
        let app = try await client(nil).app("better-git-7k4q")
        #expect(app == Registration(client: "Iv23liABCDEFGHIJKLMN", slug: "better-git-7k4q", name: "Better Git 7K4Q"))
        #expect(app.installation?.absoluteString == "https://github.com/apps/better-git-7k4q/installations/new")
        #expect(app.settings.absoluteString == "https://github.com/settings/apps/better-git-7k4q")
        let shared = try await client(nil).app("team-reader")
        #expect(shared.settings.absoluteString == "https://github.com/organizations/team/settings/apps/team-reader")
        for slug in ["nobody", "../user", ""] {
            await #expect(throws: ReaderError.missing) { try await client(nil).app(slug) }
        }
        #expect(try await client("code").isInstalled())
        #expect(try await !client("alone").isInstalled())
    }

    @Test func codeIsOnlySearchedForAnAccount() async throws {
        let found = try await client().code(matching: "let a", in: project)
        #expect(found.map(\.path) == ["src/a.swift"] && found.first?.excerpts == ["let a = 1"])
        #expect(try await client(nil).code(matching: "let a", in: project).isEmpty)
    }

    @Test func whoWroteALine() async throws {
        let blame = try await client().blame("src/a.swift", in: project, at: "b1")
        #expect(blame.map { [$0.first, $0.last] } == [[1, 4], [5, 5]] && blame[0].commit.sha == "a1")
    }

    @Test func aPersonAndWhatTheyAreBusyWith() async throws {
        let person = try await client().person("sam")
        #expect(person.name == "Sam Doe" && person.bio == nil && person.followers == 4 && !person.isOrganization)
        await #expect(throws: ReaderError.message("Nobody on GitHub has this name.")) {
            try await client().person("../user")
        }
        for token in ["example", nil] {
            let work = try await client(token).work(of: "sam")
            #expect(work.authored.map(\.id.number) == [1] && work.reviewed.map(\.id.number) == [2])
            #expect(work.repositories.map(\.project.slug) == ["sam/notes"])
        }
        // An app has written pull requests and owns nothing.
        let bot = try await client().work(of: "renovate[bot]")
        #expect(bot.authored.map(\.id.number) == [3] && bot.reviewed.isEmpty && bot.repositories.isEmpty)
        #expect(try await client().people(matching: "sa").map(\.login) == ["sam"])
    }

    private final class Stub: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        private func finish(_ body: String, status: Int = 200, headers: [String: String] = [:]) {
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        private func links(_ page: Int, of last: Int) -> [String: String] {
            guard page < last else { return [:] }
            let base = "https://api.github.com/x?per_page=100&page="
            return ["Link": "<\(base)\(page + 1)>; rel=\"next\", <\(base)\(last)>; rel=\"last\""]
        }

        private func commit(_ sha: String, _ message: String = "Fix it", _ more: String = "") -> String {
            let isKnown = !sha.hasSuffix("2")
            return """
                {"sha":"\(sha)","commit":{"message":"\(message)","author":{"name":"Sam","date":"2026-12-01T12:00:00Z"},
                "committer":{"name":"GitHub","date":"2026-12-01T13:00:00Z"}},"author":\(isKnown ? #"{"login":"sam"}"# : "{}"),
                "parents":[{"sha":"x"}\(isKnown ? "" : #",{"sha":"y"}"#)]\(more)}
                """
        }

        private func file(_ name: String, _ status: String = "modified", at ref: String = "h1") -> String {
            """
            {"filename":"\(name)","status":"\(status)","sha":"s","additions":1,"deletions":0,
            "contents_url":"https://api.github.com/repos/team/app/contents/\(name)?ref=\(ref)"}
            """
        }

        private var body: String {
            guard let stream = request.httpBodyStream else { return "" }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                data.append(contentsOf: buffer[..<count])
            }
            return String(decoding: data, as: UTF8.self)
        }

        override func startLoading() {
            let url = request.url!
            guard url.scheme == "https", url.host == "api.github.com" else { return finish("", status: 418) }
            let token = request.value(forHTTPHeaderField: "Authorization")?.replacing("Bearer ", with: "")
            if url.path == "/graphql" { return graph(token) }
            guard request.httpMethod == "GET" else { return finish("", status: 418) }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            let page = value("page").flatMap { Int($0) } ?? 1
            switch url.path.replacing("/repos/team/app", with: "") {
            case "/commits":
                if value("sha") == "empty" { return finish("", status: 409) }
                // A plus would arrive as a space if it were sent as it is.
                guard value("sha") == "fix/a+b", value("path") == "a b.swift", url.query()?.contains("a%2Bb") == true
                else { return finish("", status: 418) }
                finish("[\(commit("b1")),\(commit("b2"))]", headers: links(page, of: 2))
            case "/commits/b1":
                let more =
                    ",\"stats\":{\"additions\":5,\"deletions\":1},\"files\":[\(file(page == 1 ? "one.swift" : "two.swift"))]"
                finish(commit("b1", "Fix it", more), headers: links(page, of: 2))
            case "/compare/b2...b1":
                finish(
                    """
                    {"status":"ahead","total_commits":300,"commits":[\(commit("b2")),\(commit("b1"))],
                    "files":[\(file("one.swift"))]}
                    """)
            case "/git/trees/HEAD":
                guard value("recursive") == "1" else { return finish("", status: 418) }
                finish(
                    """
                    {"sha":"b1","truncated":true,"tree":[{"path":"README.md","type":"blob","sha":"1","size":12},
                    {"path":"src","type":"tree","sha":"2"},{"path":"src/a.swift","type":"blob","sha":"3"},
                    {"path":"lib","type":"commit","sha":"4"}]}
                    """)
            case "/branches": finish(#"[{"name":"branch-\#(page)"}]"#, headers: links(page, of: 5))
            case "/pulls/4/commits":
                if page == 2 { return finish("", status: 503) }
                finish("[\(commit("p\(page)"))]", headers: links(page, of: 3))
            case "/pulls/5/files": finish("[\(file("one.swift")),\(file("old.swift", "removed", at: "base"))]")
            case "/pulls/6/files": finish("[\(file("old.swift", "removed", at: "base"))]")
            case "/pulls/5/comments":
                let text = #""body":"A","path":"one.swift","created_at":"2026-12-01T12:00:00Z""#
                finish(
                    #"[{"id":11,"line":3,"commit_id":"h1",\#(text)},{"id":12,"line":null,"commit_id":"h0",\#(text)}]"#)
            case "/pulls/5/reviews", "/issues/5/comments": finish("[]")
            case "/issues/8", "/issues/9", "/issues/10", "/issues/11":
                let number = url.lastPathComponent
                let more = [
                    "8": #""state":"open","body":null"#, "9": #""state":"closed","state_reason":"completed""#,
                    "10": #""state":"closed","state_reason":"not_planned""#, "11": #""state":"open","pull_request":{}"#,
                ]
                finish(
                    """
                    {"number":\(number),"title":"It jumps","user":{"login":"sam"},"updated_at":"2026-12-01T12:00:00Z",
                    \(more[number]!)}
                    """)
            case "/issues/8/comments":
                finish(#"[{"id":21,"user":{"login":"mia"},"body":"Here too","created_at":"2026-12-01T12:00:00Z"}]"#)
            case "/issues/9/comments": finish("[]")
            case "/issues/10/comments": finish("", status: 503)
            case "/apps/better-git-7k4q":
                finish(
                    #"{"client_id":"Iv23liABCDEFGHIJKLMN","slug":"better-git-7k4q","name":"Better Git 7K4Q","owner":{"login":"sam","type":"User"}}"#
                )
            case "/apps/team-reader":
                finish(
                    #"{"client_id":"Iv1.0123456789abcdef","slug":"team-reader","owner":{"login":"team","type":"Organization"}}"#
                )
            case "/user/installations": finish(#"{"total_count":\#(token == "alone" ? 0 : 2),"installations":[]}"#)
            case "/commits/broken/check-runs", "/commits/broken/status": finish("", status: 502)
            case "/commits/private/check-runs": finish("", status: token == nil ? 404 : 403)
            case "/commits/private/status":
                if token != "statuses" { return finish("", status: token == nil ? 404 : 403) }
                finish(#"{"statuses":[{"context":"deploy","state":"success"}]}"#)
            case "/commits/b1/check-runs":
                if token == "code" { return finish("", status: 403) }
                finish(
                    """
                    {"check_runs":[{"id":1,"name":"build","status":"completed","conclusion":"failure",
                    "started_at":"2026-12-01T12:00:00Z","completed_at":"2026-12-01T12:01:30Z","output":{"title":"2 errors"}},
                    {"id":2,"name":"lint","status":"in_progress","conclusion":null},
                    {"id":3,"name":"docs","status":"completed","conclusion":"skipped"}]}
                    """)
            case "/commits/b1/status":
                if token == "code" { return finish("", status: 403) }
                finish(
                    """
                    {"statuses":[{"context":"deploy","state":"success","target_url":"https://example.org/a"}]}
                    """)
            case "/actions/runs":
                guard value("head_sha") == "private" else { return finish("", status: 418) }
                if token != "runs" { return finish("", status: 403) }
                finish(#"{"workflow_runs":[{"id":9,"name":"CI","status":"completed","conclusion":"success"}]}"#)
            case "/users/sam":
                finish(
                    #"{"login":"sam","type":"User","name":"Sam Doe","bio":" ","followers":4,"public_repos":2}"#)
            case "/users/sam/repos": finish(#"[{"full_name":"sam/notes"}]"#)
            case "/search/code":
                guard value("q") == "let a repo:team/app",
                    request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.text-match+json"
                else { return finish("", status: 418) }
                finish(
                    """
                    {"total_count":1,"items":[{"path":"src/a.swift","sha":"3","text_matches":[{"fragment":"let a = 1"}]}]}
                    """)
            case "/search/users": finish(#"{"total_count":1,"items":[{"login":"sam"}]}"#)
            case "/search/issues":
                func hit(_ number: Int) -> String {
                    """
                    {"items":[{"number":\(number),"title":"A","state":"open","updated_at":"2026-12-01T12:00:00Z",
                    "repository_url":"https://api.github.com/repos/team/app","pull_request":{"merged_at":null}}]}
                    """
                }
                switch value("q") {
                case "is:pr author:sam archived:false": finish(hit(1))
                case "is:pr reviewed-by:sam -author:sam archived:false": finish(hit(2))
                default: finish("", status: 422)
                }
            default: finish("", status: 404)
            }
        }

        private func graph(_ token: String?) {
            if token == "slow" { return finish("", status: 502) }
            let text = body
            guard token == "example", request.httpMethod == "POST", !text.contains("mutation") else {
                return finish("", status: 418)
            }
            let date = #""committedDate":"2026-12-01T12:00:00Z""#
            let first = """
                {"oid":"a1","message":"Fix it",\(date),"parents":{"nodes":[{"oid":"a2"}]},
                "author":{"name":"Sam","user":{"login":"sam"}},"associatedPullRequests":{"nodes":[{"number":7}]},
                "additions":5,"deletions":1,"changedFilesIfAvailable":2,
                "statusCheckRollup":{"state":"FAILURE"}}
                """
            let second = """
                {"oid":"a2","message":"Begin",\(date),"parents":{"nodes":[]},"author":{"name":"Root","user":null},
                "associatedPullRequests":{"nodes":[]},"statusCheckRollup":null}
                """
            if text.contains("query Log") {
                if text.contains(#""branch":"gone""#) {
                    return finish(#"{"data":{"repository":{"defaultBranchRef":{"name":"trunk"},"object":null}}}"#)
                }
                return finish(
                    """
                    {"data":{"repository":{"defaultBranchRef":{"name":"trunk"},"object":{"history":{
                    "pageInfo":{"hasNextPage":true,"endCursor":"Y3Vyc29y"},"nodes":[\(first),\(second)]}}}}}
                    """)
            }
            if text.contains("query Blame") {
                return finish(
                    """
                    {"data":{"repository":{"object":{"blame":{"ranges":[
                    {"startingLine":1,"endingLine":4,"commit":\(first)},
                    {"startingLine":5,"endingLine":5,"commit":\(second)}]}}}}}
                    """)
            }
            if text.contains("query Headway") {
                func thread(_ id: Int, _ isResolved: Bool) -> String {
                    #"{"isResolved":\#(isResolved),"comments":{"nodes":[{"fullDatabaseId":"\#(id)"}]}}"#
                }
                // The files fit on one page, and the threads do not.
                if text.contains(#""files":true"#) {
                    return finish(
                        """
                        {"data":{"repository":{"pullRequest":{"reviewThreads":{
                        "pageInfo":{"hasNextPage":true,"endCursor":"next"},"nodes":[\(thread(11, true)),\(thread(12, false))]},
                        "files":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[
                        {"path":"one.swift","viewerViewedState":"VIEWED"},
                        {"path":"two.swift","viewerViewedState":"DISMISSED"}]}}}}}
                        """)
                }
                guard text.contains(#""thread":"next""#) else { return finish("", status: 418) }
                return finish(
                    """
                    {"data":{"repository":{"pullRequest":{"reviewThreads":{
                    "pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[\(thread(13, true))]}}}}}
                    """)
            }
            func results(_ number: Int) -> String {
                """
                {"issueCount":1,"nodes":[{"number":\(number),"title":"A","state":"OPEN",
                "updatedAt":"2026-12-01T12:00:00Z","repository":{"nameWithOwner":"team/app"}}]}
                """
            }
            if text.contains("author:app") { return finish(#"{"data":{"a":\#(results(3))}}"#) }
            finish(#"{"data":{"a":\#(results(1)),"b":\#(results(2))}}"#)
        }
    }
}
