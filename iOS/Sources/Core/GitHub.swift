import Foundation

struct GitHub: Service {
    // Gets a new token in place of one that has run out.
    typealias Renewal = @Sendable (_ used: String) async throws -> String

    private let token: String?
    private let expires: Date?
    private let renewal: Renewal?
    var isSignedIn: Bool { token?.isEmpty == false }
    private let session: URLSession
    private let offline: Bool

    init(
        token: String? = nil, expires: Date? = nil, session: URLSession? = nil,
        offline: Bool = ProcessInfo.processInfo.environment["BETTERGIT_OFFLINE"] == "1", renewal: Renewal? = nil
    ) {
        (self.expires, self.renewal, self.offline) = (expires, renewal, offline)
        self.token = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session ?? Self.shared
    }

    // Asks for what is public, without saying who is asking.
    var guest: GitHub { GitHub(session: session, offline: offline) }

    private static let shared: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 50
        return URLSession(configuration: config)
    }()

    func viewer() async throws -> String { try await profile().login }

    func profile() async throws -> Profile {
        let reply = try await get("user")
        let user = try reply.decode(User.self)
        let expiry = reply.response.value(forHTTPHeaderField: "github-authentication-token-expiration")
        return Profile(login: user.login, name: user.name, avatar: user.avatar, expires: expiry.flatMap(Self.date))
    }

    // Written as "2027-04-01 09:30:00 UTC", or with an offset in place of the name.
    static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm:ss zzz", "yyyy-MM-dd HH:mm:ss Z"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    func pulls(_ project: Project, page: Int) async throws -> [Pull] {
        try await pulls(project, state: "all", page: page)
    }

    private func pulls(_ project: Project, state: String, page: Int) async throws -> [Pull] {
        let reply = try await get(
            "repos/\(project.slug)/pulls",
            query: [
                URLQueryItem(name: "state", value: state), URLQueryItem(name: "sort", value: "updated"),
                URLQueryItem(name: "direction", value: "desc"), URLQueryItem(name: "per_page", value: "30"),
                URLQueryItem(name: "page", value: String(page)),
            ])
        return try reply.decode([Request].self).map { $0.pull(in: project) }
    }

    func pulls(_ project: Project, _ filter: PullFilter, after cursor: String?) async throws -> Page<Pull> {
        // The plain list counts its pages, and GraphQL names a place in the list.
        let page = cursor.flatMap { Int($0) }
        if isSignedIn, page == nil {
            do {
                return try await list(project, filter, after: cursor)
            } catch let error as ReaderError {
                // A large project can take GraphQL too long. The plain list still answers.
                guard cursor == nil, case .message = error else { throw error }
            }
        }
        let number = page ?? 1
        let pulls = try await pulls(project, state: filter == .open ? "open" : "closed", page: number)
        return Page(
            items: pulls.filter { filter.includes($0.state) }, next: pulls.count == 30 ? String(number + 1) : nil)
    }

    func repositories(page: Int) async throws -> Page<Repository> {
        let reply = try await get(
            "user/repos",
            query: [
                URLQueryItem(name: "sort", value: "pushed"), URLQueryItem(name: "per_page", value: "100"),
                URLQueryItem(name: "page", value: String(page)),
            ])
        return Page(
            items: try reply.decode([Place].self).compactMap(\.repository),
            next: reply.hasNextPage ? String(page + 1) : nil)
    }

    func repositories(matching text: String) async throws -> [Repository] {
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(Self.words)
        guard let first = parts.first, parts.contains(where: { !$0.isEmpty }) else { return [] }
        // What stands before a slash is the owner, as in an address.
        let query =
            parts.count == 2 && !first.isEmpty && !first.contains(" ")
            ? "\(parts[1]) in:name user:\(first) fork:true" : "\(parts.joined(separator: " ")) in:name fork:true"
        let found = try await search(Found<Place>.self, "repositories", query, count: 20)
        return found?.items.compactMap(\.repository) ?? []
    }

    // Search reads marks as syntax and turns down what it cannot parse, and titles are full of them.
    static func words(_ text: some StringProtocol) -> String {
        let marks: Set<Character> = ["-", "_", "."]
        return String(text.lowercased().map { $0.isLetter || $0.isNumber || marks.contains($0) ? $0 : " " })
            .split(separator: " ").joined(separator: " ")
    }

    // The answer is nil when nothing that was asked for can be searched, such as a repository that was deleted.
    func search<T: Decodable>(
        _ type: T.Type, _ kind: String, _ text: String, count: Int, sort: String? = nil, as format: String? = nil
    ) async throws -> T? {
        var query = [URLQueryItem(name: "q", value: text), URLQueryItem(name: "per_page", value: String(count))]
        if let sort { query.append(URLQueryItem(name: "sort", value: sort)) }
        if kind == "issues" { query.append(URLQueryItem(name: "advanced_search", value: "true")) }
        do {
            return try await get("search/\(kind)", query: query, as: format).decode(type)
        } catch Refusal.unsearchable {
            return nil
        }
    }

    private enum Refusal: Error { case unsearchable }

    static func inlineID(_ number: some CustomStringConvertible) -> String { Channel.inline.idPrefix + "\(number)" }

    func pull(_ id: PullID) async throws -> Pull {
        let reply = try await get("repos/\(id.project.slug)/pulls/\(id.number)")
        let item = try reply.decode(Request.self)
        guard item.number == id.number else { throw ReaderError.changed }
        return item.pull(in: id.project)
    }

    // Everything that is said about it comes along, as there is nothing else to wait for.
    func issue(_ id: PullID) async throws -> Edition {
        struct Issue: Decodable {
            struct Mark: Decodable {}
            let number: Int
            let title, state: String
            let stateReason, body: String?
            let user: User?
            let updatedAt: Date
            let pullRequest: Mark?
        }
        async let talk = messages(id, .discussion)
        let item = try await get("repos/\(id.project.slug)/issues/\(id.number)").decode(Issue.self)
        // GitHub counts a pull request as an issue as well.
        guard item.number == id.number, item.pullRequest == nil else { throw ReaderError.missing }
        let isOpen = item.state == "open"
        let isDropped = ["not_planned", "duplicate"].contains(item.stateReason)
        let pull = Pull(
            id: id, title: item.title, body: item.body ?? "", author: item.user?.login ?? "ghost",
            avatar: item.user?.avatar, state: isOpen ? .open : .closed, updated: item.updatedAt, base: "", head: "",
            baseBranch: "", headBranch: "", issue: isOpen ? .open : isDropped ? .dropped : .done)
        let comments: Batch<ReviewComment>
        switch await talk {
        case .success(let batch): comments = batch
        case .failure(let error):
            try Task.checkCancellation()
            comments = Batch(items: [], warnings: ["Comments unavailable. \(error.localizedDescription)"])
        }
        return Edition(pull: pull, changes: Batch(items: [], warnings: []), comments: comments)
    }

    func files(_ id: PullID) async throws -> Batch<ChangedFile> {
        let path = "repos/\(id.project.slug)/pulls/\(id.number)/files"
        let (files, warnings) = try await pages(File.self, path, name: "Changed files", pageLimit: 30)
        guard Set(files.map { Data($0.filename.utf8) }).count == files.count else { throw ReaderError.changed }
        // What was removed is only there in the version before.
        let heads = Set(files.filter { $0.status != .removed }.map(\.ref))
        return Batch(items: files.map(\.change), warnings: warnings, head: heads.count == 1 ? heads.first ?? nil : nil)
    }

    func blob(_ project: Project, sha: String) async throws -> Data {
        guard [40, 64].contains(sha.utf8.count), sha.allSatisfy(\.isHexDigit) else {
            throw ReaderError.message("No Git object is available for this file.")
        }
        return try await get("repos/\(project.slug)/git/blobs/\(sha)", raw: true).data
    }

    private enum Channel: String {
        case inline = "Inline comments"
        case discussion = "Conversation"
        case review = "Reviews"

        var idPrefix: String { "\(self)-" }

        func path(_ number: Int) -> String {
            switch self {
            case .inline: "pulls/\(number)/comments"
            case .discussion: "issues/\(number)/comments"
            case .review: "pulls/\(number)/reviews"
            }
        }
    }

    func comments(_ id: PullID) async throws -> Batch<ReviewComment> {
        try await comments(id, recovering: [])
    }

    func comments(_ id: PullID, recovering previous: [ReviewComment]) async throws -> Batch<ReviewComment> {
        async let inline = messages(id, .inline)
        async let conversation = messages(id, .discussion)
        async let reviews = messages(id, .review)
        let results = await [inline, conversation, reviews]
        try Task.checkCancellation()
        let parts = results.compactMap { try? $0.get() }
        if parts.isEmpty { return try results[0].get() }

        var seen = Set<String>()
        var items = parts.flatMap(\.items).filter { seen.insert($0.id).inserted }
        var warnings = parts.flatMap(\.warnings)
        var incomplete: [String] = []
        for (channel, result) in zip([Channel.inline, .discussion, .review], results) {
            switch result {
            case .success(let batch) where batch.warnings.isEmpty: continue
            case .success: break
            case .failure(let error):
                warnings.append("\(channel.rawValue) unavailable. \(error.localizedDescription)")
            }
            incomplete.append(channel.idPrefix)
        }
        // A successful channel is authoritative even when another channel failed.
        let restored = previous.filter { note in
            incomplete.contains(where: note.id.hasPrefix) && seen.insert(note.id).inserted
        }
        if !restored.isEmpty {
            items += restored
            warnings.append("Some comments may be out of date.")
        }
        items.sort { $0.date < $1.date }
        let heads = Set(parts.map(\.head).filter { $0 != nil })
        return Batch(items: items, warnings: warnings, head: heads.count == 1 ? heads.first ?? nil : nil)
    }

    private func messages(_ id: PullID, _ channel: Channel) async -> Result<Batch<ReviewComment>, Error> {
        let path = "repos/\(id.project.slug)/\(channel.path(id.number))"
        do {
            let (messages, warnings) = try await pages(Message.self, path, name: channel.rawValue, pageLimit: 10)
            // GitHub counts the line of a comment in the version it names.
            let heads = Set(messages.filter { $0.line != nil }.map(\.commitId))
            return .success(
                Batch(
                    items: messages.compactMap { $0.comment(channel) }, warnings: warnings,
                    head: heads.count == 1 ? heads.first ?? nil : nil))
        } catch {
            return .failure(error)
        }
    }

    func pages<T: Decodable & Sendable>(_ type: T.Type, _ path: String, name: String, pageLimit: Int)
        async throws -> ([T], [String])
    {
        var items: [T] = []
        var (total, page, last) = (0, 1, 1)
        while page <= pageLimit {
            try Task.checkCancellation()
            // The first answer tells how many there are, and the others come together.
            let numbers = Array(page...min(max(page, last), page + 5, pageLimit))
            for result in await replies(path, numbers) {
                do {
                    let reply = try result.get()
                    total += reply.data.count
                    items += try reply.decode([T].self)
                    // Never send credentials to an address from a Link header.
                    guard reply.hasNextPage else { return (items, []) }
                    if total >= 12 * 1024 * 1024 {
                        return (items, ["\(name) incomplete. Showing the first \(items.count) entries."])
                    }
                    last = max(last, reply.lastPage ?? 1)
                } catch {
                    try Task.checkCancellation()
                    guard !items.isEmpty, !(error is CancellationError) else { throw error }
                    return (items, ["\(name) incomplete. \(error.localizedDescription)"])
                }
            }
            page += numbers.count
        }
        return (items, ["\(name) incomplete. Showing the first \(items.count) entries."])
    }

    private func replies(_ path: String, _ numbers: [Int]) async -> [Result<Reply, any Error>] {
        await withTaskGroup(of: (Int, Result<Reply, any Error>).self) { group in
            for number in numbers {
                group.addTask {
                    let query = [
                        URLQueryItem(name: "per_page", value: "100"), URLQueryItem(name: "page", value: String(number)),
                    ]
                    do { return (number, .success(try await get(path, query: query))) } catch {
                        return (number, .failure(error))
                    }
                }
            }
            var found: [Int: Result<Reply, any Error>] = [:]
            for await (number, result) in group { found[number] = result }
            return numbers.compactMap { found[$0] }
        }
    }

    private static let base = URL(string: "https://api.github.com")!

    func get(
        _ path: String, query: [URLQueryItem] = [], raw: Bool = false, as kind: String? = nil, limit: Int? = nil
    ) async throws -> Reply {
        var url = URLComponents(url: Self.base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { url.queryItems = query }
        // A plus is allowed in an address, where GitHub reads it as a space. Names of files are full of them.
        url.percentEncodedQuery = url.percentEncodedQuery?.replacing("+", with: "%2B")
        var request = URLRequest(url: url.url!)
        let kind = kind ?? (raw ? "raw+json" : nil)
        request.setValue(
            kind.map { "application/vnd.github.\($0)" } ?? "application/vnd.github+json",
            forHTTPHeaderField: "Accept")
        return try await send(request, limit: limit ?? (raw ? 5 : 8))
    }

    // Asks GraphQL, which only reads here. What it could not answer comes back beside the rest.
    func ask<T: Decodable>(_ type: T.Type, _ query: String, _ variables: some Encodable) async throws -> T {
        var request = URLRequest(url: Self.base.appending(path: "graphql"))
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(Question(query: query, variables: variables))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let answer = try await send(request, limit: 8).decode(Answer<T>.self)
        guard let data = answer.data else {
            throw ReaderError.message(answer.errors?.first?.message ?? "GitHub returned an unreadable response.")
        }
        return data
    }

    // Signing in is asked outside of the API, and no token goes along.
    static func authorize(
        _ path: String, _ values: [String: String], session: URLSession? = nil
    ) async throws -> Data {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let form = values.sorted { $0.key < $1.key }.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")"
        }
        var request = URLRequest(url: URL(string: "https://github.com/login")!.appending(path: path))
        request.httpMethod = "POST"
        request.httpBody = Data(form.joined(separator: "&").utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // What is wrong with an app comes as a failure that says why.
        return try await GitHub(session: session).send(request, limit: 1, as: nil, answers: [200, 400]).data
    }

    private func send(_ request: URLRequest, limit: Int) async throws -> Reply {
        guard let renewal, let token else { return try await send(request, limit: limit, as: token) }
        // GitHub locks out whoever comes with many tokens that are no good, so one that has run out is not sent.
        let hasEnded = expires.map { $0.timeIntervalSinceNow < 60 } ?? false
        let current = hasEnded ? try await renewal(token) : token
        do {
            return try await send(request, limit: limit, as: current)
        } catch ReaderError.rejected {
            return try await send(request, limit: limit, as: renewal(current))
        }
    }

    private func send(
        _ request: URLRequest, limit: Int, as token: String?, answers: Set<Int> = [200]
    ) async throws -> Reply {
        try Task.checkCancellation()
        guard !offline else { throw ReaderError.offline }
        var request = request
        request.setValue("BetterGit-iPhone", forHTTPHeaderField: "User-Agent")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token, !token.isEmpty {
            guard token.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw ReaderError.message("Check your GitHub token.")
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let task = session.dataTask(with: request)
        let (results, channel) = AsyncThrowingStream<Reply, Error>.makeStream()
        task.delegate = Download(limit: limit * 1024 * 1024, answers: answers, channel: channel)
        task.resume()
        defer { task.cancel() }
        do {
            for try await reply in results {
                try Task.checkCancellation()
                return reply
            }
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: throw ReaderError.offline
            default: throw ReaderError.message("Could not reach GitHub. \(error.localizedDescription)")
            }
        }
    }
}

