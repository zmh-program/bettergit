import Foundation

extension Reader {
    func readRevision<T: Sendable>(_ repo: Repository, ref: String, read: (String) async throws -> T) async throws -> T
    {
        do { return try await read(repo.path) } catch {
            try Task.checkCancellation()
            var revisions = ref.components(separatedBy: "..")
            if revisions.count == 2, let start = LocalGit.inclusiveStart(revisions[0]) { revisions[0] = start }
            guard revisions.allSatisfy({ $0.count == 40 && $0.allSatisfy(\.isHexDigit) }),
                let slug = repo.slug, let id: UUID = store.get("keep/objects/\(slug)/\(repo.path)")
            else { throw error }
            return try await read(store.root.appendingPathComponent(id.uuidString).path)
        }
    }

    func pullObjects(_ repo: Repository, _ pr: PullRequest, _ since: String?) async throws -> (String, String, String) {
        let base = since ?? pr.base
        guard repo.slug == pr.slug, Projects.slug("https://github.com/" + pr.slug) == pr.slug,
            [base, pr.head].allSatisfy({ $0.count == 40 && $0.allSatisfy(\.isHexDigit) })
        else { throw GitHub.unavailable }
        if since == nil {
            if let common = try? await Command.git(repo.path, ["merge-base", base, pr.head]).value {
                return (repo.path, common, pr.head)
            }
        } else if let pair = try? await LocalGit.revisions(repo.path, base, pr.head, merge: false) {
            return (repo.path, pair.0, pair.1)
        }
        try Task.checkCancellation()
        let dir = try await isolatedDirectory(repo, pr.slug)
        if let pair = try? await LocalGit.revisions(dir, base, pr.head, merge: since == nil) {
            return (dir, pair.0, pair.1)
        }
        try Task.checkCancellation()
        try Connectivity.check()
        var missing = [String]()
        for sha in [base, pr.head] {
            if (try? await LocalGit.sha(dir, sha)) == nil {
                missing.append(sha)
            } else {
                _ = try await Command.git(dir, ["update-ref", "refs/bettergit/\(sha)", sha])
            }
        }
        if missing.isEmpty {
            throw ReaderError("The histories do not share a local ancestor. This clone may be shallow.")
        }
        try Task.checkCancellation()
        do {
            try await fetchObjects(dir, slug: pr.slug, refs: missing)
        } catch {
            try Task.checkCancellation()
            guard case ReaderError.network(.unavailable) = error, missing.contains(pr.head) else {
                throw error
            }
            try await fetchObjects(
                dir, slug: pr.slug, refs: missing.map { $0 == pr.head ? "refs/pull/\(pr.number)/head" : $0 })
        }
        let pair = try await LocalGit.revisions(dir, base, pr.head, merge: since == nil)
        return (dir, pair.0, pair.1)
    }

    private func isolatedDirectory(_ repo: Repository, _ slug: String) async throws -> String {
        let key = "keep/objects/\(slug)/\(repo.path)"
        let identifier: UUID
        if let saved: UUID = store.get(key) {
            identifier = saved
        } else {
            identifier = UUID()
            guard store.put(key, identifier) else { throw ReaderError("Unable to create the Git cache.") }
        }
        let fm = FileManager.default
        let final = store.root.appendingPathComponent(identifier.uuidString)
        if fm.fileExists(atPath: final.appendingPathComponent("HEAD").path) { return final.path }
        let staging = store.root.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        let objects = try await Command.git(
            repo.path, ["rev-parse", "--path-format=absolute", "--git-path", "objects"]
        ).value
        guard objects.hasPrefix("/"), !objects.contains("\n") else {
            throw ReaderError("Unsupported local object directory.")
        }
        _ = try await Command.git(store.root.path, ["init", "--bare", "--template=", staging.path])
        try (objects + "\n").write(
            to: staging.appendingPathComponent("objects/info/alternates"), atomically: true, encoding: .utf8)
        if let tip = try? await LocalGit.sha(repo.path, "refs/remotes/origin/HEAD") {
            _ = try await Command.git(staging.path, ["update-ref", "refs/bettergit/local", tip])
        }
        if !fm.fileExists(atPath: final.path) { try fm.moveItem(at: staging, to: final) }
        return final.path
    }

    private func fetchObjects(_ dir: String, slug: String, refs: [String]) async throws {
        guard let gh = Command.ghPath else {
            throw ReaderError("Sign in with GitHub CLI to retrieve missing Git objects.")
        }
        let helper = gh.replacingOccurrences(of: "'", with: "'\\''")
        let args =
            [
                "-c", "credential.helper=", "-c",
                "credential.https://github.com.helper=!'\(helper)' auth git-credential",
                "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--no-auto-maintenance",
                "--no-recurse-submodules",
                "https://github.com/\(slug).git",
            ] + refs
        _ = try await Command.git(dir, args, online: true)
    }
}
