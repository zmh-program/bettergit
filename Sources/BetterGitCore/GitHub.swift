import Foundation

enum GitHub {
    struct PageInfo: Decodable, Sendable {
        let hasNextPage: Bool
        let endCursor: String?
        var next: String? { hasNextPage ? endCursor : nil }
    }
    struct Connection<T: Decodable & Sendable>: Decodable, Sendable {
        let nodes: [T]
        let pageInfo: PageInfo
    }
    struct Author: Decodable, Sendable {
        let login: String
        let avatarUrl: String?
    }
    struct SHA: Decodable, Sendable { let oid: String }
    struct Envelope<T: Decodable & Sendable>: Decodable, Sendable {
        let data: T
    }
    struct Result: Decodable, Sendable {
        let viewer: Author?
        let repository: Project?
        let node: Thread?
    }
    struct Project: Decodable, Sendable {
        let pullRequests: Connection<Item>?
        let pullRequest: Item?
    }
    struct Count: Decodable, Sendable { let totalCount: Int }
    struct Item: Decodable, Sendable {
        let number: Int
        let title, state, body, headRefOid, baseRefOid, headRefName, baseRefName: String
        let updatedAt: Date
        let author: Author?
        let isDraft: Bool
        let additions, deletions, changedFiles: Int
        let totalCommentsCount: Int
        let reviewThreads: Connection<Thread>?
        let comments, reviews: Connection<Message>?

        func model(_ slug: String) -> PullRequest {
            PullRequest(
                slug: slug, number: number, title: title, author: author?.login ?? "ghost", state: state, body: body,
                draft: isDraft, updated: updatedAt, base: baseRefOid, head: headRefOid, baseBranch: baseRefName,
                headBranch: headRefName, additions: additions, deletions: deletions, changedFiles: changedFiles,
                commentCount: totalCommentsCount, avatarURL: author?.avatarUrl)
        }
    }
    struct Message: Decodable, Sendable {
        let id, body, url: String
        let author: Author?
        let createdAt: Date
        let state, diffHunk: String?
        let commit: SHA?
        let submittedAt: Date?
        func model(_ kind: String) -> Comment {
            Comment(
                id: id, author: author?.login ?? "ghost", body: body, kind: state ?? kind,
                date: submittedAt ?? createdAt, url: url, avatarURL: author?.avatarUrl)
        }
    }
    struct Thread: Decodable, Sendable {
        let id, path, diffSide: String
        let startLine, line, originalLine: Int?
        let isOutdated, isResolved: Bool
        let comments: Connection<Message>
        func model(_ messages: [Message]) -> ReviewThread {
            ReviewThread(
                id: id, path: path, side: diffSide == "LEFT" ? .left : .right, line: isOutdated ? nil : line,
                startLine: isOutdated ? nil : startLine, originalLine: originalLine, outdated: isOutdated,
                resolved: isResolved, hunk: messages.first?.diffHunk ?? "",
                comments: messages.map { $0.model("COMMENTED") })
        }
    }
    static let fields = """
        number title state author { login avatarUrl(size:64) } body updatedAt isDraft baseRefOid headRefOid
        baseRefName headRefName additions deletions changedFiles totalCommentsCount
        """
    static let message = "id body url createdAt author { login avatarUrl(size:64) }"
    static let info = "pageInfo { endCursor hasNextPage }"
    static let thread = "id path diffSide startLine line originalLine isOutdated isResolved"
    static let unavailable = ReaderError("GitHub returned incomplete data. Check access and refresh.")

    static func query(_ gql: String, _ slug: String, number: Int? = nil, cursor: String? = nil, node: String? = nil)
        async throws -> Result
    {
        try Connectivity.check()
        guard let gh = Command.ghPath else { throw ReaderError("Install GitHub CLI and sign in with gh auth login.") }
        let parts = slug.split(separator: "/")
        guard parts.count == 2, Projects.slug("https://github.com/" + slug) == slug else { throw unavailable }
        var args = ["api", "graphql", "--hostname", "github.com", "-f", "query=" + gql]
        if let node {
            args += ["-f", "id=" + node]
        } else {
            args += ["-f", "owner=" + parts[0], "-f", "name=" + parts[1]]
        }
        if let number { args += ["-F", "number=\(number)"] }
        if let cursor { args += ["-f", "cursor=" + cursor] }
        let response = try await Command.run(gh, args, cap: 32 * 1024 * 1024, online: true)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let item = try? decoder.decode(Envelope<Result>.self, from: response.data) else { throw unavailable }
        return item.data
    }

