import Foundation

package struct ReaderCommand: Codable, Sendable, Equatable {
    enum Target: Codable, Sendable, Equatable {
        case project
        case pulls([Int])
        case commits([String])
        case pullCommit(Int, String)
        case file(String, String)
        case worktree
    }

    let origin: Origin?
    let directory: URL
    let target: Target

    package init(_ arguments: [String], cwd: URL = URL.currentDirectory()) throws {
        let usage = ReaderError("Invalid arguments. See bettergit --help.")
        var args = arguments[...]
        var folder = URL(filePath: cwd.path, directoryHint: .isDirectory)
        func directoryURL(_ path: String) -> URL {
            URL(fileURLWithPath: path, isDirectory: true, relativeTo: folder).absoluteURL
        }
        let explicitDirectory = args.first == "-C" || args.first == "--repo"
        if explicitDirectory {
            args.removeFirst()
            guard let path = args.popFirst(), !path.isEmpty else { throw usage }
            folder = directoryURL(path)
        }
        guard args.allSatisfy({ !$0.isEmpty && !$0.contains("\0") }) else { throw usage }
        let command = args.popFirst() ?? "open"
        let candidate = command == "open" ? args.first : command
        if let candidate, candidate.contains("://") {
            guard args.count == (command == "open" ? 1 : 0) else { throw usage }
            (origin, target) = try Self.link(candidate, explicitDirectory: explicitDirectory)
            directory = folder.standardizedFileURL.resolvingSymlinksInPath()
            return
        }
        origin = nil
        switch command {
        case "open", "worktree":
            guard args.count <= 1 else { throw usage }
            if let path = args.first { folder = directoryURL(path) }
            target = command == "worktree" ? .worktree : .project
        case "pr":
            func number(_ value: String) throws -> Int {
                guard let n = Int(value), n > 0 else { throw usage }
                return n
            }
            guard let first = args.first else { throw usage }
            if args.count == 3, args.dropFirst().first == "--commit", let sha = args.last {
                guard (4...40).contains(sha.count), sha.allSatisfy(\.isHexDigit) else { throw usage }
                target = .pullCommit(try number(first), sha.lowercased())
            } else {
                var seen = Set<Int>()
                target = .pulls(try args.map(number).filter { seen.insert($0).inserted })
            }
        case "commit":
            guard !args.isEmpty, args.allSatisfy({ !$0.hasPrefix("-") }) else { throw usage }
            target = .commits(Array(args))
        case "file":
            guard let path = args.popFirst(), args.isEmpty || (args.count == 2 && args.first == "--ref")
            else { throw usage }
            target = .file(path, args.last ?? "HEAD")
        default:
            guard args.isEmpty, !command.hasPrefix("-") else { throw usage }
            folder = directoryURL(command)
            target = .project
        }
        directory = folder.standardizedFileURL.resolvingSymlinksInPath()
    }
}

