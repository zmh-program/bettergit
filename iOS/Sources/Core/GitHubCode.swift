import Foundation

// Commits, code and people, beside the lists of pull requests.
extension GitHub {
    private static func owner(_ project: Project) -> [String: String] {
        ["owner": project.owner, "name": project.name]
    }

    // MARK: Commits

    func history(_ project: Project, of branch: String?, path: String?, after cursor: String?) async throws -> Log {
        // The plain list counts its pages, and GraphQL names a place in the list.
        let page = cursor.flatMap { Int($0) }
        if isSignedIn, page == nil {
            do {
                return try await log(project, of: branch, path: path, after: cursor)
            } catch let error as ReaderError {
                // The checks of a large project can take GraphQL too long. The plain list still answers.
                guard cursor == nil, case .message = error, error != Self.empty, error != Self.gone else { throw error }
            }
        }
        let number = page ?? 1
        var query = [
            URLQueryItem(name: "per_page", value: "30"), URLQueryItem(name: "page", value: String(number)),
        ]
        if let branch { query.append(URLQueryItem(name: "sha", value: branch)) }
        if let path { query.append(URLQueryItem(name: "path", value: path)) }
        let reply = try await get("repos/\(project.slug)/commits", query: query)
        return Log(
            commits: try reply.decode([Entry].self).map { $0.commit(in: project) },
            next: reply.hasNextPage ? String(number + 1) : nil)
    }

    static let empty = ReaderError.message("There is nothing in this repository yet.")
    private static let gone = ReaderError.message("This branch is not there any more.")

    private func log(_ project: Project, of branch: String?, path: String?, after cursor: String?) async throws -> Log {
        struct Payload: Decodable {
            struct Branch: Decodable { let name: String }
            struct History: Decodable {
                let pageInfo: Results.Place
                let nodes: [Lenient<Node>]
            }
            struct Head: Decodable { let history: History? }
            struct Holder: Decodable {
                let defaultBranchRef: Branch?
                let object: Head?
            }
            let repository: Holder?
        }
        let query = """
            query Log($owner: String!, $name: String!, $branch: String!, $path: String, $after: String) {
              repository(owner: $owner, name: $name) {
                defaultBranchRef { name }
                object(expression: $branch) {
                  ... on Commit {
                    history(first: 30, after: $after, path: $path) {
                      pageInfo { hasNextPage endCursor }
                      nodes { ...Entry additions deletions changedFilesIfAvailable statusCheckRollup { state } }
                    }
                  }
                }
              }
            }
            \(Self.entry)
            """
        var values = Self.owner(project)
        values["branch"] = branch ?? "HEAD"
        values["path"] = path
        values["after"] = cursor
        guard let repository = try await ask(Payload.self, query, values).repository else {
            throw ReaderError.missing
        }
        guard let history = repository.object?.history else {
            throw branch == nil ? Self.empty : Self.gone
        }
        return Log(
            commits: history.nodes.compactMap { $0.value?.commit(in: project) },
            next: history.pageInfo.hasNextPage ? history.pageInfo.endCursor : nil,
            branch: repository.defaultBranchRef?.name)
    }

    private static let entry = """
        fragment Entry on Commit {
          oid message committedDate
          parents(first: 2) { nodes { oid } }
          author { name avatarUrl user { login } }
          associatedPullRequests(first: 1) { nodes { number } }
        }
        """

    func commits(_ id: PullID) async throws -> Batch<Commit> {
        let path = "repos/\(id.project.slug)/pulls/\(id.number)/commits"
        let (entries, warnings) = try await pages(Entry.self, path, name: "Commits", pageLimit: 3)
        // GitHub names every one of them after this pull request or not at all.
        return Batch(items: entries.map { $0.commit(in: id.project, number: id.number) }, warnings: warnings)
    }