    static func pulls(_ slug: String, open: Bool, cursor: String?) async throws -> ([PullRequest], String?) {
        let filter = open ? "states:[OPEN]," : ""
        let result = try await query(
            """
            query($owner:String!,$name:String!,$cursor:String) {
              repository(owner:$owner,name:$name) {
                pullRequests(first:50,after:$cursor,\(filter)orderBy:{field:UPDATED_AT,direction:DESC}) {
                  nodes { \(fields) } \(info)
                }
              }
            }
            """, slug, cursor: cursor)
        guard let page = result.repository?.pullRequests else { throw unavailable }
        return (page.nodes.map { $0.model(slug) }, page.pageInfo.next)
    }

    static func fetch(_ slug: String, _ number: Int, sections: String = "", cursor: String? = nil) async throws -> (
        Item, String?
    ) {
        let variable = cursor == nil ? "" : ",$cursor:String"
        let result = try await query(
            """
            query($owner:String!,$name:String!,$number:Int!\(variable)) {
              viewer { login }
              repository(owner:$owner,name:$name) {
                pullRequest(number:$number) { \(fields) \(sections) }
              }
            }
            """, slug, number: number, cursor: cursor)
        guard let pr = result.repository?.pullRequest else { throw unavailable }
        return (pr, result.viewer?.login)
    }

    enum Section: CaseIterable {
        case comments, reviews, threads
        func fields(next: Bool) -> String {
            let page = next ? "first:100, after:$cursor" : "first:100"
            switch self {
            case .comments: return "comments(\(page)){ nodes { \(message) } \(info) }"
            case .reviews: return "reviews(\(page)){ nodes { \(message) state submittedAt commit { oid } } \(info) }"
            case .threads:
                return
                    "reviewThreads(\(page)){ nodes { \(thread) comments(first:20){ nodes { \(message) diffHunk } \(info) } } \(info) }"
            }
        }
        func next(_ item: Item) -> String? {
            switch self {
            case .comments: item.comments?.pageInfo.next
            case .reviews: item.reviews?.pageInfo.next
            case .threads: item.reviewThreads?.pageInfo.next
            }
        }
    }
    static func discussion(_ pr: PullRequest) async throws -> Discussion {
        let sections = Section.allCases.map { $0.fields(next: false) }.joined(separator: " ")
        let (first, viewer) = try await fetch(pr.slug, pr.number, sections: sections)
        guard var comments = first.comments?.nodes, var reviews = first.reviews?.nodes,
            var threads = first.reviewThreads?.nodes
        else { throw unavailable }
        var incomplete = false
        for section in Section.allCases {
            var cursor = section.next(first)
            while let next = cursor {
                do {
                    let (item, _) = try await fetch(
                        pr.slug, pr.number, sections: section.fields(next: true), cursor: next)
                    guard item.headRefOid == first.headRefOid else { throw unavailable }
                    comments += item.comments?.nodes ?? []
                    reviews += item.reviews?.nodes ?? []
                    threads += item.reviewThreads?.nodes ?? []
                    cursor = section.next(item)
                } catch {
                    try Task.checkCancellation()
                    incomplete = true
                    break
                }
            }
        }
        var result = [ReviewThread]()
        for entry in threads {
            var messages = entry.comments.nodes
            var cursor = entry.comments.pageInfo.next
            while let next = cursor {
                do {
                    let more = try await query(
                        """
                        query($id:ID!,$cursor:String!){ node(id:$id){ ... on PullRequestReviewThread {
                            \(thread) comments(first:100,after:$cursor){ nodes { \(message) diffHunk } \(info) }
                        } } }
                        """, pr.slug, cursor: next, node: entry.id)
                    guard let replies = more.node?.comments else { throw unavailable }
                    messages += replies.nodes
                    cursor = replies.pageInfo.next
                } catch {
                    try Task.checkCancellation()
                    incomplete = true
                    break
                }
            }
            result.append(entry.model(messages))
        }
        let last = reviews.filter {
            $0.author?.login == viewer && $0.submittedAt != nil && $0.state != "DISMISSED" && $0.commit != nil
        }
        .max { ($0.submittedAt ?? $0.createdAt) < ($1.submittedAt ?? $1.createdAt) }?.commit?.oid
        let activity =
            comments.map { $0.model("COMMENTED") } + reviews.filter { $0.submittedAt != nil }.map { $0.model("REVIEW") }
        return Discussion(
            comments: activity.sorted { $0.date < $1.date }, threads: result, lastReviewSHA: last,
            head: first.headRefOid, incomplete: incomplete)
    }
}
