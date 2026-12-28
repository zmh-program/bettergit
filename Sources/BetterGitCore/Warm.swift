import Foundation

package struct WarmCommand {
    private let directory: URL
    package let numbers: [Int]
    package let language: InsightLanguage?
    package let profile: AgentProfile?
    package let json, refresh: Bool

    package init?(_ arguments: [String], cwd: URL = URL.currentDirectory()) throws {
        let prefix = arguments.first == "-C" || arguments.first == "--repo" ? 2 : 0
        var args = arguments.dropFirst(prefix)
        guard args.popFirst() == "warm" else { return nil }
        let usage = ReaderError("Expected warm pr NUMBER ... [--language zh-Hans] [--json] [--refresh].")
        guard args.popFirst() == "pr" else { throw usage }
        var flags = Set<String>()
        var numbers = [String]()
        var language: InsightLanguage?
        var options: [String: String] = [:]
        while let arg = args.popFirst() {
            if !arg.hasPrefix("-") {
                numbers.append(arg)
                continue
            }
            guard flags.insert(arg).inserted else { throw usage }
            switch arg {
            case "--json", "--refresh": continue
            case "--agent", "--model", "--effort":
                guard let value = args.popFirst(), !value.hasPrefix("-"), !value.isEmpty else { throw usage }
                options[arg] = value
            case "--language":
                guard let code = args.popFirst() else { throw usage }
                language =
                    switch code.lowercased() {
                    case "zh-hans", "zh-cn": .simplifiedChinese
                    case "zh-hant", "zh-tw": .traditionalChinese
                    case "en": .english
                    case "ja": .japanese
                    case "ko": .korean
                    case "de": .german
                    case "fr": .french
                    case "es": .spanish
                    case "pt": .portuguese
                    case "original": .original
                    default: nil
                    }
                guard language != nil else { throw ReaderError("Use a language code from bettergit --help.") }
            default: throw usage
            }
        }
        let command = try ReaderCommand(Array(arguments.prefix(prefix)) + ["pr"] + numbers, cwd: cwd)
        guard case .pulls(let ids) = command.target else { throw usage }
        self.numbers = ids
        if options.isEmpty {
            profile = nil
        } else {
            let name = options["--agent"] ?? "deepseek"
            guard let agent = ReviewAgent.allCases.first(where: { $0.rawValue.lowercased() == name.lowercased() }),
                agent.canRun
            else { throw ReaderError("Choose deepseek, codex or claude.") }
            var selected = AgentProfile.saved(
                in: UserDefaults(suiteName: "local.bettergit.app") ?? .standard, agent: agent)
            if let model = options["--model"] { selected.model = model }
            if let effort = options["--effort"] { selected.effort = effort }
            try selected.validate()
            profile = selected
        }
        self.language = language
        directory = command.directory
        json = flags.contains("--json")
        refresh = flags.contains("--refresh")
    }

    package func project() async throws -> Repository {
        try await Projects.project(directory)
    }
}

package struct WarmPlan: Sendable {
    fileprivate var useTools = false
    package let pull: PullRequest
    package let request: InsightRequest
    package let cached: Insight?
    fileprivate let account: String
}

package struct WarmSnapshot: Encodable, Sendable {
    package let slug: String
    package let number: Int
    package let base, head: String
    package let language: InsightLanguage
    package let cached: Bool
    package let snapshot: Insight
}

extension Reader {
    private static func latest(_ slug: String, _ number: Int) async throws -> PullRequest {
        try await GitHub.fetch(slug, number).0.model(slug)
    }

    package func prepareWarm(
        _ repo: Repository, number: Int, language: InsightLanguage = .simplifiedChinese, profile: AgentProfile? = nil
    ) async throws -> WarmPlan {
        let plan = try await prepareWarm(repo, number: number, language: language, fetch: Self.latest)
        guard let profile else { return plan }
        try profile.validate()
        var input = plan.request
        input.profile = profile
        return WarmPlan(
            useTools: true, pull: plan.pull, request: input, cached: cachedInsight(input), account: plan.account)
    }

