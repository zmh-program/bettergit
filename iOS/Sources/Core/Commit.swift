import Foundation

struct Commit: Codable, Hashable, Sendable, Identifiable {
    let project: Project
    let sha: String
    let message: String
    // Who wrote it on GitHub. An address that GitHub doesn't know leads to nobody, and only the name is left.
    var author: String?
    let name: String
    var avatar: URL?
    let date: Date
    var parents: [String] = []
    var additions, deletions: Int?
    var fileCount: Int?
    var checks: Checks?
    // The pull request it came in with.
    var number: Int?

    var id: String { sha }
    var short: String { String(sha.prefix(7)) }
    var url: URL { project.url.appending(path: "commit/\(sha)") }
    var isMerge: Bool { parents.count > 1 }

    // With what only another source told.
    func completed(by other: Commit?) -> Commit {
        guard let other else { return self }
        var commit = self
        (commit.checks, commit.number) = (checks ?? other.checks, number ?? other.number)
        (commit.additions, commit.deletions) = (additions ?? other.additions, deletions ?? other.deletions)
        commit.fileCount = fileCount ?? other.fileCount
        return commit
    }

    // GitHub names a merge after its branch, and what it is about comes below.
    private var parts: (title: String, details: String, number: Int?) {
        func split(_ text: some StringProtocol) -> (String, String) {
            let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            return (
                lines.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "",
                lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            )
        }
        let (first, rest) = split(message.replacing("\r\n", with: "\n"))
        if let match = first.wholeMatch(of: /Merge pull request #(\d+) from \S+/), !rest.isEmpty {
            let (title, details) = split(rest)
            return (title, details, Int(match.1))
        }
        guard let match = first.wholeMatch(of: /(.+?) ?\(#(\d+)\)/) else { return (first, rest, nil) }
        return (String(match.1), rest, Int(match.2))
    }

    var title: String { parts.title.isEmpty ? short : parts.title }
    var details: String { parts.details }
    var pull: PullID? { (number ?? parts.number).map { PullID(project: project, number: $0) } }
}

extension String {
    // A commit message is broken by hand where a terminal ends, which fits no phone. Its paragraphs are joined again.
    // Lists, quotes, code and the lines that tools write at the end stay as they are.
    var unwrapped: String {
        var (lines, isCode) = ([String](), false)
        for line in split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let isFence = line.hasPrefix("```")
            let isOwn =
                isCode || isFence || line.allSatisfy(\.isWhitespace)
                || line.prefixMatch(of: /(\s*([-*+•] |\d+[.)] )|[>#|]| {4,}|\t|[A-Z][\w-]+: )/) != nil
            if isFence { isCode.toggle() }
            // A line that ends early was meant to.
            if !isOwn, let last = lines.last, last.count >= 50, !last.hasPrefix("```") {
                lines[lines.count - 1] = last + " " + line.trimmingCharacters(in: .whitespaces)
            } else {
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }
}

// The commits of a branch, or of one file on it, the newest first.
struct Log: Codable, Sendable {
    var commits: [Commit]
    // Where the next page begins, if there is one.
    var next: String?
    // What the main branch is called, if the answer told it.
    var branch: String?
}

// What one commit changed, or a row of them together. Neither ever changes afterwards.
struct Change: Codable, Sendable {
    enum Standing: String, Codable, Sendable { case ahead, behind, diverged, identical }

    // The newest first.
    let commits: [Commit]
    // How many there are, as GitHub lists only some of a long row.
    var count: Int
    let files: Batch<ChangedFile>
    // How the end stands to the beginning. A single commit has none.
    var standing: Standing?
}

// Every file of a repository at one commit, in one list.
struct Tree: Codable, Sendable {
    struct File: Hashable, Sendable {
        let path: String
        let sha: String
        // Another repository that is linked here has none.
        let size: Int?

        var name: String { String(path[(path.lastIndex(of: "/").map(path.index(after:)) ?? path.startIndex)...]) }
        var folder: String { path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }
    }

    // The commit it belongs to.
    let sha: String
    let files: [File]
    // GitHub leaves out the rest of a very large one.
    let isCut: Bool
    var fetched = Date()

    init(sha: String, files: [File], isCut: Bool = false) { (self.sha, self.files, self.isCut) = (sha, files, isCut) }

    private enum CodingKeys: String, CodingKey { case sha, paths, shas, sizes, isCut, fetched }

    // Kept in columns, which takes a third of the room and of the time to read it again.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sha = try values.decode(String.self, forKey: .sha)
        isCut = try values.decode(Bool.self, forKey: .isCut)
        fetched = try values.decode(Date.self, forKey: .fetched)
        let paths = try values.decode([String].self, forKey: .paths)
        let shas = try values.decode([String].self, forKey: .shas)
        let sizes = try values.decode([Int].self, forKey: .sizes)
        guard paths.count == shas.count, paths.count == sizes.count else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Columns of different lengths"))
        }
        files = paths.indices.map { File(path: paths[$0], sha: shas[$0], size: sizes[$0] < 0 ? nil : sizes[$0]) }
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sha, forKey: .sha)
        try values.encode(isCut, forKey: .isCut)
        try values.encode(fetched, forKey: .fetched)
        try values.encode(files.map(\.path), forKey: .paths)
        try values.encode(files.map(\.sha), forKey: .shas)
        try values.encode(files.map { $0.size ?? -1 }, forKey: .sizes)
    }
}

struct Person: Codable, Hashable, Sendable, Identifiable {
    let login: String
    var name: String?
    var avatar: URL?
    var bio, company, location: String?
    var followers, repositories: Int?
    var isOrganization = false

    var id: String { login.lowercased() }
    var url: URL { Self.url(login) }

    // An app that acts by itself has a page of another kind.
    static func isBot(_ login: String) -> Bool { login.hasSuffix("[bot]") }
    // Who deleted their account goes on under this name.
    static func isKnown(_ login: String) -> Bool { !login.isEmpty && login != "ghost" }

    static func url(_ login: String) -> URL {
        let path = isBot(login) ? "apps/\(login.dropLast(5))" : login
        return URL(string: "https://github.com")!.appending(path: path)
    }
}

// What somebody is busy with.
struct Work: Codable, Sendable {
    var authored: [Pull] = []
    var reviewed: [Pull] = []
    var repositories: [Repository] = []
}

// Who changed some lines of a file last.
struct Blame: Codable, Hashable, Sendable {
    let first, last: Int
    let commit: Commit
}

// One thing that is checked for a commit.
struct Check: Codable, Hashable, Sendable, Identifiable {
    enum Result: String, Codable, Sendable { case failed, running, passed, skipped }

    let id: String
    let name: String
    // What it is a part of.
    var group: String?
    let result: Result
    var note: String?
    var url: URL?
    var seconds: Int?
}

// A file in which some code was found, with the lines around it.
struct Finding: Codable, Hashable, Sendable, Identifiable {
    let path: String
    let sha: String
    var excerpts: [String] = []
    var id: String { path }
}
