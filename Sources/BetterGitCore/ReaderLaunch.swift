import Foundation

package struct ReaderLaunch: Sendable {
    package enum Target: Sendable {
        case project
        case pulls([PullRequest])
        case commits([Commit])
        case pullCommit(PullRequest, Commit)
        case file(path: String, ref: String)
        case worktree(Worktree)
    }

    package let repo: Repository
    package let target: Target
}