    func prepareWarm(
        _ repo: Repository, number: Int, language: InsightLanguage = .simplifiedChinese,
        fetch: @Sendable (String, Int) async throws -> PullRequest
    ) async throws -> WarmPlan {
        guard let slug = repo.slug, number > 0 else { throw ReaderError("Select a project with a GitHub origin.") }
        let account = scope
        let pull = try await fetch(slug, number)
        guard pull.slug == slug, pull.number == number else { throw GitHub.unavailable }
        let changes = try await changes(repo, .pull(pull))
        try Task.checkCancellation()
        guard scope == account else { throw CancellationError() }
        let request = InsightRequest(
            .review, language: language, repository: repo.path, title: pull.title, pull: pull, changes: changes)
        return WarmPlan(pull: pull, request: request, cached: cachedInsight(request), account: account)
    }

    package func warm(
        _ plan: WarmPlan, refresh: Bool = false, ask: (@Sendable (String) async throws -> String)? = nil
    ) async throws -> WarmSnapshot {
        try await warm(plan, refresh: refresh, ask: ask ?? DSH.answer, fetch: Self.latest)
    }

    package func autoWarm(
        _ repo: Repository, pull: PullRequest, language: InsightLanguage, clones: [Repository] = []
    ) async throws -> WarmSnapshot {
        try await autoWarm(repo, pull: pull, language: language, clones: clones, ask: DSH.answer, fetch: Self.latest)
    }

    func autoWarm(
        _ repo: Repository, pull: PullRequest, language: InsightLanguage, clones: [Repository] = [],
        ask: @escaping @Sendable (String) async throws -> String,
        fetch: @escaping @Sendable (String, Int) async throws -> PullRequest
    ) async throws -> WarmSnapshot {
        guard try await Projects.project(URL(fileURLWithPath: repo.path)) == repo else {
            throw ReaderError("The project origin changed. Refresh this project before automatic review.")
        }
        let plan = try await prepareWarm(repo, number: pull.number, language: language) { _, _ in pull }
        let key = try plan.request.key(account: plan.account)
        let previousKeys = try Set(clones + [repo]).filter { $0.slug?.lowercased() == pull.slug.lowercased() }
            .map { try plan.request.key(account: plan.account, clone: $0) }
        return try await warm(
            plan, automatic: true, previousKeys: previousKeys,
            ask: { prompt in
                try await self.meteredWarm(prompt, key: key, previousKeys: previousKeys, ask: ask)
            }, fetch: fetch)
    }

    func warm(
        _ plan: WarmPlan, refresh: Bool = false, automatic: Bool = false, previousKeys: [String] = [],
        ask: @escaping @Sendable (String) async throws -> String,
        fetch: @Sendable (String, Int) async throws -> PullRequest
    ) async throws -> WarmSnapshot {
        try Task.checkCancellation()
        guard scope == plan.account else { throw CancellationError() }
        let pull = plan.pull
        let key = try plan.request.key(account: plan.account)
        var existing: Insight? = refresh ? nil : store.get(key) ?? plan.cached
        let lock = existing == nil ? try await warmLock(key) : nil
        defer { if let lock { close(lock) } }
        guard scope == plan.account else { throw CancellationError() }
        if lock != nil, !refresh {
            existing = store.get(key)
            for old in previousKeys where existing == nil {
                if let guide: Insight = store.get(old) {
                    store.put(key, guide)
                    existing = guide
                }
            }
        }
        let answer: Insight
        if let existing {
            answer = existing
        } else {
            answer = try await analyses.value(key) {
                if plan.useTools { return try await ToolReview.run(plan.request) }
                return try await InsightAnalysis.run(plan.request, ask: ask)
            }
        }
        if !automatic || existing == nil {
            // A revert can yield a familiar tree with a new commit. Verify both refs and the prose before publishing.
            let latest = try await fetch(pull.slug, pull.number)
            try Task.checkCancellation()
            guard plan.account == scope else { throw CancellationError() }
            guard latest.id == pull.id, latest.head == pull.head, latest.base == pull.base, latest.state == pull.state,
                latest.title == pull.title, latest.body == pull.body
            else { throw ReaderError("The pull request changed during generation. Run warm again.") }
        }
        if existing == nil, !store.put(key, answer) { throw ReaderError("Could not save the review to Better Git.") }
        return WarmSnapshot(
            slug: pull.slug, number: pull.number, base: pull.base, head: pull.head, language: plan.request.language,
            cached: existing != nil, snapshot: answer)
    }
}
