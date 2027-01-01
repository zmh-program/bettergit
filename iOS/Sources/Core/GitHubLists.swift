import Foundation

// The lists across projects. One request to GraphQL answers what takes dozens of others. Without an account there is
// only the search.
extension GitHub {
    // GitHub takes at most five operators in a search, which joins six repositories.
    static let chunk = 6

    static func joined(_ projects: some Collection<Project>) -> String {
        let names = projects.map { "repo:\($0.slug)" }
        return names.count == 1 ? names[0] : "(\(names.joined(separator: " OR ")))"
    }

    private static func chunks(_ projects: [Project], of size: Int) -> [ArraySlice<Project>] {
        stride(from: 0, to: projects.count, by: size).map { projects[$0..<min($0 + size, projects.count)] }
    }

    static func day(_ date: Date) -> String { date.formatted(.iso8601.year().month().day()) }

    func inbox(_ projects: [Project], closedSince: Date) async throws -> Feed {
        isSignedIn
            ? try await ownInbox(projects, since: Self.day(closedSince))
            : try await guestInbox(projects, since: Self.day(closedSince))
    }

    private func ownInbox(_ projects: [Project], since: String) async throws -> Feed {
        let chunks = Self.chunks(projects, of: Self.chunk)
        var texts = [
            "requested": "is:pr is:open review-requested:@me archived:false sort:updated-desc",
            "authored": "is:pr is:open author:@me archived:false sort:updated-desc",
            "closed": "is:pr is:closed author:@me closed:>=\(since) sort:updated-desc",
        ]
        for (index, chunk) in chunks.enumerated() {
            texts["open\(index)"] = "is:pr is:open \(Self.joined(chunk)) sort:updated-desc"
            texts["closed\(index)"] = "is:pr is:closed closed:>=\(since) \(Self.joined(chunk)) sort:updated-desc"
        }
        let answer = try await ask([String: Results?].self, Self.searches(texts.keys.sorted(), first: 50), texts)

        var feed = Feed()
        func read(_ names: [String], _ kind: InboxSection.Kind) -> [Pull]? {
            let results = names.compactMap { answer[$0] ?? nil }
            if results.contains(where: \.isCut) { feed.cut.insert(kind) }
            return results.count == names.count ? results.flatMap(\.pulls) : nil
        }
        feed.requested = read(["requested"], .requested)
        feed.authored = read(["authored"], .authored)
        feed.projects = read(chunks.indices.map { "open\($0)" }, .projects)
        feed.closedAuthored = read(["closed"], .closed)
        feed.closedProjects = read(chunks.indices.map { "closed\($0)" }, .closed)
        if feed.requested == nil { feed.warnings.append("Review requests are unavailable right now.") }
        if feed.authored == nil { feed.warnings.append("Your pull requests are unavailable right now.") }
        if feed.projects == nil || feed.closedProjects == nil || feed.closedAuthored == nil {
            feed.warnings.append("Some projects are unavailable right now.")
        }
        guard feed.warnings.count < 3 else { throw ReaderError.message("GitHub didn’t answer. Try again later.") }
        return feed
    }

    // A guest may search ten times a minute, so open and closed ones share a request.
    private func guestInbox(_ projects: [Project], since: String) async throws -> Feed {
        var pulls: [Pull] = []
        var feed = Feed(requested: [], authored: [], closedAuthored: [])
        for chunk in Self.chunks(projects, of: Self.chunk - 1) {
            let text = "is:pr (is:open OR closed:>=\(since)) \(Self.joined(chunk))"
            guard let found = try await search(Found<Hit>.self, "issues", text, count: 100, sort: "updated") else {
                feed.warnings.append("GitHub can’t find \(chunk.map(\.slug).formatted(.list(type: .or))).")
                continue
            }
            if (found.totalCount ?? 0) > found.items.count { feed.cut.insert(.projects) }
            pulls += found.items.compactMap(\.pull)
        }
        feed.projects = pulls.filter { PullFilter.open.includes($0.state) }
        feed.closedProjects = pulls.filter { !PullFilter.open.includes($0.state) }
        return feed
    }

