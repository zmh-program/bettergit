import Foundation

enum Projects {
    static func slug(_ remote: String) -> String? {
        let prefixes = ["git@github.com:", "ssh://git@github.com/", "https://github.com/", "git://github.com/"]
        var source = remote
        if let url = URLComponents(string: remote), url.host?.lowercased() == "github.com", url.scheme == "https" {
            source = "https://github.com" + url.path
        }
        guard let prefix = prefixes.first(where: { source.lowercased().hasPrefix($0) }) else { return nil }
        var slug = String(source.dropFirst(prefix.count))
        if slug.hasSuffix("/") { slug.removeLast() }
        if slug.hasSuffix(".git") { slug.removeLast(4) }
        guard slug.split(separator: "/", omittingEmptySubsequences: false).count == 2,
            slug.split(separator: "/").allSatisfy({ part in
                part != "." && part != ".."
                    && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._".contains($0)) }
            })
        else { return nil }
        return slug
    }

    static func project(_ url: URL) async throws -> Repository {
        let directory = url.resolvingSymlinksInPath().path
        let paths = try await Command.git(
            directory, ["rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel"]
        ).value.components(separatedBy: "\n")
        guard paths.count == 2 else { throw ReaderError("Select a local Git working tree.") }
        let common = URL(fileURLWithPath: paths[0])
        let root = common.lastPathComponent == ".git" ? common.deletingLastPathComponent().path : paths[1]
        let remote = try? await Command.git(root, ["remote", "get-url", "origin"]).value
        try Task.checkCancellation()
        return Repository(path: root, slug: remote.flatMap(slug))
    }

