import Foundation

struct Project: Codable, Hashable, Sendable, Identifiable {
    let slug: String
    var id: String { slug.lowercased() }
    var name: String { String(slug.split(separator: "/").last ?? "") }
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
    let additions: Int?
    let deletions: Int?
    let fileCount: Int?
    let commentCount: Int?
    var revision: String { "\(base)...\(head)" }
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
}

struct AnnotatedFile: Sendable, Identifiable {
    static let fileHeader = -1
    let file: ChangedFile
    let lines: [DiffLine]
    let comments: [Int: [ReviewComment]]
    let incomplete: Bool
    var id: String { file.path }
}

struct Review: Sendable {
    let pull: Pull
    let files: [AnnotatedFile]
    let discussion: [ReviewComment]
    let warnings: [String]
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

    var errorDescription: String? {
        switch self {
        case .message(let value): value
        case .offline: "Offline"
        case .cancelled: "Cancelled"
        case .changed: "This pull request changed while loading. Refresh to read the latest revision."
        }
    }
}
