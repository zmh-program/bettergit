import BetterGitCore
import Foundation

extension Browser {
    struct LaunchFailure: LocalizedError {
        let errorDescription: String?
    }

    // Opens what another program asked for. The project is a visitor and the chosen projects stay as they are.
    func openFromCLI(_ request: ReaderLaunch) async throws {
        let repo = request.repo
        library.visit(repo)
        (showsProjects, showsPalette, showsHelp) = (false, false, false)
        let subjects: [Subject] =
            switch request.target {
            case .project: []
            case .pulls(let pulls): pulls.map { Subject(repo: repo, kind: .pull($0, .all)) }
            case .commits(let commits): commits.map { Subject(repo: repo, kind: .commit($0)) }
            case .pullCommit(let pull, let commit): [Subject(repo: repo, kind: .pull(pull, .commit(commit)))]
            case .file(let path, let ref): [Subject(repo: repo, kind: .file(path, ref: ref))]
            case .worktree(let tree): [Subject(repo: repo, kind: .worktree(tree, base: nil))]
            }
        guard !subjects.isEmpty else { return go(.project(repo)) }
        var revision: String?
        if case .commits(let asked) = request.target {
            let history = await history(holding: asked, in: repo)
            try Task.checkCancellation()
            if let history {
                commits.update(history.listed, for: CommitKey(repo: repo, ref: history.ref, search: ""))
                revision = history.ref
            }
        }
        jump(to: subjects, at: revision)
        let asked = reading
        await reader.settle()
        guard reading == asked else { throw CancellationError() }
        if let failure = reader.result?.failure { throw LaunchFailure(errorDescription: failure) }
        if case .failed(let failure)? = book?.chapters.first?.phase { throw LaunchFailure(errorDescription: failure) }
    }

    // Commits are named without saying which history they are in, and only a history that holds them shows their
    // rows and tells whether they are neighbours, to be read as one change. The history in view stays when it holds
    // them. Otherwise the list turns to one that does: the checkout, or the history that ends at one of the commits.
    private func history(holding asked: [Commit], in repo: Repository) async -> (ref: String, listed: [Commit])? {
        var best: (ref: String, listed: [Commit], held: Int)?
        var tried: Set<String> = []
        for ref in [ref(for: repo), "HEAD"] + asked.map(\.sha) where tried.insert(ref).inserted {
            let listed = try? await library.backend.commits(repo, ref: ref, skip: 0, limit: 100, search: "")
            guard let listed, !Task.isCancelled else { continue }
            let known = Set(listed.map(\.sha))
            let held = asked.count { known.contains($0.sha) }
            if held > best?.held ?? -1 { best = (ref, listed, held) }
            if held == asked.count { break }
        }
        return best.map { ($0.ref, $0.listed) }
    }
}