    struct Record: Codable, Sendable {
        let repo: Repository
        let config: Date
        let git: Date
        let global: Date?
        static func timestamp(_ url: URL) -> Date? {
            try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }
        static func record(_ url: URL, _ repo: Repository) -> Record? {
            let folder = URL(fileURLWithPath: repo.path)
            guard let config = timestamp(folder.appendingPathComponent(".git/config")),
                let git = timestamp(url.appendingPathComponent(".git"))
            else { return nil }
            let global = timestamp(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gitconfig"))
            return Record(repo: repo, config: config, git: git, global: global)
        }
        func matches(_ current: Record?) -> Bool {
            config == current?.config && git == current?.git && global == current?.global
        }
    }
    @concurrent static func scan(_ folder: URL, manual: [String], cached: [String: Record]) async -> (
        [Repository], [String: Record]
    ) {
        var urls = Set(manual.map { URL(fileURLWithPath: $0) })
        let fm = FileManager.default
        func visit(_ folder: URL, depth: Int) {
            if fm.fileExists(atPath: folder.appendingPathComponent(".git").path) {
                urls.insert(folder)
                return
            }
            guard depth > 0, !Task.isCancelled,
                let children = try? fm.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { return }
            for url in children where !["node_modules", "vendor", "dist", "build"].contains(url.lastPathComponent) {
                guard let attrs = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                    attrs.isDirectory == true, attrs.isSymbolicLink != true
                else { continue }
                visit(url, depth: depth - 1)
            }
        }
        visit(folder, depth: 2)
        return await withTaskGroup(of: (URL, Repository?).self) { group in
            var result = [String: Repository]()
            var records = [String: Record]()
            for url in urls {
                if let hit = cached[url.path], hit.matches(Record.record(url, hit.repo)) {
                    result[hit.repo.path] = hit.repo
                    records[url.path] = hit
                } else {
                    group.addTask { (url, try? await project(url)) }
                }
            }
            for await (url, repo) in group {
                if let repo {
                    result[repo.path] = repo
                    records[url.path] = Record.record(url, repo)
                }
            }
            return (result.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, records)
        }
    }
}

extension Reader {
    package func discover(in folder: URL) async -> [Repository] {
        let root = folder.resolvingSymlinksInPath()
        let key = "discovery/" + root.path
        let (projects, records) = await Projects.scan(
            root, manual: [], cached: store.get(key) ?? store.get("projects") ?? [:])
        if !Task.isCancelled { store.put(key, records) }
        return projects
    }
    package func discover() async -> [Repository] {
        let (projects, records) = await Projects.scan(
            folder, manual: store.get("keep/manual") ?? [], cached: store.get("projects") ?? [:])
        if !Task.isCancelled { store.put("projects", records) }
        return projects
    }
    package func add(_ url: URL) async throws -> Repository {
        let project = try await Projects.project(url)
        var manual: Set<String> = store.get("keep/manual") ?? []
        manual.insert(project.path)
        guard store.put("keep/manual", manual) else { throw ReaderError("Could not save the project list.") }
        return project
    }
    package func branches(_ repo: Repository) async throws -> [Branch] {
        let raw = try await Command.git(
            repo.path,
            [
                "for-each-ref", "--sort=-committerdate", "--format=%(HEAD)%00%(refname)%00%(objectname)%00%(symref)",
                "refs/heads", "refs/remotes",
            ])
        return raw.value.components(separatedBy: "\n").compactMap { line in
            let fields = line.components(separatedBy: "\0")
            guard fields.count == 4, fields[3].isEmpty else { return nil }
            let remote = fields[1].hasPrefix("refs/remotes/")
            return Branch(
                name: String(fields[1].dropFirst(remote ? 13 : 11)), sha: fields[2], current: fields[0] == "*",
                remote: remote)
        }
    }
    package func worktrees(_ repo: Repository) async throws -> [Worktree] {
        let raw = try await Command.git(repo.path, ["worktree", "list", "--porcelain", "-z"])
        return raw.string.components(separatedBy: "\0\0").compactMap { item in
            let values = item.components(separatedBy: "\0")
            guard let first = values.first, first.hasPrefix("worktree "),
                let head = values.first(where: { $0.hasPrefix("HEAD ") })
            else { return nil }
            let branch = values.first(where: { $0.hasPrefix("branch refs/heads/") }).map { String($0.dropFirst(18)) }
            return Worktree(
                path: String(first.dropFirst(9)), branch: branch ?? "Detached", sha: String(head.dropFirst(5)))
        }
    }
    package func commits(_ repo: Repository, ref: String = "HEAD", skip: Int = 0, limit: Int = 100, search: String = "")
        async throws -> [Commit]
    {
        var args = [
            "log", "--no-show-signature", "--no-notes", "--skip=\(max(skip,0))", "-n\(max(1, min(limit,1000)))", "-z",
            "--format=%H%x00%an%x00%at%x00%s%x00%b",
        ]
        if !search.isEmpty { args += ["--fixed-strings", "-i", "--grep=\(search)"] }
        let raw: Output
        do {
            raw = try await readRevision(repo, ref: ref) { folder in
                let bounds = ref.components(separatedBy: "..")
                var revision = ref
                if bounds.count == 2, let start = LocalGit.inclusiveStart(bounds[0]) {
                    let parent = try await LocalGit.firstParent(folder, start)
                    revision = parent.map { "\($0)..\(bounds[1])" } ?? bounds[1]
                }
                return try await Command.git(folder, args + ["--end-of-options", revision, "--"])
            }
        } catch {
            try Task.checkCancellation()
            if ref == "HEAD", let branches = try? await branches(repo), branches.isEmpty { return [] }
            throw error
        }
        let a = raw.string.components(separatedBy: "\0")
        return stride(from: 0, to: a.count - 4, by: 5).map { i in
            Commit(
                sha: a[i], subject: a[i + 3], author: a[i + 1], body: a[i + 4],
                date: Date(timeIntervalSince1970: Double(a[i + 2]) ?? 0))
        }
    }
    package func paths(_ repo: Repository, ref: String = "HEAD") async throws -> [String] {
        let raw = try await readRevision(repo, ref: ref) { folder in
            try await Command.git(folder, ["ls-tree", "-r", "--name-only", "-z", "--end-of-options", ref])
        }
        return raw.string.split(separator: "\0").map(String.init)
    }
}