    func commit(_ project: Project, _ sha: String) async throws -> Change {
        var commit: Commit?
        var files: [ChangedFile] = []
        var warnings: [String] = []
        for page in 1...30 {
            let reply = try await get(
                "repos/\(project.slug)/commits/\(sha)",
                query: [URLQueryItem(name: "per_page", value: "100"), URLQueryItem(name: "page", value: String(page))])
            let entry = try reply.decode(Entry.self)
            commit = commit ?? entry.commit(in: project)
            files += (entry.files ?? []).map(\.change)
            guard reply.hasNextPage else { break }
            if page == 30 { warnings = ["Showing the first \(files.count) files."] }
        }
        guard let commit else { throw CancellationError() }
        return Change(commits: [commit], count: 1, files: Batch(items: files, warnings: warnings))
    }

    func compare(_ project: Project, _ base: String, _ head: String) async throws -> Change {
        struct Comparison: Decodable {
            let status: Change.Standing
            let totalCommits: Int
            let commits: [Entry]
            let files: [File]?
        }
        let reply = try await get("repos/\(project.slug)/compare/\(base)...\(head)").decode(Comparison.self)
        let files = (reply.files ?? []).map(\.change)
        return Change(
            commits: reply.commits.reversed().map { $0.commit(in: project) }, count: reply.totalCommits,
            files: Batch(items: files, warnings: files.count >= 300 ? ["Showing the first 300 files."] : []),
            standing: reply.status)
    }

    // MARK: Code

    func tree(_ project: Project, at commit: String?) async throws -> Tree {
        struct Listing: Decodable {
            struct Item: Decodable {
                let path, type, sha: String
                let size: Int?
            }
            let sha: String
            let tree: [Item]
            let truncated: Bool
        }
        // The list of a very large repository is longer than anything else that is read here.
        let listing = try await get(
            "repos/\(project.slug)/git/trees/\(commit ?? "HEAD")", query: [URLQueryItem(name: "recursive", value: "1")],
            limit: 48
        ).decode(Listing.self)
        return Tree(
            sha: listing.sha,
            files: listing.tree.filter { $0.type != "tree" }.map {
                Tree.File(path: $0.path, sha: $0.sha, size: $0.type == "blob" ? $0.size ?? 0 : nil)
            }, isCut: listing.truncated)
    }

    func branches(_ project: Project) async throws -> [String] {
        struct Branch: Decodable { let name: String }
        return try await pages(Branch.self, "repos/\(project.slug)/branches", name: "Branches", pageLimit: 5).0
            .map(\.name)
    }

    // GitHub only searches the code for somebody it knows.
    func code(matching text: String, in project: Project) async throws -> [Finding] {
        struct Hit: Decodable {
            struct Match: Decodable { let fragment: String? }
            let path, sha: String
            let textMatches: [Match]?
        }
        let words = Self.words(text)
        guard isSignedIn, !words.isEmpty else { return [] }
        let found = try await search(
            Found<Hit>.self, "code", "\(words) \(Self.joined([project]))", count: 20, as: "text-match+json")
        return (found?.items ?? []).map { hit in
            Finding(path: hit.path, sha: hit.sha, excerpts: (hit.textMatches ?? []).compactMap(\.fragment))
        }
    }

    func blame(_ path: String, in project: Project, at commit: String) async throws -> [Blame] {
        struct Payload: Decodable {
            struct Range: Decodable {
                let startingLine, endingLine: Int
                let commit: Node
            }
            struct Ranges: Decodable { let ranges: [Lenient<Range>] }
            struct Head: Decodable { let blame: Ranges? }
            struct Holder: Decodable { let object: Head? }
            let repository: Holder?
        }
        let query = """
            query Blame($owner: String!, $name: String!, $commit: String!, $path: String!) {
              repository(owner: $owner, name: $name) {
                object(expression: $commit) {
                  ... on Commit { blame(path: $path) { ranges { startingLine endingLine commit { ...Entry } } } }
                }
              }
            }
            \(Self.entry)
            """
        var values = Self.owner(project)
        (values["commit"], values["path"]) = (commit, path)
        guard let blame = try await ask(Payload.self, query, values).repository?.object?.blame else {
            throw ReaderError.message("GitHub can’t tell who wrote this file.")
        }
        return blame.ranges.compactMap(\.value).map {
            Blame(first: $0.startingLine, last: $0.endingLine, commit: $0.commit.commit(in: project))
        }
    }

    // MARK: Reviews

