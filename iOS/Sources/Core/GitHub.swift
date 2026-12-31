import Foundation

struct GitHub: Service {
    private let token: String?
    private let session: URLSession
    private let offline: Bool

    init(
        token: String? = nil, session: URLSession? = nil,
        offline: Bool = ProcessInfo.processInfo.environment["BETTERGIT_OFFLINE"] == "1"
    ) {
        self.offline = offline
        self.token = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session ?? Self.shared
    }

    private static let shared: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 50
        return URLSession(configuration: config)
    }()

    func viewer() async throws -> String {
        let reply = try await get("user")
        return try reply.decode(User.self).login
    }

    func pulls(_ project: Project, page: Int) async throws -> [Pull] {
        let reply = try await get(
            "repos/\(project.slug)/pulls",
            query: [
                URLQueryItem(name: "state", value: "all"), URLQueryItem(name: "sort", value: "updated"),
                URLQueryItem(name: "direction", value: "desc"), URLQueryItem(name: "per_page", value: "30"),
                URLQueryItem(name: "page", value: String(page)),
            ])
        return try reply.decode([Request].self).map { $0.pull(in: project) }
    }

    func pull(_ id: PullID) async throws -> Pull {
        let reply = try await get("repos/\(id.project.slug)/pulls/\(id.number)")
        let item = try reply.decode(Request.self)
        guard item.number == id.number else { throw ReaderError.changed }
        return item.pull(in: id.project)
    }

    func files(_ id: PullID) async throws -> Batch<ChangedFile> {
        let path = "repos/\(id.project.slug)/pulls/\(id.number)/files"
        let (files, warnings) = try await pages(File.self, path, name: "Changed files", pageLimit: 30)
        guard Set(files.map { Data($0.filename.utf8) }).count == files.count else { throw ReaderError.changed }
        return Batch(items: files.map(\.change), warnings: warnings)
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
        return Batch(items: items, warnings: warnings)
    }

    private func messages(_ id: PullID, _ channel: Channel) async -> Result<Batch<ReviewComment>, Error> {
        let path = "repos/\(id.project.slug)/\(channel.path(id.number))"
        do {
            let (messages, warnings) = try await pages(Message.self, path, name: channel.rawValue, pageLimit: 10)
            return .success(Batch(items: messages.compactMap { $0.comment(channel) }, warnings: warnings))
        } catch {
            return .failure(error)
        }
    }

    private func pages<T: Decodable>(_ type: T.Type, _ path: String, name: String, pageLimit: Int)
        async throws -> ([T], [String])
    {
        var items: [T] = []
        var total = 0
        for page in 1...pageLimit {
            try Task.checkCancellation()
            do {
                let reply = try await get(
                    path,
                    query: [
                        URLQueryItem(name: "per_page", value: "100"),
                        URLQueryItem(name: "page", value: String(page)),
                    ])
                total += reply.data.count
                items += try reply.decode([T].self)
                try Task.checkCancellation()
                // Never send credentials to an address from a Link header.
                guard reply.response.value(forHTTPHeaderField: "Link")?.contains("rel=\"next\"") == true else {
                    return (items, [])
                }
                if total >= 12 * 1024 * 1024 { break }
            } catch {
                try Task.checkCancellation()
                guard !items.isEmpty, !(error is CancellationError) else { throw error }
                return (items, ["\(name) incomplete. \(error.localizedDescription)"])
            }
        }
        return (items, ["\(name) incomplete. Showing the first \(items.count) entries."])
    }

    private func get(_ path: String, query: [URLQueryItem] = [], raw: Bool = false) async throws -> Reply {
        try Task.checkCancellation()
        guard !offline else { throw ReaderError.offline }
        let base = URL(string: "https://api.github.com")!
        var request = URLRequest(url: base.appending(path: path).appending(queryItems: query))
        request.setValue("BetterGit-iPhone", forHTTPHeaderField: "User-Agent")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(
            raw ? "application/vnd.github.raw+json" : "application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty {
            guard token.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw ReaderError.message("Check your GitHub token.")
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let task = session.dataTask(with: request)
        let (results, channel) = AsyncThrowingStream<Reply, Error>.makeStream()
        task.delegate = Download(limit: (raw ? 5 : 8) * 1024 * 1024, channel: channel)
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
    private struct Reply: Sendable {
        let response: HTTPURLResponse
        let data: Data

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
        private let channel: AsyncThrowingStream<Reply, Error>.Continuation
        private var body = Data()

        init(limit: Int, channel: AsyncThrowingStream<Reply, Error>.Continuation) {
            self.limit = limit
            self.channel = channel
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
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

        private static func failure(_ response: HTTPURLResponse) -> ReaderError {
            let remaining = response.value(forHTTPHeaderField: "X-RateLimit-Remaining")
            let retry = response.value(forHTTPHeaderField: "Retry-After")
            switch response.statusCode {
            case 429,
                403 where remaining == "0" || retry != nil:
                let message = "GitHub rate limit reached."
                if let seconds = Int(retry ?? ""), seconds > 0 {
                    return .message("\(message) Try again in \(seconds) seconds.")
                }
                if let value = Double(response.value(forHTTPHeaderField: "X-RateLimit-Reset") ?? ""), value.isFinite {
                    let date = Date(timeIntervalSince1970: value)
                    return .message("\(message) Try again at \(date.formatted(date: .omitted, time: .shortened)).")
                }
                return .message("\(message) Try again later.")
            case 401: return .message("GitHub rejected this token. Check it in Settings.")
            case 403: return .message("GitHub denied access. Check repository permissions.")
            case 404: return .message("Not found. Check the link or your access to this repository.")
            case 300..<400: return .message("GitHub redirected this request. Check the repository address.")
            default: return .message("GitHub returned HTTP \(response.statusCode). Try again later.")
            }
        }
    }
}

extension GitHub {
    private struct User: Decodable {
        let login: String
        let avatarUrl: String?

        var avatar: URL? { GitHub.link(avatarUrl, host: "avatars.githubusercontent.com") }
    }

    private static func link(_ text: String?, host: String) -> URL? {
        guard let text, let url = URL(string: text), url.scheme == "https", url.host == host,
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
        let additions, deletions, changedFiles, comments, reviewComments: Int?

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
                additions: additions, deletions: deletions, fileCount: changedFiles,
                commentCount: comments.map { $0 + (reviewComments ?? 0) })
        }
    }

    private struct File: Decodable {
        let filename: String
        let previousFilename: String?
        let status: FileStatus
        let sha: String?
        let additions, deletions: Int
        let patch: String?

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
        let htmlUrl, path, side, subjectType: String?
        let line, startLine: Int?
        let inReplyToId: Int64?

        func comment(_ channel: Channel) -> ReviewComment? {
            guard let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                let date = channel == .review ? submittedAt : createdAt
            else { return nil }
            let inline = channel == .inline
            // GitHub keeps original_line on superseded comments. It cannot anchor the current diff.
            return ReviewComment(
                id: "\(channel.idPrefix)\(id)", author: user?.login ?? "ghost", avatar: user?.avatar, date: date,
                body: body, path: inline ? path : nil, line: inline ? line : nil, startLine: inline ? startLine : nil,
                isLeft: side == "LEFT", replyTo: inReplyToId.map { "\(Channel.inline.idPrefix)\($0)" },
                outdated: inline && inReplyToId == nil && line == nil && subjectType != "file",
                url: GitHub.link(htmlUrl, host: "github.com"))
        }
    }
}