extension Reader {
    package func resolve(_ command: ReaderCommand, projects: [Repository] = []) async throws -> ReaderLaunch {
        try Task.checkCancellation()
        let cwd: URL
        let repo: Repository
        if let origin = command.origin {
            repo = try await command.linkProject(origin, projects: projects)
            cwd = URL(fileURLWithPath: repo.path)
        } else {
            cwd = command.directory
            do { repo = try await Projects.project(cwd) } catch {
                try Task.checkCancellation()
                throw ReaderError("Cannot open a Git working tree at \(cwd.path). Use -C to select a repository.")
            }
        }
        func topLevel() async throws -> String {
            try await Command.git(cwd.path, ["rev-parse", "--show-toplevel"]).value
        }
        func sha(_ ref: String) async throws -> String {
            guard !ref.contains(".."), !ref.contains(":") else { throw ReaderError("Expected one revision.") }
            do {
                let directory = cwd.path
                return try await readRevision(repo, ref: ref) { folder in
                    try await LocalGit.sha(folder == repo.path ? directory : folder, ref)
                }
            } catch {
                try Task.checkCancellation()
                throw ReaderError("Unknown revision: \(ref)")
            }
        }
        let target: ReaderLaunch.Target
        switch command.target {
        case .project: target = .project
        case .worktree:
            let root = try await topLevel()
            guard let tree = try await worktrees(repo).first(where: { $0.path == root }) else {
                throw ReaderError("Unknown working tree.")
            }
            target = .worktree(tree)
        case .file(let name, let revisionName):
            let path: String
            let ref: String
            if command.origin != nil {
                (path, ref) = try await ReaderCommand.blob(in: repo, first: revisionName, rest: name)
            } else {
                ref = revisionName
                let prefix = URL(fileURLWithPath: try await topLevel()).resolvingSymlinksInPath().path + "/"
                let file = URL(
                    fileURLWithPath: name, isDirectory: false,
                    relativeTo: URL(filePath: cwd.path, directoryHint: .isDirectory)
                ).standardizedFileURL.path
                guard file.hasPrefix(prefix) else { throw ReaderError("Select a file inside the repository.") }
                path = String(file.dropFirst(prefix.count))
            }
            let revision = try await sha(ref)
            do { _ = try await self.file(repo, ref: revision, path: path) } catch {
                try Task.checkCancellation()
                throw ReaderError("File not found at \(ref): \(path)")
            }
            target = .file(path: path, ref: revision)
        case .commits(let refs):
            var items = [Commit]()
            var seen = Set<String>()
            for ref in refs {
                let id = try await sha(ref)
                if seen.insert(id).inserted {
                    guard let commit = try await commits(repo, ref: id, limit: 1).first else {
                        throw ReaderError("Cannot read commit.")
                    }
                    items.append(commit)
                }
            }
            target = .commits(items)
        case .pulls(let numbers):
            target = .pulls(try await launchPulls(repo, numbers))
        case .pullCommit(let number, let prefix):
            guard var pr = try await launchPulls(repo, [number]).first else { throw GitHub.unavailable }
            var selected = try await exactCommit(repo, pr, prefix)
            if selected == nil, pr.state == "OPEN" {
                pr = try await pull(repo, number: number)
                selected = try await exactCommit(repo, pr, prefix)
            }
            guard let selected else {
                throw ReaderError("Commit \(prefix) does not uniquely identify a commit in PR #\(number).")
            }
            target = .pullCommit(pr, selected)
        }
        return ReaderLaunch(repo: repo, target: target)
    }

    private func launchPulls(_ repo: Repository, _ numbers: [Int]) async throws -> [PullRequest] {
        guard repo.slug != nil else { throw ReaderError("Opening PRs requires a GitHub origin remote.") }
        var entries = Dictionary(uniqueKeysWithValues: cachedPulls(repo).map { ($0.number, $0) })
        let missing = numbers.filter { entries[$0] == nil }
        try await withThrowingTaskGroup(of: PullRequest.self) { group in
            var requests = missing.makeIterator()
            for _ in 0..<3 {
                if let n = requests.next() { group.addTask { try await self.pull(repo, number: n) } }
            }
            while let pr = try await group.next() {
                entries[pr.number] = pr
                if let n = requests.next() { group.addTask { try await self.pull(repo, number: n) } }
            }
        }
        return try numbers.map { number in
            guard let pr = entries[number] else { throw GitHub.unavailable }
            return pr
        }
    }

    func exactCommit(_ repo: Repository, _ pr: PullRequest, _ prefix: String) async throws -> Commit? {
        let (folder, _, head) = try await pullObjects(repo, pr, nil)
        let ids = try await Command.git(folder, ["rev-list", "\(pr.base)..\(head)", "--"])
        let matches = ids.string.split(separator: "\n").filter { $0.hasPrefix(prefix) }
        guard matches.count == 1 else { return nil }
        return try await commits(repo, ref: String(matches[0]), limit: 1).first
    }
}
