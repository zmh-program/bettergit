import Foundation

enum LocalGit {
    static let options = [
        "--no-ext-diff", "--no-textconv", "--no-color", "--find-renames", "--src-prefix=a/", "--dst-prefix=b/",
        "--ignore-submodules=dirty",
    ]

    private static func disableFilters(_ dir: String) async throws -> [String] {
        let keys = try await Command.git(dir, ["config", "--name-only", "--list", "-z"]).string
        var overrides = [String]()
        for key in Set(keys.split(separator: "\0")) where key.hasPrefix("filter.") {
            if key.hasSuffix(".clean") || key.hasSuffix(".process") {
                overrides += ["-c", String(key) + "="]
            } else if key.hasSuffix(".required") {
                overrides += ["-c", String(key) + "=false"]
            }
        }
        return overrides
    }
    static func sha(_ dir: String, _ ref: String) async throws -> String {
        guard !ref.isEmpty, !ref.hasPrefix("-"), !ref.contains("\0") else {
            throw ReaderError("Choose a branch or commit.")
        }
        return try await Command.git(dir, ["rev-parse", "--verify", "--end-of-options", ref + "^{commit}"]).value
    }
    static func inclusiveStart(_ ref: String) -> String? {
        guard ref.hasSuffix("^"), [41, 65].contains(ref.count), ref.dropLast().allSatisfy(\.isHexDigit) else {
            return nil
        }
        return String(ref.dropLast())
    }
    static func firstParent(_ dir: String, _ sha: String) async throws -> String? {
        // A shallow checkout can hide a parent from rev-list. Only an actual root compares against the empty tree.
        let raw = try await Command.git(dir, ["cat-file", "commit", sha], cap: 4096)
        let lines = raw.string.split(separator: "\n", maxSplits: 2)
        guard lines.count >= 2, lines[0].hasPrefix("tree ") else { throw ReaderError("Cannot read commit header.") }
        if lines[1].hasPrefix("author ") { return nil }
        let parent = lines[1].dropFirst(7)
        guard lines[1].hasPrefix("parent "), parent.count == sha.count, parent.allSatisfy(\.isHexDigit) else {
            throw ReaderError("Cannot read commit parent.")
        }
        return String(parent)
    }
    static func before(_ dir: String, _ sha: String) async throws -> String {
        if let parent = try await firstParent(dir, sha) { return parent }
        return try await emptyTree(dir)
    }
    static func emptyTree(_ dir: String) async throws -> String {
        try await Command.git(dir, ["hash-object", "-t", "tree", "--stdin"]).value
    }
    static func revisions(_ dir: String, _ base: String, _ head: String, merge: Bool) async throws -> (String, String) {
        if !merge, let start = inclusiveStart(base) {
            async let parent = before(dir, start)
            return try await (parent, sha(dir, head))
        }
        async let first = sha(dir, base)
        async let second = sha(dir, head)
        let (left, right) = try await (first, second)
        if merge { return try await (Command.git(dir, ["merge-base", left, right]).value, right) }
        return (left, right)
    }
    static func changes(_ dir: String, base: String, head: String, working: Bool = false) async throws -> ChangeSet {
        let revisions = working ? [base] : [base, head]
        let overrides = working ? try await disableFilters(dir) : []
        let arguments = overrides + ["diff", "--raw", "--no-abbrev", "--numstat", "-z"] + options
        let raw = try await Command.git(dir, arguments + revisions + ["--"])
        var changes = try parse(raw.data, working: working)
        var incomplete = false
        if working {
            async let unmerged = Command.git(dir, ["ls-files", "--unmerged", "-z"])
            let others = try await Command.git(dir, ["ls-files", "--others", "--exclude-standard", "-z"])
            let conflicts = try await Set(
                unmerged.string.split(separator: "\0").compactMap { entry -> String? in
                    guard let separator = entry.firstIndex(of: "\t") else { return nil }
                    return String(entry[entry.index(after: separator)...])
                })
            if !conflicts.isEmpty {
                changes = changes.map { change in
                    guard conflicts.contains(change.path) else { return change }
                    return Change(
                        path: change.path, oldPath: change.oldPath, kind: .conflicted, additions: change.additions,
                        deletions: change.deletions, binary: change.binary)
                }
            }
            let files = others.string.split(separator: "\0").map(String.init)
            let tracked = Set(changes.map(\.path))
            var budget = 32 * 1024 * 1024
            for path in files where !tracked.contains(path) {
                try Task.checkCancellation()
                let blob = budget > 0 ? try? readDisk(dir, path: path, limit: budget) : nil
                let binary = blob?.binary ?? false
                budget -= max(1024, blob?.data.count ?? 0)
                if blob == nil || (!binary && blob?.truncated == true) { incomplete = true }
                var lines = 0
                if !binary, let bytes = blob?.data {
                    lines = bytes.withUnsafeBytes { $0.reduce(0) { $1 == 10 ? $0 + 1 : $0 } }
                    if !bytes.isEmpty && bytes.last != 10 && blob?.truncated == false { lines += 1 }
                }
                changes.append(
                    Change(path: path, oldPath: nil, kind: .untracked, additions: lines, deletions: 0, binary: binary))
            }
        }
        return ChangeSet(
            base: base, head: head, changes: changes,
            warning: incomplete ? "Some untracked files have partial line counts." : nil, directory: dir,
            working: working)
    }
    static func parse(_ data: Data, working: Bool = false) throws -> [Change] {
        guard let raw = String(data: data, encoding: .utf8) else { throw ReaderError("Some filenames are not UTF-8.") }
        var tokens = raw.split(separator: "\0", omittingEmptySubsequences: false).makeIterator()
        let invalid = ReaderError("The Git change list is incomplete.")
        var names = [String: (kind: ChangeKind, old: String?, blobs: Substring?)]()
        var current = tokens.next()
        while let token = current, token.hasPrefix(":") {
            let flags = token.split(separator: " ")
            guard let code = flags.last?.first, let first = tokens.next() else { throw invalid }
            let kind: ChangeKind
            var path = String(first)
            var old: String?
            switch code {
            case "A": kind = .added
            case "D": kind = .deleted
            case "R", "C":
                guard let new = tokens.next() else { throw invalid }
                kind = code == "R" ? .renamed : .copied
                old = path
                path = String(new)
            case "U": kind = .conflicted
            case "T": kind = .typeChanged
            default: kind = .modified
            }
            if names[path]?.kind != .conflicted {
                let blobs = working || flags.count != 5 ? nil : token[flags[2].startIndex..<flags[3].endIndex]
                names[path] = (kind, old, blobs)
            }
            current = tokens.next()
        }
        var result = [Change]()
        var seen = Set<String>()
        while let token = current, !token.isEmpty {
            let parts = token.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { throw invalid }
            var path = String(parts[2])
            if path.isEmpty {
                guard tokens.next() != nil, let new = tokens.next() else { throw invalid }
                path = String(new)
            }
            guard let pair = names[path] else { throw invalid }
            if seen.insert(path).inserted {
                let binary = parts[0] == "-"
                result.append(
                    Change(
                        path: path, oldPath: pair.old, kind: pair.kind, additions: Int(parts[0]) ?? 0,
                        deletions: Int(parts[1]) ?? 0, binary: binary,
                        blobPair: binary ? pair.blobs.map(String.init) : nil))
            }
            current = tokens.next()
        }
        guard result.count == names.count else { throw invalid }
        return result
    }