    func headway(_ id: PullID) async throws -> Headway {
        struct Payload: Decodable {
            struct Comment: Decodable { let fullDatabaseId: String? }
            struct Comments: Decodable { let nodes: [Comment] }
            struct Thread: Decodable {
                let isResolved: Bool
                let comments: Comments
            }
            struct File: Decodable { let path, viewerViewedState: String }
            struct List<Item: Decodable>: Decodable {
                let pageInfo: Results.Place
                let nodes: [Lenient<Item>]?
                var items: [Item] { (nodes ?? []).compactMap(\.value) }
            }
            struct Request: Decodable {
                let reviewThreads: List<Thread>?
                let files: List<File>?
            }
            struct Holder: Decodable { let pullRequest: Request? }
            let repository: Holder?
        }
        struct Variables: Encodable {
            let owner, name: String
            let number: Int
            var threads = true
            var files = true
            var thread, file: String?
        }
        guard isSignedIn else { return Headway() }
        let query = """
            query Headway(
              $owner: String!, $name: String!, $number: Int!, $threads: Boolean!, $files: Boolean!, $thread: String,
              $file: String
            ) {
              repository(owner: $owner, name: $name) {
                pullRequest(number: $number) {
                  reviewThreads(first: 100, after: $thread) @include(if: $threads) {
                    pageInfo { hasNextPage endCursor }
                    nodes { isResolved comments(first: 1) { nodes { fullDatabaseId } } }
                  }
                  files(first: 100, after: $file) @include(if: $files) {
                    pageInfo { hasNextPage endCursor }
                    nodes { path viewerViewedState }
                  }
                }
              }
            }
            """
        var headway = Headway()
        var variables = Variables(owner: id.project.owner, name: id.project.name, number: id.number)
        for _ in 0..<5 where variables.threads || variables.files {
            guard let pull = try await ask(Payload.self, query, variables).repository?.pullRequest else { break }
            for thread in pull.reviewThreads?.items ?? [] {
                if let first = thread.comments.nodes.first?.fullDatabaseId {
                    headway.threads[Self.inlineID(first)] = thread.isResolved
                }
            }
            for file in pull.files?.items ?? [] where file.viewerViewedState == "VIEWED" {
                headway.viewed.append(file.path)
            }
            variables.threads = pull.reviewThreads?.pageInfo.hasNextPage ?? false
            variables.files = pull.files?.pageInfo.hasNextPage ?? false
            variables.thread = pull.reviewThreads?.pageInfo.endCursor
            variables.file = pull.files?.pageInfo.endCursor
        }
        return headway
    }

