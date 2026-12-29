import BetterGitCore
import Foundation

protocol Backend: Sendable {
    func discover(in folder: URL) async -> [Repository]
    func add(_ url: URL) async throws -> Repository
    func branches(_ repo: Repository) async throws -> [Branch]
    func worktrees(_ repo: Repository) async throws -> [Worktree]
    func commits(_ repo: Repository, ref: String, skip: Int, limit: Int, search: String) async throws -> [Commit]
    func paths(_ repo: Repository, ref: String) async throws -> [String]
    func file(_ repo: Repository, ref: String, path: String) async throws -> Document
    func file(_ set: ChangeSet, _ change: Change, side: Side) async throws -> Document
    func preview(_ repo: Repository, ref: String, path: String) async throws -> PreviewFile
    func preview(_ set: ChangeSet, _ change: Change, side: Side) async throws -> PreviewFile
    func cachedPulls(_ repo: Repository) async -> [PullRequest]
    func pulls(_ repo: Repository, page: Int, openOnly: Bool) async throws -> [PullRequest]
    func pull(_ repo: Repository, number: Int) async throws -> PullRequest
    func cachedDiscussion(_ pr: PullRequest) async -> Discussion?
    func discussion(_ pr: PullRequest) async throws -> Discussion
    func reviewedSHA(_ pr: PullRequest) async -> String?
    func markReviewed(_ pr: PullRequest) async
    func changes(_ repo: Repository, _ comparison: Comparison) async throws -> ChangeSet
    func diff(_ set: ChangeSet, _ change: Change, context: Int) async throws -> Document
    func semantics(_ set: ChangeSet, _ change: Change) async throws -> SemanticReport?
    func avatar(for login: String, url: String?) async -> Data?
    func cachedInsight(_ request: InsightRequest) async -> Insight?
    func insight(_ request: InsightRequest, refresh: Bool) async throws -> Insight
    func logo(in repo: Repository) async -> ProjectLogo?
    func image(at url: URL) async throws -> Data
    func usage(of tree: Worktree) async throws -> StorageUsage
    func snapshot(_ repo: Repository, sha: String) async throws -> Int64
}

extension Reader: Backend {
    nonisolated func semantics(_ set: ChangeSet, _ change: Change) async throws -> SemanticReport? {
        try await SemanticDiff.analyze(change, in: set)
    }
    nonisolated func logo(in repo: Repository) async -> ProjectLogo? { await ProjectLogos.detected(in: repo) }
    nonisolated func image(at url: URL) async throws -> Data { try await ProjectLogos.custom(from: url) }
    nonisolated func usage(of tree: Worktree) async throws -> StorageUsage { try await ProjectStorage.measure(tree) }
    nonisolated func snapshot(_ repo: Repository, sha: String) async throws -> Int64 {
        try await ProjectStorage.snapshot(in: repo, sha: sha)
    }
}

// Passes every request on and tells whether GitHub could be reached by the ones that go there.
struct Tracked: Backend {
    let base: any Backend
    let reach: Reach

    func discover(in folder: URL) async -> [Repository] { await base.discover(in: folder) }
    func add(_ url: URL) async throws -> Repository { try await base.add(url) }
    func branches(_ repo: Repository) async throws -> [Branch] { try await base.branches(repo) }
    func worktrees(_ repo: Repository) async throws -> [Worktree] { try await base.worktrees(repo) }
    func commits(_ repo: Repository, ref: String, skip: Int, limit: Int, search: String) async throws -> [Commit] {
        try await base.commits(repo, ref: ref, skip: skip, limit: limit, search: search)
    }
    func paths(_ repo: Repository, ref: String) async throws -> [String] { try await base.paths(repo, ref: ref) }
    func file(_ repo: Repository, ref: String, path: String) async throws -> Document {
        try await base.file(repo, ref: ref, path: path)
    }
    func file(_ set: ChangeSet, _ change: Change, side: Side) async throws -> Document {
        try await base.file(set, change, side: side)
    }
    func preview(_ repo: Repository, ref: String, path: String) async throws -> PreviewFile {
        try await base.preview(repo, ref: ref, path: path)
    }
    func preview(_ set: ChangeSet, _ change: Change, side: Side) async throws -> PreviewFile {
        try await base.preview(set, change, side: side)
    }
    func cachedPulls(_ repo: Repository) async -> [PullRequest] { await base.cachedPulls(repo) }
    func pulls(_ repo: Repository, page: Int, openOnly: Bool) async throws -> [PullRequest] {
        // A project that is not on GitHub has no pull requests to ask for.
        guard repo.slug != nil else { return try await base.pulls(repo, page: page, openOnly: openOnly) }
        return try await remote { try await base.pulls(repo, page: page, openOnly: openOnly) }
    }
    func pull(_ repo: Repository, number: Int) async throws -> PullRequest {
        try await local { try await base.pull(repo, number: number) }
    }
    func cachedDiscussion(_ pr: PullRequest) async -> Discussion? { await base.cachedDiscussion(pr) }
    func discussion(_ pr: PullRequest) async throws -> Discussion { try await remote { try await base.discussion(pr) } }
    func reviewedSHA(_ pr: PullRequest) async -> String? { await base.reviewedSHA(pr) }
    func markReviewed(_ pr: PullRequest) async { await base.markReviewed(pr) }
    func changes(_ repo: Repository, _ comparison: Comparison) async throws -> ChangeSet {
        try await local { try await base.changes(repo, comparison) }
    }
    func diff(_ set: ChangeSet, _ change: Change, context: Int) async throws -> Document {
        try await base.diff(set, change, context: context)
    }
    func semantics(_ set: ChangeSet, _ change: Change) async throws -> SemanticReport? {
        try await base.semantics(set, change)
    }
    func avatar(for login: String, url: String?) async -> Data? { await base.avatar(for: login, url: url) }
    func cachedInsight(_ request: InsightRequest) async -> Insight? { await base.cachedInsight(request) }
    func insight(_ request: InsightRequest, refresh: Bool) async throws -> Insight {
        try await base.insight(request, refresh: refresh)
    }
    func logo(in repo: Repository) async -> ProjectLogo? { await base.logo(in: repo) }
    func image(at url: URL) async throws -> Data { try await base.image(at: url) }
    func usage(of tree: Worktree) async throws -> StorageUsage { try await base.usage(of: tree) }
    func snapshot(_ repo: Repository, sha: String) async throws -> Int64 { try await base.snapshot(repo, sha: sha) }

    // Answered by GitHub: however the request ends, it tells whether GitHub was reached.
    private func remote<Value: Sendable>(_ request: () async throws -> Value) async throws -> Value {
        do {
            let value = try await request()
            await reach.report(isReached: true)
            return value
        } catch {
            if !Task.isCancelled, !(error is CancellationError) {
                await reach.report(isReached: !Trouble(error.localizedDescription).isOffline)
            }
            throw error
        }
    }

    // Answered by this Mac, which goes to GitHub only for what it lacks: the request tells when that did not get
    // through.
    private func local<Value: Sendable>(_ request: () async throws -> Value) async throws -> Value {
        do {
            return try await request()
        } catch {
            if Trouble(error.localizedDescription).isOffline { await reach.report(isReached: false) }
            throw error
        }
    }
}
