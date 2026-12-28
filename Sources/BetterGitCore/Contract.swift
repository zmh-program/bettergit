import Foundation

package enum Category: String, CaseIterable, Codable, Sendable {
    case tests, migrations, generated, lockfiles, docs
}

extension Category {
    package static func matching(_ path: String) -> Set<Category> {
        let original = path.split(separator: "/")
        let parts = original.map { $0.lowercased() }
        let name = parts.last ?? ""
        let folders = Set(parts.dropLast())
        var result = Set<Category>()
        if !folders.isDisjoint(with: [
            "test", "tests", "__tests__", "spec", "e2e", "testdata", "fixtures", "__snapshots__",
            "androidtest", "testfixtures", "__fixtures__", "__mocks__",
        ]) || original.dropLast().contains(where: { $0.hasSuffix("Tests") })
            || [".test.", ".spec.", "_test.", "_spec."].contains(where: name.contains)
            || ["Tests.swift", "Test.swift", "Test.java", "Test.kt"].contains(where: {
                original.last?.hasSuffix($0) == true
            }) || name.hasPrefix("test_")
        {
            result.insert(.tests)
        }
        if !folders.isDisjoint(with: ["migration", "migrations", "alembic", "drizzle"])
            || name.hasSuffix(".migration.sql")
        {
            result.insert(.migrations)
        }
        if !folders.isDisjoint(with: ["generated", "__generated__", "dist", "build", "vendor", "node_modules"])
            || [".min.", ".generated.", ".g.", ".pb.", ".gen."].contains(where: name.contains) || name.hasSuffix(".map")
        {
            result.insert(.generated)
        }
        if name.hasSuffix(".lock")
            || [
                "pnpm-lock.yaml", "package-lock.json", "npm-shrinkwrap.json", "bun.lockb", "package.resolved", "go.sum",
                "go.work.sum", "gradle.lockfile", "packages.lock.json", ".terraform.lock.hcl",
            ].contains(name)
        {
            result.insert(.lockfiles)
        }
        if !folders.isDisjoint(with: ["doc", "docs", "documentation"])
            || [".md", ".mdx", ".rst", ".adoc"].contains(where: name.hasSuffix)
            || ["readme", "license", "changelog"].contains(name)
        {
            result.insert(.docs)
        }
        return result
    }
}

package struct Repository: Codable, Hashable, Identifiable, Sendable {
    package let path: String
    package let slug: String?
    package var id: String { path }
    package var name: String { URL(fileURLWithPath: path).lastPathComponent }
}
package struct Worktree: Codable, Hashable, Identifiable, Sendable {
    package let path, branch, sha: String
    package var id: String { path }
}
package struct Branch: Codable, Hashable, Identifiable, Sendable {
    package let name, sha: String
    package let current, remote: Bool
    package var id: String { name }
}
package struct Commit: Identifiable, Hashable, Codable, Sendable {
    package let sha, subject, author, body: String
    package let date: Date
    package var id: String { sha }
}
package struct PullRequest: Identifiable, Hashable, Codable, Sendable {
    package let slug: String
    package let number: Int
    package let title, author, state, body: String
    package let draft: Bool
    package let updated: Date
    package let base, head, baseBranch, headBranch: String
    package let additions, deletions, changedFiles, commentCount: Int
    package var avatarURL: String? = nil
    package var id: String { "\(slug)#\(number)" }
    package var url: URL? { URL(string: "https://github.com/\(slug)/pull/\(number)") }
}
package struct Comment: Identifiable, Hashable, Codable, Sendable {
    package let id, author, body, kind: String
    package let date: Date
    package let url: String
    package var avatarURL: String? = nil
}
package enum Side: String, Codable, Sendable { case left, right }
package struct ReviewThread: Identifiable, Hashable, Codable, Sendable {
    package let id, path: String
    package let side: Side
    package let line, startLine, originalLine: Int?
    package let outdated, resolved: Bool
    package let hunk: String
    package let comments: [Comment]
}
package struct Discussion: Codable, Sendable {
    package let comments: [Comment]
    package let threads: [ReviewThread]
    package let lastReviewSHA: String?
    package let head: String
    package let incomplete: Bool
}
package enum Comparison: Hashable, Sendable {
    case commit(String)
    case revisions(base: String, head: String, mergeBase: Bool)
    case workingTree(String)
    case pull(PullRequest, since: String? = nil)
}
package enum ChangeKind: String, Codable, Sendable {
    case added, deleted, modified, renamed, copied, untracked, conflicted, typeChanged
}
package struct Change: Identifiable, Hashable, Codable, Sendable {
    package let path: String
    package let oldPath: String?
    package let kind: ChangeKind
    package let additions, deletions: Int
    package let binary: Bool
    package var blobPair: String? = nil
    package var id: String { path }
    package var categories: Set<Category> { Category.matching(path) }
}
package struct Stats: Equatable, Sendable {
    package var files = 0, additions = 0, deletions = 0
    package var net: Int { additions - deletions }
    package init(_ changes: [Change], excluding: Set<Category> = []) {
        for change in changes where excluding.isEmpty || change.categories.isDisjoint(with: excluding) {
            files += 1
            additions += change.additions
            deletions += change.deletions
        }
    }
}
package struct ChangeSet: Codable, Sendable {
    package let base, head: String
    package let changes: [Change]
    package let warning: String?
    let directory: String
    let working: Bool
}
package struct Document: Sendable {
    package let text: String
    package let binary, truncated: Bool
}