    func checks(_ project: Project, _ sha: String) async throws -> Batch<Check> {
        struct Listing: Decodable { let checkRuns: [Run] }
        struct Runs: Decodable { let workflowRuns: [Run] }
        struct Statuses: Decodable { let statuses: [Status] }
        struct Run: Decodable {
            let id: Int64
            let name: String?
            let status: String?
            let conclusion: String?
            let detailsUrl, htmlUrl: String?
            let startedAt, completedAt: Date?
            let output: Output?
            struct Output: Decodable { let title: String? }

            var check: Check {
                let result: Check.Result =
                    switch (status, conclusion) {
                    case ("completed", "success"): .passed
                    case ("completed", "skipped"), ("completed", "neutral"), ("completed", "stale"): .skipped
                    case ("completed", _): .failed
                    default: .running
                    }
                return Check(
                    id: "run-\(id)", name: name ?? "Check", result: result, note: output?.title,
                    url: ReviewMedia.url(htmlUrl ?? detailsUrl),
                    seconds: startedAt.flatMap { start in completedAt.map { Int($0.timeIntervalSince(start)) } })
            }
        }
        struct Status: Decodable {
            let context, state: String
            let description, targetUrl: String?

            var check: Check {
                let result: Check.Result = state == "success" ? .passed : state == "pending" ? .running : .failed
                return Check(
                    id: "status-\(context)", name: context, result: result, note: description,
                    url: ReviewMedia.url(targetUrl))
            }
        }
        let path = "repos/\(project.slug)/commits/\(sha)"
        let size = URLQueryItem(name: "per_page", value: "100")
        // nil when it may not be read. Checks and statuses are permissions of their own, and reading code needs neither.
        @Sendable func runs(for client: GitHub) async throws -> [Check]? {
            try await Self.allowed {
                try await client.get("\(path)/check-runs", query: [size]).decode(Listing.self).checkRuns.map(\.check)
            }
        }
        @Sendable func statuses(for client: GitHub) async throws -> [Check]? {
            try await Self.allowed {
                try await client.get("\(path)/status", query: [size]).decode(Statuses.self).statuses.map(\.check)
            }
        }
        // No token with chosen permissions may read checks, and what GitHub ran for them is another permission again.
        @Sendable func workflows() async throws -> [Check]? {
            try await Self.allowed {
                try await get(
                    "repos/\(project.slug)/actions/runs", query: [URLQueryItem(name: "head_sha", value: sha), size]
                ).decode(Runs.self).workflowRuns.map(\.check)
            }
        }
        async let ownStatuses = statuses(for: self)
        var ran = try await runs(for: self)
        var stated = (try? await ownStatuses) ?? nil
        var isWhole = ran != nil && stated != nil
        if isSignedIn, !isWhole {
            let isMissing = ran == nil
            // In a public project they are there for anyone who comes without a token.
            async let open = runs(for: guest)
            async let flows = isMissing ? workflows() : nil
            if let open = (try? await open) ?? nil {
                ran = ran ?? open
                if stated == nil { stated = (try? await statuses(for: guest)) ?? nil }
                isWhole = stated != nil
            } else if isMissing {
                ran = (try? await flows) ?? nil
            }
        }
        // An empty list would read as if nothing had run.
        if ran == nil, stated?.isEmpty != false { throw ReaderError.denied }
        return Batch(
            items: (ran ?? []) + (stated ?? []),
            warnings: isWhole ? [] : ["Some checks couldn’t be read, so there can be more."])
    }

    private static func allowed<T>(_ read: () async throws -> T) async throws -> T? {
        do { return try await read() } catch ReaderError.denied { return nil } catch ReaderError.missing { return nil }
    }

    // MARK: Apps

    func app(_ slug: String) async throws -> Registration {
        guard Registration.isSlug(slug) else { throw ReaderError.missing }
        struct App: Decodable {
            let clientId, slug, name: String?
            let owner: Owner?
            struct Owner: Decodable { let login, type: String? }
        }
        let app = try await get("apps/\(slug)").decode(App.self)
        guard
            let registration = Registration(
                client: app.clientId ?? "", slug: app.slug ?? slug, name: app.name,
                organization: app.owner?.type == "Organization" ? app.owner?.login : nil)
        else { throw ReaderError.message("GitHub returned an unreadable response.") }
        return registration
    }

    func isInstalled() async throws -> Bool {
        struct Listing: Decodable { let totalCount: Int }
        return try await get("user/installations", query: [URLQueryItem(name: "per_page", value: "1")])
            .decode(Listing.self).totalCount > 0
    }

    // MARK: People

