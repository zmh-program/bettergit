import BetterGitCore
import Foundation

struct Subject: Hashable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable {
        case pull(PullRequest, Scope)
        case commit(Commit)
        case span([Commit])
        case branch(String, base: String)
        case worktree(Worktree, base: String?)
        case file(String, ref: String)
        // A file as it is saved in a worktree, which no revision may hold yet.
        case saved(String, in: Worktree)
    }

    // Commits are listed oldest first, the order they are read in.
    enum Scope: Hashable, Sendable {
        case all
        case since(String)
        case commit(Commit)
        case span([Commit])
    }

    let repo: Repository
    let kind: Kind

    // The row this occupies in a list. Every scope and revision of a pull request shares one row, and so do a
    // worktree and the files saved in it.
    var item: String {
        switch kind {
        case .pull(let pr, _): "pull:\(pr.id)"
        case .commit(let commit): "commit:\(repo.path):\(commit.sha)"
        case .span(let commits): "span:\(repo.path):\(Self.range(commits))"
        case .branch(let name, _): "branch:\(repo.path):\(name)"
        case .worktree(let tree, _), .saved(_, let tree): "worktree:\(tree.path)"
        case .file(let path, _): "file:\(repo.path):\(path)"
        }
    }

    var id: String {
        switch kind {
        case .pull(_, .since(let sha)): "\(item)@since:\(sha)"
        case .pull(_, .commit(let commit)): "\(item)@\(commit.sha)"
        case .pull(_, .span(let commits)): "\(item)@\(Self.range(commits))"
        case .saved(let path, _): "\(item)@file:\(path)"
        default: item
        }
    }

    var comparison: Comparison? {
        switch kind {
        case .pull(let pr, .all): .pull(pr)
        case .pull(let pr, .since(let sha)): .pull(pr, since: sha)
        case .pull(_, .commit(let commit)), .commit(let commit): .commit(commit.sha)
        case .pull(_, .span(let commits)), .span(let commits):
            commits.first.flatMap { first in
                commits.last.map { .revisions(base: "\(first.sha)^", head: $0.sha, mergeBase: false) }
            }
        case .branch(let name, let base): .revisions(base: base, head: name, mergeBase: true)
        case .worktree(let tree, let base?): .revisions(base: base, head: tree.sha, mergeBase: true)
        case .worktree(let tree, nil): .workingTree(tree.path)
        case .file, .saved: nil
        }
    }

    // The path of a file that is read by itself.
    var file: String? {
        switch kind {
        case .file(let path, _), .saved(let path, _): path
        default: nil
        }
    }

    // The worktree that is read as it is saved. It changes while it is read, and HEAD does not know of that.
    var checkout: Worktree? {
        switch kind {
        case .worktree(let tree, nil), .saved(_, let tree): tree
        default: nil
        }
    }

    // Commits and pull request heads are addressed by hash, so a loaded comparison never goes stale.
    var isImmutable: Bool {
        switch kind {
        case .pull, .commit, .span: true
        case .worktree(_, let base): base != nil
        case .branch, .file, .saved: false
        }
    }

    var pull: PullRequest? { if case .pull(let pr, _) = kind { pr } else { nil } }

    var scope: Scope? { if case .pull(_, let scope) = kind { scope } else { nil } }

    var commits: [Commit] {
        switch kind {
        case .commit(let commit), .pull(_, .commit(let commit)): [commit]
        case .span(let commits), .pull(_, .span(let commits)): commits
        default: []
        }
    }

    // Where the files around what is read can be found.
    var revision: String? {
        switch kind {
        case .pull(_, .commit(let commit)), .commit(let commit): commit.sha
        case .pull(_, .span(let commits)), .span(let commits): commits.last?.sha
        case .pull(let pr, _): pr.head
        case .branch(let name, _): name
        case .worktree(let tree, _), .saved(_, let tree): tree.sha
        case .file(_, let ref): ref
        }
    }

    var whole: Subject {
        guard case .pull(let pr, let scope) = kind, scope != .all else { return self }
        return Subject(repo: repo, kind: .pull(pr, .all))
    }

    var title: String {
        switch kind {
        case .pull(_, .commit(let commit)), .commit(let commit): commit.subject
        case .pull(_, .span(let commits)), .span(let commits): Self.count(commits.count, "commit")
        case .pull(let pr, _): pr.title
        case .branch(let name, _): name
        case .worktree(let tree, _): tree.title
        case .file(let path, _), .saved(let path, _): path
        }
    }

    var webURL: URL? {
        let root = repo.slug.map { "https://github.com/\($0)" }
        switch kind {
        case .pull(let pr, .commit(let commit)): return pr.url?.appending(path: "commits/\(commit.sha)")
        case .pull(let pr, _): return pr.url
        case .commit(let commit): return root.flatMap { URL(string: "\($0)/commit/\(commit.sha)") }
        case .span(let commits):
            guard let root, let first = commits.first, let last = commits.last else { return nil }
            return URL(string: "\(root)/compare/\(first.sha)%5E...\(last.sha)")
        case .branch, .worktree, .file, .saved: return nil
        }
    }

    static func count(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number.formatted()) \(noun)s"
    }

    private static func range(_ commits: [Commit]) -> String {
        "\(commits.first?.sha ?? "")..\(commits.last?.sha ?? "")+\(commits.count)"
    }
}

// What the reader shows: one subject, or several read one after another.
struct Reading: Hashable, Sendable {
    let subjects: [Subject]

    init(_ subjects: [Subject]) { self.subjects = subjects }

    var single: Subject? { subjects.count == 1 ? subjects[0] : nil }
    var isStack: Bool { subjects.count > 1 }

    // Stays the same while the chosen items move between scopes and revisions.
    var item: String {
        var items: [String] = []
        for subject in subjects where items.last != subject.item { items.append(subject.item) }
        return items.joined(separator: "|")
    }

    // The pull request every part belongs to.
    var pull: PullRequest? {
        guard let first = subjects.first?.pull, subjects.allSatisfy({ $0.item == subjects[0].item }) else { return nil }
        return first
    }

    var repo: Repository? {
        guard let first = subjects.first?.repo, subjects.allSatisfy({ $0.repo == first }) else { return nil }
        return first
    }
}

// How a single pull request is read.
enum Lens: Hashable, Sendable {
    case all
    case since(String)
    case commits([Commit])
}

extension Worktree {
    var isDetached: Bool { branch == "Detached" }

    var title: String {
        let parts = path.split(separator: "/").suffix(2)
        return isDetached ? parts.joined(separator: "/") : branch
    }
}

extension Repository {
    func location(of path: String, in subject: Subject) -> URL {
        let root =
            switch subject.kind {
            case .worktree(let tree, _), .saved(_, let tree): tree.path
            default: self.path
            }
        return URL(fileURLWithPath: root).appendingPathComponent(path)
    }
}
