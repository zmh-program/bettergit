import Darwin
import Foundation

package enum StorageGroup: String, CaseIterable, Sendable {
    case dependencies, build, bundles, caches, other

    fileprivate static func classify(_ name: String) -> Self {
        switch name {
        case "node_modules", "vendor", "pods", "carthage", ".venv", "venv", ".pnpm", "bower_components",
            ".swiftpm", "sourcepackages":
            .dependencies
        case "bundles", ".bundle":
            .bundles
        case "build", "dist", ".build", "out", ".next", ".nuxt", ".output", "target", "deriveddata",
            ".svelte-kit", "coverage", ".vercel", "builds":
            .build
        case ".cache", ".turbo", ".gradle", ".parcel-cache", ".vite", "__pycache__", ".pytest_cache", ".mypy_cache",
            ".ruff_cache", ".eslintcache", ".dart_tool", ".sass-cache", ".yarn", ".pnpm-store":
            .caches
        default:
            [
                "app", "bundle", "xcarchive", "framework", "xcframework", "appex", "ipa", "aab", "apk", "dmg", "pkg",
                "war", "jar", "asar", "appimage", "xip",
            ].contains(name.split(separator: ".").last ?? "") && name.contains(".")
                ? .bundles : .other
        }
    }
}

package struct StorageUsage: Sendable, Equatable {
    package let bytes: [StorageGroup: Int64]
    package let partial: Bool
    package var total: Int64 { bytes.values.reduce(0, +) }
    package init(bytes: [StorageGroup: Int64], partial: Bool = false) {
        self.bytes = bytes
        self.partial = partial
    }
}

package enum ProjectStorage {
    private static let scanner = Scanner()
    private static let walks = SharedReads<StorageUsage>()
    private static let snapshots = SharedReads<Int64>(capacity: 1024)

    @concurrent package static func measure(_ tree: Worktree) async throws -> StorageUsage {
        try await walks.value(tree.path) {
            let raw = try await Command.git(tree.path, ["worktree", "list", "--porcelain", "-z"], measurement: true)
            let nested = Set(
                raw.string.split(separator: "\0").compactMap { item -> String? in
                    guard item.hasPrefix("worktree " + tree.path + "/") else { return nil }
                    return String(item.dropFirst(9))
                })
            return try await scanner.scan(tree.path, excluding: nested)
        }
    }

    @concurrent package static func snapshot(in repo: Repository, sha: String) async throws -> Int64 {
        guard [40, 64].contains(sha.count), sha.allSatisfy(\.isHexDigit) else { throw ReaderError("Invalid revision.") }
        return try await snapshots.value(repo.path + "/" + sha) {
            let output = try await Command.git(
                repo.path, ["ls-tree", "-r", "--format=%(objectsize)", sha], measurement: true)
            var total: Int64 = 0
            var size: Int64 = 0
            for byte in output.data {
                switch byte {
                case 48...57:
                    size = size * 10 + Int64(byte - 48)
                case 10:
                    total += size
                    size = 0
                case 45:
                    continue
                default:
                    throw ReaderError("Branch size unavailable.")
                }
            }
            return total
        }
    }
}

// Serialize metadata walks so a project with many worktrees cannot saturate the disk.
private actor Scanner {
    func scan(_ path: String, excluding nested: Set<String>) throws -> StorageUsage {
        try Task.checkCancellation()
        let unavailable = ReaderError("Worktree size is unavailable.")
        guard let root = strdup(path) else { throw unavailable }
        defer { free(root) }
        var paths: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let stream = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { throw unavailable }
        defer { fts_close(stream) }
        var bytes: [StorageGroup: Int64] = [:]
        var links = Set<ino_t>()
        var partial = false
        var groups: [StorageGroup] = [.other]
        while let entry = fts_read(stream) {
            try Task.checkCancellation()
            let level = Int(entry.pointee.fts_level)
            let info = entry.pointee.fts_info
            if info == FTS_DP { continue }
            guard level > 0 else {
                guard info == FTS_D else { throw unavailable }
                continue
            }
            if info == FTS_ERR || info == FTS_NS || info == FTS_DNR || info == FTS_DC {
                partial = true
                continue
            }
            guard info == FTS_D || info == FTS_F else { continue }
            let offset = Int(entry.pointee.fts_pathlen) - Int(entry.pointee.fts_namelen)
            let name = entry.pointee.fts_path.advanced(by: offset)
            if strcmp(name, ".git") == 0
                || (info == FTS_D && !nested.isEmpty && nested.contains(String(cString: entry.pointee.fts_path)))
            {
                if info == FTS_D { fts_set(stream, entry, FTS_SKIP) }
                continue
            }
            let parent = groups[level - 1]
            let group = parent == .other ? StorageGroup.classify(String(cString: name).lowercased()) : parent
            if info == FTS_D {
                if groups.count == level { groups.append(group) } else { groups[level] = group }
            } else {
                let attributes = entry.pointee.fts_statp.pointee
                if attributes.st_nlink > 1 && !links.insert(attributes.st_ino).inserted { continue }
                bytes[group, default: 0] += attributes.st_size
            }
        }
        if errno != 0 { partial = true }
        return StorageUsage(bytes: bytes, partial: partial)
    }
}
