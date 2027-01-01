import Foundation

struct Project: Codable, Hashable, Sendable, Identifiable {
    let slug: String
    var id: String { slug.lowercased() }
    var name: String { String(slug.split(separator: "/").last ?? "") }
    var owner: String { String(slug.prefix { $0 != "/" }) }
    var url: URL { URL(string: "https://github.com/\(slug)")! }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    init?(_ slug: String) {
        let parts = slug.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2,
            parts.allSatisfy({ part in
                !part.isEmpty && part.count <= 100 && part != "." && part != ".."
                    && part.utf8.allSatisfy {
                        (48...57).contains($0) || (65...90).contains($0)
                            || (97...122).contains($0) || [45, 46, 95].contains($0)
                    }
            })
        else { return nil }
        self.slug = slug
    }
}

struct PullID: Codable, Hashable, Sendable, Identifiable {
    let project: Project
    let number: Int
    var id: String { "\(project.id)#\(number)" }
    var url: URL { project.url.appending(path: "pull/\(number)") }
}

enum PullState: String, Codable, Sendable { case draft, open, merged, closed }

// Where an issue stands. It is read like a pull request that changes nothing.
enum IssueState: String, Codable, Sendable { case open, done, dropped }

// What the checks of the newest commit say together.
enum Checks: String, Codable, Sendable { case passing, failing, pending }

// Where the reviewers stand together.
enum Decision: String, Codable, Sendable { case approved, changesRequested, reviewRequired }

// What a single review came to. One that only comments has none.
enum Verdict: String, Codable, Sendable {
    case approved, changesRequested, dismissed

    init?(state: String) {
        switch state {
        case "APPROVED": self = .approved
        case "CHANGES_REQUESTED": self = .changesRequested
        case "DISMISSED": self = .dismissed
        default: return nil
        }
    }
}

// Somebody who approved a pull request or asked for changes, and did not take it back.
struct Reviewer: Codable, Hashable, Sendable, Identifiable {
    let name: String
    let avatar: URL?
    let verdict: Verdict
    var id: String { name }
}

struct Pull: Codable, Hashable, Sendable, Identifiable {
    let id: PullID
    let title: String
    let body: String
    let author: String
    let avatar: URL?
    let state: PullState
    let updated: Date
    let base: String
    let head: String
    let baseBranch: String
    let headBranch: String
    var additions: Int?
    var deletions: Int?
    var fileCount: Int?
    // Everything with text that was said: in the conversation, on the lines and with a review. Not every answer of
    // GitHub counts all of it, and a part of it would pass for the whole, so it is only set from one that does.
    var commentCount: Int?
    // Only the lists of a signed-in account carry these.
    var checks: Checks?
    var decision: Decision?
    var reviewers: [Reviewer]?
    var commitCount: Int?
    // Issues have their numbers in the same row, so a link can lead to one.
    var issue: IssueState?
    var revision: String { "\(base)...\(head)" }

    private enum CodingKeys: String, CodingKey {
        case id, title, body, author, avatar, state, updated, base, head, baseBranch, headBranch
        case additions, deletions, fileCount, checks, decision, reviewers, commitCount, issue
        // An earlier version saved a number without the reviews as commentCount.
        case commentCount = "commentTotal"
    }
}

enum PullFilter: String, CaseIterable, Codable, Sendable {
    case open, past

    func includes(_ state: PullState) -> Bool { (self == .open) == (state == .open || state == .draft) }
}

struct Repository: Codable, Hashable, Sendable, Identifiable {
    let project: Project
    var isPrivate = false
    var summary: String?
    var id: String { project.id }
}

enum FileStatus: String, Codable, Sendable { case added, removed, modified, renamed, copied, changed, unchanged }
enum LineKind: String, Codable, Sendable { case context, addition, deletion, hunk, notice }

struct DiffLine: Hashable, Sendable, Identifiable {
    let id: Int
    let kind: LineKind
    let text: String
    let old: Int?
    let new: Int?
}

struct ChangedFile: Codable, Hashable, Sendable, Identifiable {
    let path: String
    let previousPath: String?
    let sha: String
    let status: FileStatus
    let additions: Int
    let deletions: Int
    let patch: String?
    var id: String { path }
}

struct ReviewComment: Codable, Hashable, Sendable, Identifiable {
    let id: String
    let author: String
    let avatar: URL?
    let date: Date
    let body: String
    let path: String?
    let line: Int?
    let startLine: Int?
    let isLeft: Bool
    let replyTo: String?
    let outdated: Bool
    let url: URL?
    var verdict: Verdict?
    // Set on the first comment of a thread, when GitHub told whether it is settled.
    var isResolved: Bool?

    var hasText: Bool { !body.allSatisfy(\.isWhitespace) }
}

extension Sequence<ReviewComment> {
    // What counts as a comment, in the lists and on the page.
    var total: Int { count(where: \.hasText) }
}

struct AnnotatedFile: Sendable, Identifiable {
    static let fileHeader = -1
    let file: ChangedFile
    let lines: [DiffLine]
    let comments: [Int: [ReviewComment]]
    let incomplete: Bool
    var id: String { file.path }
}

// What there is to read, whether it is a pull request, a commit or what came since the last visit.
struct Manuscript: Sendable {
    // Names the version of it, so a place in it is only kept for the same one.
    let revision: String
    let files: [AnnotatedFile]
    let discussion: [ReviewComment]
    let warnings: [String]
}

struct Review: Sendable {
    let pull: Pull
    let content: Manuscript
    // The files that were marked as viewed on GitHub.
    var viewed: Set<String> = []
    var files: [AnnotatedFile] { content.files }
    var discussion: [ReviewComment] { content.discussion }
    var warnings: [String] { content.warnings }
}

struct SourceFile: Sendable {
    let path: String
    let lines: [String]
}

enum ReaderError: Error, LocalizedError, Equatable {
    case message(String)
    case offline
    case cancelled
    case changed
    // It is not there, or not for this account. GitHub does not tell which.
    case missing
    // It is there, and this sign-in may not read it.
    case denied
    // GitHub does not accept the token any more.
    case rejected

    var errorDescription: String? {
        switch self {
        case .message(let value): value
        case .offline: "Offline"
        case .cancelled: "Cancelled"
        case .changed: "This pull request changed while loading. Refresh to read the latest revision."
        case .missing: "Not found. Check the link or your access to this repository."
        case .denied: "GitHub denied access. Check repository permissions."
        case .rejected: "GitHub no longer accepts this token. Create a new one to continue."
        }
    }
}