    func list(_ project: Project, _ filter: PullFilter, after cursor: String?) async throws -> Page<Pull> {
        struct Variables: Encodable {
            let owner, name: String
            let states: [String]
            let after: String?
        }
        struct Data: Decodable {
            struct Holder: Decodable { let pullRequests: Results? }
            let repository: Holder?
        }
        let query = """
            query List($owner: String!, $name: String!, $states: [PullRequestState!], $after: String) {
              repository(owner: $owner, name: $name) {
                pullRequests(
                  first: 30, after: $after, states: $states, orderBy: {field: UPDATED_AT, direction: DESC}
                ) { pageInfo { hasNextPage endCursor } nodes { ...Row } }
              }
            }
            \(Self.row)
            """
        let states = filter == .open ? ["OPEN"] : ["MERGED", "CLOSED"]
        let answer = try await ask(
            Data.self, query,
            Variables(owner: project.owner, name: project.name, states: states, after: cursor))
        guard let results = answer.repository?.pullRequests else {
            throw ReaderError.message("Not found. Check the link or your access to this repository.")
        }
        // Rows keep the name the project was opened with, also after it was renamed.
        return Page(
            items: results.rows.map { $0.pull(in: project) },
            next: results.pageInfo?.hasNextPage == true ? results.pageInfo?.endCursor : nil)
    }

    // What the reader has to do with comes first, and then what fits best anywhere.
    func pulls(matching text: String, in projects: [Project]) async throws -> [Pull] {
        let words = Self.words(text)
        guard !words.isEmpty else { return [] }
        guard isSignedIn else {
            return try await search(Found<Hit>.self, "issues", "is:pr \(words)", count: 20)?.items
                .compactMap(\.pull) ?? []
        }
        var texts = ["a": "is:pr involves:@me \(words) sort:updated-desc", "c": "is:pr \(words)"]
        if !projects.isEmpty {
            texts["b"] = "is:pr \(words) \(Self.joined(projects.prefix(Self.chunk))) sort:updated-desc"
        }
        let answer = try await ask([String: Results?].self, Self.searches(texts.keys.sorted(), first: 15), texts)
        var seen = Set<PullID>()
        return ["a", "b", "c"].flatMap { (answer[$0] ?? nil)?.pulls ?? [] }.filter { seen.insert($0.id).inserted }
    }

    func pulls(matching text: String, only project: Project) async throws -> [Pull] {
        let words = Self.words(text)
        guard !words.isEmpty else { return [] }
        let query = "is:pr \(words) \(Self.joined([project]))"
        guard isSignedIn else {
            return try await search(Found<Hit>.self, "issues", query, count: 30, sort: "updated")?.items
                .compactMap(\.pull) ?? []
        }
        let texts = ["a": "\(query) sort:updated-desc"]
        return try await ask([String: Results?].self, Self.searches(["a"], first: 30), texts)["a"]??.pulls ?? []
    }

    static func searches(_ names: [String], first: Int) -> String {
        """
        query Lists(\(names.map { "$\($0): String!" }.joined(separator: ", "))) {
        \(names.map {
            "\($0): search(query: $\($0), type: ISSUE_ADVANCED, first: \(first)) { issueCount nodes { ...Row } }"
        }.joined(separator: "\n"))
        }
        \(row)
        """
    }

    private static let row = """
        fragment Row on PullRequest {
          number title state isDraft updatedAt additions deletions changedFiles
          baseRefName baseRefOid headRefName headRefOid totalCommentsCount reviewDecision
          repository { nameWithOwner }
          author { login avatarUrl }
          commits { totalCount }
          latestOpinionatedReviews(first: 10) { nodes { state submittedAt author { login avatarUrl } } }
          statusCheckRollup { state }
        }
        """
}

extension GitHub {
    struct Question<Variables: Encodable>: Encodable {
        let query: String
        let variables: Variables
    }

    struct Fault: Decodable {
        let message: String
    }

    // A token that may not read one field gets null for it and an error beside the data.
    struct Answer<Payload: Decodable>: Decodable {
        let data: Payload?
        let errors: [Fault]?
    }

    struct Results: Decodable {
        struct Place: Decodable {
            let hasNextPage: Bool
            let endCursor: String?
        }
        private let issueCount: Int?
        private let nodes: [Lenient<Row>]?
        let pageInfo: Place?

        var rows: [Row] { (nodes ?? []).compactMap(\.value) }
        var pulls: [Pull] { rows.compactMap { row in row.project.map { row.pull(in: $0) } } }
        var isCut: Bool { (issueCount ?? 0) > (nodes?.count ?? 0) }
    }