extension GitHub {
    struct Reply: Sendable {
        let response: HTTPURLResponse
        let data: Data

        private var link: String? { response.value(forHTTPHeaderField: "Link") }
        var hasNextPage: Bool { link?.contains("rel=\"next\"") == true }
        var lastPage: Int? { link?.firstMatch(of: /[?&]page=(\d+)[^>]*>; rel="last"/).flatMap { Int($0.1) } }

        func decode<T: Decodable>(_ type: T.Type) throws -> T {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            do { return try decoder.decode(type, from: data) } catch {
                throw ReaderError.message("GitHub returned an unreadable response.")
            }
        }
    }

    // Each task retains one delegate. Its callbacks run on URLSession's serial delegate queue.
    private final class Download: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let answers: Set<Int>
        private let channel: AsyncThrowingStream<Reply, Error>.Continuation
        private var body = Data()

        init(limit: Int, answers: Set<Int>, channel: AsyncThrowingStream<Reply, Error>.Continuation) {
            (self.limit, self.answers, self.channel) = (limit, answers, channel)
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            if let http = response as? HTTPURLResponse, !answers.contains(http.statusCode) {
                channel.finish(throwing: Self.failure(http))
                completionHandler(.cancel)
            } else if response.expectedContentLength > limit {
                channel.finish(throwing: tooLarge)
                completionHandler(.cancel)
            } else {
                completionHandler(.allow)
            }
        }

