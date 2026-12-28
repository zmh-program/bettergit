import Foundation

struct ExternalReview: Sendable {
    let command: ReaderCommand
    let request: InsightRequest
    let account: String
}

extension InsightRequest {
    package static let published = Notification.Name("local.bettergit.review-published")

    func external() -> InsightRequest {
        var request = self
        request.profile = AgentProfile(agent: .external)
        return request
    }

    package var notificationID: String? {
        guard action == .review else { return nil }
        return try? external().key(account: "")
    }
}

extension Reader {
    func externalReview(_ command: ReaderCommand, language: InsightLanguage) async throws -> ExternalReview {
        let account = scope
        let launch = try await resolve(command)
        let repo = launch.repo
        let pinned: [String]
        let title: String
        let pr: PullRequest?
        let comparison: Comparison
        switch launch.target {
        case .commits(let items) where items.count == 1:
            let commit = items[0]
            title = commit.subject
            pr = nil
            comparison = .commit(commit.sha)
            pinned = ["commit", commit.sha]
        case .pulls(let items) where items.count == 1:
            let current = try await pull(repo, number: items[0].number)
            title = current.title
            pr = current
            comparison = .pull(current)
            pinned = ["pr", String(current.number)]
        case .pullCommit(let pull, let commit):
            title = commit.subject
            pr = pull
            comparison = .commit(commit.sha)
            pinned = ["pr", String(pull.number), "--commit", commit.sha]
        default:
            throw ReaderError("Scope the MCP server to a single PR, PR commit or commit.")
        }
        let set = try await changes(repo, comparison)
        guard scope == account else { throw CancellationError() }
        var request = InsightRequest(
            .review, language: language, repository: repo.path, title: title, pull: pr, changes: set)
        request.profile = .init(agent: .external)
        return try ExternalReview(
            command: ReaderCommand(["-C", repo.path] + pinned), request: request, account: account)
    }

    func publish(_ update: Insight, for review: ExternalReview) throws {
        try Task.checkCancellation()
        guard scope == review.account, let token = review.request.notificationID else { throw CancellationError() }
        let key = try review.request.key(account: review.account)
        var value = update
        value.agent = .external
        guard store.put(key, value), store.put("present/" + key, true) else {
            throw ReaderError("Could not save the review to Better Git.")
        }
        DistributedNotificationCenter.default().postNotificationName(
            InsightRequest.published, object: token, userInfo: nil, deliverImmediately: true)
    }

    // Presentation is independent of generation. External notes must never
    // satisfy an automated review, or overwrite a model's own snapshot.
    package func visibleInsight(_ request: InsightRequest) -> Insight? {
        if request.action == .review, let key = try? request.external().key(account: scope),
            store.get("present/" + key) == true, let result: Insight = store.get(key)
        {
            return result
        }
        return cachedInsight(request)
    }

    package func serveReview(
        arguments: [String], language: InsightLanguage,
        open: @escaping @Sendable (ReaderCommand) async throws -> Void
    ) async throws {
        if arguments.first == "--session" {
            guard arguments.count == 2, let id = UUID(uuidString: arguments[1]) else {
                throw ReaderError("Invalid review session.")
            }
            try await ReviewSession(id: id).serve()
            return
        }
        let command = try ReaderCommand(arguments)
        switch command.target {
        case .pulls(let ids) where ids.count == 1: break
        case .commits(let refs) where refs.count == 1: break
        case .pullCommit: break
        default: throw ReaderError("Use mcp commit REV or mcp pr NUMBER [--commit SHA].")
        }
        // A slow PR fetch must not hold up the MCP handshake.
        let prepare = Task {
            let review = try await externalReview(command, language: language)
            let tools = ReviewTools(
                review.request, publish: { try await self.publish($0, for: review) },
                open: { try await open(review.command) })
            return (tools, review.account)
        }
        defer { prepare.cancel() }
        try await MCPWire.serve(tools: ReviewTools.advertised) { name, data in
            let (tools, account) = try await prepare.value
            try Task.checkCancellation()
            guard await self.scope == account else { throw ReaderError("Account changed. Reconnect this review.") }
            return try await tools.call(name, data)
        }
    }
}