    // One entry that cannot be read does not take the others with it.
    struct Lenient<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) { value = try? Value(from: decoder) }
    }

    struct Row: Decodable {
        struct Holder: Decodable { let nameWithOwner: String }
        struct Count: Decodable { let totalCount: Int? }
        struct Reviews: Decodable {
            struct Entry: Decodable {
                let state: String
                let submittedAt: Date?
                let author: User?
            }
            let nodes: [Lenient<Entry>]?

            var reviewers: [Reviewer] {
                let entries = (nodes ?? []).compactMap(\.value)
                    .sorted { $0.submittedAt ?? .distantPast < $1.submittedAt ?? .distantPast }
                return entries.compactMap { entry in
                    guard let verdict = Verdict(state: entry.state), verdict != .dismissed else { return nil }
                    return Reviewer(
                        name: entry.author?.login ?? "ghost", avatar: entry.author?.avatar, verdict: verdict)
                }
            }
        }
        struct Rollup: Decodable {
            let state: String?

            var checks: Checks? {
                switch state {
                case "SUCCESS": .passing
                case "ERROR", "FAILURE": .failing
                case "PENDING", "EXPECTED": .pending
                default: nil
                }
            }
        }
        let number: Int
        let title, state: String
        let isDraft: Bool?
        let updatedAt: Date
        let additions, deletions, changedFiles, totalCommentsCount: Int?
        let baseRefName, baseRefOid, headRefName, headRefOid: String?
        let reviewDecision: String?
        let repository: Holder?
        let author: User?
        let commits: Count?
        let latestOpinionatedReviews: Reviews?
        let statusCheckRollup: Rollup?

        var project: Project? { repository.flatMap { Project($0.nameWithOwner) } }

        func pull(in project: Project) -> Pull {
            let status: PullState =
                switch state {
                case "MERGED": .merged
                case "CLOSED": .closed
                default: isDraft == true ? .draft : .open
                }
            let decision: Decision? =
                switch reviewDecision {
                case "APPROVED": .approved
                case "CHANGES_REQUESTED": .changesRequested
                case "REVIEW_REQUIRED": .reviewRequired
                default: nil
                }
            return Pull(
                id: PullID(project: project, number: number), title: title, body: "",
                author: author?.login ?? "ghost", avatar: author?.avatar, state: status, updated: updatedAt,
                base: baseRefOid ?? "", head: headRefOid ?? "", baseBranch: baseRefName ?? "",
                headBranch: headRefName ?? "", additions: additions, deletions: deletions, fileCount: changedFiles,
                commentCount: totalCommentsCount, checks: statusCheckRollup?.checks, decision: decision,
                reviewers: latestOpinionatedReviews?.reviewers, commitCount: commits?.totalCount)
        }
    }

    struct Found<Item: Decodable>: Decodable {
        let totalCount: Int?
        let items: [Item]
    }

    struct Place: Decodable {
        let fullName: String
        let `private`: Bool?
        let description: String?

        var repository: Repository? {
            Project(fullName).map { Repository(project: $0, isPrivate: `private` ?? false, summary: description) }
        }
    }

    // A pull request as the search knows it, without its branches and lines. It only counts the conversation.
    struct Hit: Decodable {
        struct Merge: Decodable { let mergedAt: Date? }
        let number: Int
        let title, state: String
        let draft: Bool?
        let body: String?
        let user: User?
        let updatedAt: Date
        let repositoryUrl: String
        let pullRequest: Merge?

        var pull: Pull? {
            guard let slug = repositoryUrl.components(separatedBy: "/repos/").last, let project = Project(slug),
                let pullRequest
            else { return nil }
            let status: PullState =
                pullRequest.mergedAt != nil ? .merged : state == "closed" ? .closed : draft == true ? .draft : .open
            return Pull(
                id: PullID(project: project, number: number), title: title, body: body ?? "",
                author: user?.login ?? "ghost", avatar: user?.avatar, state: status, updated: updatedAt,
                base: "", head: "", baseBranch: "", headBranch: "", additions: nil, deletions: nil, fileCount: nil,
                commentCount: nil)
        }
    }
}

extension GitHub.Lenient: Sendable where Value: Sendable {}