    static func disk(_ dir: String, path: String) throws -> Document {
        try readDisk(dir, path: path, limit: Command.limit).document
    }

    private static func readDisk(_ dir: String, path: String, limit: Int) throws -> Output {
        let root = URL(fileURLWithPath: dir).resolvingSymlinksInPath()
        let item = root.appendingPathComponent(path)
        guard item.deletingLastPathComponent().resolvingSymlinksInPath().path.appending("/").hasPrefix(root.path + "/")
        else {
            throw ReaderError("File is outside this working tree.")
        }
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: item.path) {
            return Output(data: Data(target.utf8), truncated: false)
        }
        let descriptor = open(item.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw ReaderError("File unavailable or removed.") }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw ReaderError("This entry is not a regular file.")
        }
        var data = try file.read(upToCount: min(8192, limit)) ?? Data()
        let end = min(limit, Int(info.st_size))
        if data.count < end, !data.contains(0) {
            while data.count < end {
                try Task.checkCancellation()
                guard let chunk = try file.read(upToCount: min(1_048_576, end - data.count)), !chunk.isEmpty else {
                    break
                }
                data.append(chunk)
            }
        }
        return Output(data: data, truncated: info.st_size > data.count)
    }

    static func blob(_ dir: String, _ sha: String, _ path: String) async throws -> Document {
        try await Command.git(dir, ["cat-file", "blob", sha + ":" + path], cap: Command.limit).document
    }

    static func patch(_ set: ChangeSet, _ change: Change, context: Int) async throws -> Document {
        if change.binary { return Document(text: "", binary: true, truncated: false) }
        if change.kind == .untracked {
            let file = try disk(set.directory, path: change.path)
            guard !file.binary, !file.text.isEmpty else { return file }
            var text = "--- /dev/null\n+++ b/\(change.path)\n@@ -0,0 +1,\(change.additions) @@\n+"
            text += file.text.replacingOccurrences(of: "\n", with: "\n+")
            if text.hasSuffix("\n+") { text.removeLast() }
            return Document(text: text, binary: false, truncated: file.truncated)
        }
        let paths = [change.oldPath, change.path].compactMap { $0 }
        let revisions = set.working ? [set.base] : [set.base, set.head]
        let overrides = set.working ? try await disableFilters(set.directory) : []
        let arguments = overrides + ["diff", "-U\(max(0,min(10000,context)))"] + options
        return try await Command.git(
            set.directory, arguments + revisions + ["--"] + paths, cap: Command.limit
        ).document
    }
}