        private var tooLarge: ReaderError {
            .message("GitHub’s response exceeds the \(limit / 1_048_576) MB reading limit.")
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard data.count <= limit - body.count else {
                channel.finish(throwing: tooLarge)
                dataTask.cancel()
                return
            }
            body.append(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                channel.finish(throwing: error)
            } else if let response = task.response as? HTTPURLResponse {
                channel.yield(Reply(response: response, data: body))
                channel.finish()
            } else {
                channel.finish(throwing: URLError(.badServerResponse))
            }
        }

        private static func failure(_ response: HTTPURLResponse) -> any Error {
            let remaining = response.value(forHTTPHeaderField: "X-RateLimit-Remaining")
            let retry = response.value(forHTTPHeaderField: "Retry-After")
            switch response.statusCode {
            case 429,
                403 where remaining == "0" || retry != nil:
                let message = "GitHub rate limit reached."
                if let seconds = Int(retry ?? ""), seconds > 0 {
                    return ReaderError.message("\(message) Try again in \(seconds) seconds.")
                }
                if let value = Double(response.value(forHTTPHeaderField: "X-RateLimit-Reset") ?? ""), value.isFinite {
                    let date = Date(timeIntervalSince1970: value)
                    return ReaderError.message(
                        "\(message) Try again at \(date.formatted(date: .omitted, time: .shortened)).")
                }
                return ReaderError.message("\(message) Try again later.")
            case 401: return ReaderError.rejected
            case 403: return ReaderError.denied
            case 404: return ReaderError.missing
            case 409: return GitHub.empty
            case 422 where response.url?.path.hasPrefix("/search/") == true: return Refusal.unsearchable
            case 300..<400:
                return ReaderError.message("GitHub redirected this request. Check the repository address.")
            default: return ReaderError.message("GitHub returned HTTP \(response.statusCode). Try again later.")
            }
        }
    }
}