    // Goes into addresses and searches, so it has to be a name that GitHub gives.
    private static func isName(_ login: String) -> Bool {
        login.wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9_\-]{0,98})(?:\[bot\])?/) != nil
    }

    func person(_ login: String) async throws -> Person {
        guard Self.isName(login) else { throw ReaderError.message("Nobody on GitHub has this name.") }
        struct Profile: Decodable {
            let login: String
            let type, name, avatarUrl, bio, company, location: String?
            let followers, publicRepos: Int?
        }
        func text(_ value: String?) -> String? {
            let value = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        let found = try await get("users/\(login)").decode(Profile.self)
        return Person(
            login: found.login, name: text(found.name), avatar: ReviewMedia.url(found.avatarUrl), bio: text(found.bio),
            company: text(found.company), location: text(found.location), followers: found.followers,
            repositories: found.publicRepos, isOrganization: found.type == "Organization")
    }

    func people(matching text: String) async throws -> [Person] {
        let words = Self.words(text)
        guard !words.isEmpty else { return [] }
        return try await search(Found<User>.self, "users", "\(words) in:login in:name", count: 8)?.items
            .map { Person(login: $0.login, avatar: $0.avatar) } ?? []
    }

    // Each part says something by itself, so one that fails does not hide the others.
    func work(of login: String) async throws -> Work {
        guard Self.isName(login) else { throw ReaderError.message("Nobody on GitHub has this name.") }
        let isBot = Person.isBot(login)
        async let repositories = owned(by: login)
        let author = isBot ? "author:app/\(login.dropLast(5))" : "author:\(login)"
        let authored = "is:pr \(author) archived:false"
        let reviewed = "is:pr reviewed-by:\(login) -author:\(login) archived:false"
        var work = Work()
        if isSignedIn {
            var texts = ["a": "\(authored) sort:updated-desc"]
            if !isBot { texts["b"] = "\(reviewed) sort:updated-desc" }
            let answer = try await ask([String: Results?].self, Self.searches(texts.keys.sorted(), first: 20), texts)
            work.authored = (answer["a"] ?? nil)?.pulls ?? []
            work.reviewed = (answer["b"] ?? nil)?.pulls ?? []
        } else {
            async let others = isBot ? nil : search(Found<Hit>.self, "issues", reviewed, count: 20, sort: "updated")
            work.authored =
                try await search(Found<Hit>.self, "issues", authored, count: 20, sort: "updated")?.items
                .compactMap(\.pull) ?? []
            work.reviewed = (try? await others)?.items.compactMap(\.pull) ?? []
        }
        work.repositories = (try? await repositories) ?? []
        return work
    }

    private func owned(by login: String) async throws -> [Repository] {
        guard !Person.isBot(login) else { return [] }
        return try await get(
            "users/\(login)/repos",
            query: [URLQueryItem(name: "sort", value: "pushed"), URLQueryItem(name: "per_page", value: "20")]
        ).decode([Place].self).compactMap(\.repository)
    }
}

extension GitHub {
    // A commit as the plain lists tell it.
    struct Entry: Decodable {
        struct Signature: Decodable {
            let name: String?
            let date: Date?
        }
        struct Body: Decodable {
            let message: String
            let author, committer: Signature?
        }
        struct Parent: Decodable { let sha: String }
        struct Stats: Decodable { let additions, deletions: Int }
        let sha: String
        let commit: Body
        // Empty and not missing where the address belongs to nobody.
        let author: Lenient<User>?
        let parents: [Parent]?
        let stats: Stats?
        let files: [File]?

        func commit(in project: Project, number: Int? = nil) -> Commit {
            Commit(
                project: project, sha: sha, message: commit.message, author: author?.value?.login,
                name: commit.author?.name ?? "", avatar: author?.value?.avatar,
                date: commit.committer?.date ?? commit.author?.date ?? .distantPast,
                parents: (parents ?? []).map(\.sha), additions: stats?.additions, deletions: stats?.deletions,
                number: number)
        }
    }

    // The same from GraphQL, which also knows what was checked and where it came from.
    struct Node: Decodable {
        struct Actor: Decodable {
            struct Account: Decodable { let login: String }
            let name, avatarUrl: String?
            let user: Account?
        }
        struct Parent: Decodable { let oid: String }
        struct Parents: Decodable { let nodes: [Parent]? }
        struct Request: Decodable { let number: Int }
        struct Requests: Decodable { let nodes: [Lenient<Request>]? }
        let oid, message: String
        let committedDate: Date
        let author: Actor?
        let parents: Parents?
        let associatedPullRequests: Requests?
        let statusCheckRollup: Row.Rollup?
        let additions, deletions, changedFilesIfAvailable: Int?

        func commit(in project: Project) -> Commit {
            Commit(
                project: project, sha: oid, message: message, author: author?.user?.login, name: author?.name ?? "",
                avatar: ReviewMedia.url(author?.avatarUrl), date: committedDate,
                parents: (parents?.nodes ?? []).map(\.oid), additions: additions, deletions: deletions,
                fileCount: changedFilesIfAvailable, checks: statusCheckRollup?.checks,
                number: associatedPullRequests?.nodes?.first?.value?.number)
        }
    }
}