final class CachedDocument {
    let value: Document
    init(_ value: Document) { self.value = value }
}
extension Reader {
    package func changes(_ repo: Repository, _ comparison: Comparison) async throws -> ChangeSet {
        var dir = repo.path
        let base: String
        let head: String
        switch comparison {
        case .workingTree(let selected):
            let path = URL(fileURLWithPath: selected).resolvingSymlinksInPath().path
            if path != URL(fileURLWithPath: dir).resolvingSymlinksInPath().path,
                try await !worktrees(repo).contains(where: {
                    URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == path
                })
            {
                throw ReaderError("Worktree unavailable.")
            }
            if let current = try? await LocalGit.sha(path, "HEAD") {
                base = current
            } else {
                base = try await LocalGit.emptyTree(path)
            }
            return try await LocalGit.changes(path, base: base, head: "", working: true)
        case .commit(let ref):
            let resolved = try await readRevision(repo, ref: ref) { folder in
                try await (folder, LocalGit.sha(folder, ref))
            }
            dir = resolved.0
            head = resolved.1
            base = try await LocalGit.before(dir, head)
        case .revisions(let left, let right, let merge):
            let result = try await readRevision(repo, ref: "\(left)..\(right)") { folder in
                try await (folder, LocalGit.revisions(folder, left, right, merge: merge))
            }
            (dir, (base, head)) = result
        case .pull(let pr, let since):
            let key = ["pull", dir, pr.id, since ?? pr.base, pr.head, since == nil ? "merge" : "direct"].joined(
                separator: "\0")
            if let cached = sets[key] { return cached }
            (dir, base, head) = try await pullObjects(repo, pr, since)
            let diskKey = "set/\(dir)/\(base)/\(head)"
            let value: ChangeSet
            if let prior: ChangeSet = store.get(diskKey), prior.directory == dir,
                prior.base == base, prior.head == head,
                !prior.changes.contains(where: { $0.binary && $0.blobPair == nil })
            {
                value = prior
            } else {
                value = try await LocalGit.changes(dir, base: base, head: head)
                try Task.checkCancellation()
                store.put(diskKey, value)
            }
            try Task.checkCancellation()
            if sets.count >= 40 { sets.removeAll(keepingCapacity: true) }
            sets[key] = value
            return value
        }
        return try await LocalGit.changes(dir, base: base, head: head)
    }
    package func diff(_ set: ChangeSet, _ change: Change, context: Int = 5) async throws -> Document {
        if set.working { return try await LocalGit.patch(set, change, context: context) }
        let prefix = ["diff", set.directory, set.base, set.head, String(context), ""].joined(separator: "\0")
        let key = (prefix + change.path) as NSString
        if let doc = documents.object(forKey: key) { return doc.value }
        if let doc = try await prefetched(set, key: prefix, path: change.path, context: context) { return doc }
        let doc = try await LocalGit.patch(set, change, context: context)
        documents.setObject(CachedDocument(doc), forKey: key, cost: doc.text.utf8.count + 256)
        return doc
    }
    package func file(_ repo: Repository, ref: String = "HEAD", path: String) async throws -> Document {
        if ref.count == 40 && ref.allSatisfy(\.isHexDigit) {
            return try await readRevision(repo, ref: ref) { folder in try await cachedBlob(folder, ref, path) }
        }
        guard !ref.isEmpty, !ref.hasPrefix("-"), !ref.contains(":"), !ref.contains("\0") else {
            throw ReaderError("Choose a branch or commit.")
        }
        return try await LocalGit.blob(repo.path, ref, path)
    }
    package func file(_ set: ChangeSet, _ change: Change, side: Side = .right) async throws -> Document {
        if set.working && side == .right && change.kind != .deleted {
            return try LocalGit.disk(set.directory, path: change.path)
        }
        let old = side == .left || change.kind == .deleted
        return try await cachedBlob(
            set.directory, old ? set.base : set.head, old ? change.oldPath ?? change.path : change.path)
    }
    private func cachedBlob(_ dir: String, _ sha: String, _ path: String) async throws -> Document {
        let key = ["blob", dir, sha, path].joined(separator: "\0") as NSString
        if let doc = documents.object(forKey: key) { return doc.value }
        let doc = try await LocalGit.blob(dir, sha, path)
        documents.setObject(CachedDocument(doc), forKey: key, cost: doc.text.utf8.count + 256)
        return doc
    }
}