extension GitHub {
    struct User: Decodable {
        let login: String
        let name: String?
        let avatarUrl: String?

        var avatar: URL? { ReviewMedia.url(avatarUrl) }
    }

    private static func commentURL(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), url.scheme == "https", url.host == "github.com",
            url.user == nil, url.password == nil, url.port == nil
        else { return nil }
        return url
    }

    private struct Request: Decodable {
        struct Ref: Decodable {
            let sha, ref: String
        }
        let number: Int
        let title, state: String
        let body: String?
        let user: User?
        let draft: Bool?
        let mergedAt: Date?
        let updatedAt: Date
        let base, head: Ref
        let additions, deletions, changedFiles, commits: Int?

        // What it counts leaves out the texts of the reviews.
        func pull(in project: Project) -> Pull {
            let status: PullState
            if mergedAt != nil {
                status = .merged
            } else if state == "closed" {
                status = .closed
            } else {
                status = draft == true ? .draft : .open
            }
            return Pull(
                id: PullID(project: project, number: number), title: title, body: body ?? "",
                author: user?.login ?? "ghost", avatar: user?.avatar, state: status, updated: updatedAt,
                base: base.sha, head: head.sha, baseBranch: base.ref, headBranch: head.ref,
                additions: additions, deletions: deletions, fileCount: changedFiles, commentCount: nil,
                commitCount: commits)
        }
    }

    struct File: Decodable {
        let filename: String
        let previousFilename: String?
        let status: FileStatus
        let sha: String?
        let additions, deletions: Int
        let patch: String?
        let contentsUrl: String?

        // The commit it was read at.
        fileprivate var ref: String? {
            contentsUrl.flatMap(URLComponents.init)?.queryItems?.first { $0.name == "ref" }?.value
        }

        var change: ChangedFile {
            ChangedFile(
                path: filename, previousPath: previousFilename, sha: sha ?? "", status: status,
                additions: additions, deletions: deletions, patch: patch)
        }
    }

    private struct Message: Decodable {
        let id: Int64
        let user: User?
        let body: String?
        let submittedAt, createdAt: Date?
        let htmlUrl, path, side, subjectType, state, commitId: String?
        let line, startLine: Int?
        let inReplyToId: Int64?

        func comment(_ channel: Channel) -> ReviewComment? {
            // An approval says something without a word of text.
            let verdict = channel == .review ? state.flatMap { Verdict(state: $0.uppercased()) } : nil
            let body = body ?? ""
            guard verdict != nil || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                let date = channel == .review ? submittedAt : createdAt
            else { return nil }
            let inline = channel == .inline
            // GitHub keeps original_line on superseded comments. It cannot anchor the current diff.
            return ReviewComment(
                id: "\(channel.idPrefix)\(id)", author: user?.login ?? "ghost", avatar: user?.avatar, date: date,
                body: body, path: inline ? path : nil, line: inline ? line : nil, startLine: inline ? startLine : nil,
                isLeft: side == "LEFT", replyTo: inReplyToId.map { "\(Channel.inline.idPrefix)\($0)" },
                outdated: inline && inReplyToId == nil && line == nil && subjectType != "file",
                url: GitHub.commentURL(htmlUrl), verdict: verdict)
        }
    }
}
