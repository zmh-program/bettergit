import AppKit
import BetterGitCore
import Observation

// How much room the worktrees and branches of a project take. A scan walks a whole folder and can take seconds.
@MainActor @Observable
final class Footprint {
    private struct Saved: Codable {
        let bytes: [String: Int64]
        let partial: Bool
    }

    private static let freshness = Duration.seconds(600)

    private(set) var usage: [String: StorageUsage] = [:]
    private(set) var isMeasuring = false
    // The files at the tip of a branch, by commit. Branches share most of them, so these do not add up.
    private(set) var snapshots: [String: Int64] = [:]

    @ObservationIgnored private let backend: any Backend
    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let pace: Duration
    @ObservationIgnored private var measured: [String: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var round: [String] = []
    @ObservationIgnored private var weighing: Set<String> = []

    init(backend: any Backend, store: UserDefaults, pace: Duration = .milliseconds(300)) {
        self.backend = backend
        self.store = store
        self.pace = pace
        for saved in saved.values {
            for (path, item) in saved {
                let bytes = item.bytes.compactMap { name, count in StorageGroup(rawValue: name).map { ($0, count) } }
                usage[path] = StorageUsage(bytes: Dictionary(uniqueKeysWithValues: bytes), partial: item.partial)
            }
        }
    }

    // Opening another project stops the scan of this one. Scans that end close together are shown together.
    func measure(_ trees: [Worktree], in repo: Repository, force: Bool = false) {
        let paths = trees.map(\.path)
        if isMeasuring, !force, paths == round { return }
        round = paths
        scan?.cancel()
        let now = ContinuousClock.now
        let due = trees.filter { tree in
            force || measured[tree.path].map { $0.duration(to: now) > Self.freshness } ?? true
        }
        isMeasuring = !due.isEmpty
        guard !due.isEmpty else { return }
        scan = Task {
            var ready: [String: StorageUsage] = [:]
            var shown = ContinuousClock.now
            for tree in due {
                guard let result = try? await backend.usage(of: tree) else {
                    if Task.isCancelled { break } else { continue }
                }
                ready[tree.path] = result
                measured[tree.path] = .now
                guard !Task.isCancelled else { break }
                if shown.duration(to: .now) >= pace {
                    show(ready)
                    (ready, shown) = ([:], .now)
                }
            }
            show(ready)
            guard !Task.isCancelled else { return }
            keep(trees, in: repo)
            isMeasuring = false
        }
    }

    // Several projects can be weighed at once. The sizes of one request are shown together.
    func weigh(_ branches: [Branch], in repo: Repository) {
        let due = Set(branches.filter { !$0.remote }.map(\.sha)).subtracting(snapshots.keys).subtracting(weighing)
        guard !due.isEmpty else { return }
        weighing.formUnion(due)
        Task {
            let sizes = Gathered<Int64>()
            await Array(due).forEach(atOnce: 3) { sha in
                if let size = try? await self.backend.snapshot(repo, sha: sha) { sizes.values[sha] = size }
            }
            weighing.subtract(due)
            if !sizes.values.isEmpty { snapshots.merge(sizes.values) { $1 } }
        }
    }

    func size(of branch: Branch) -> Int64? { branch.remote ? nil : snapshots[branch.sha] }

    func total(of trees: [Worktree]) -> StorageUsage? {
        let known = trees.compactMap { usage[$0.path] }
        guard !known.isEmpty else { return nil }
        var bytes: [StorageGroup: Int64] = [:]
        for item in known { bytes.merge(item.bytes, uniquingKeysWith: +) }
        return StorageUsage(bytes: bytes, partial: known.contains(where: \.partial) || known.count < trees.count)
    }

    func largest(of trees: [Worktree]) -> Int64 { trees.compactMap { usage[$0.path]?.total }.max() ?? 0 }

    private func show(_ ready: [String: StorageUsage]) {
        let fresh = usage.merging(ready) { $1 }
        if fresh != usage { usage = fresh }
    }

    private var saved: [String: [String: Saved]] {
        store.data(forKey: "storage").flatMap { try? JSONDecoder().decode([String: [String: Saved]].self, from: $0) }
            ?? [:]
    }

    // Only the worktrees a project has now are kept, so removed ones do not pile up.
    private func keep(_ trees: [Worktree], in repo: Repository) {
        var all = saved
        let entries = trees.compactMap { tree in
            usage[tree.path].map { usage in
                let bytes = usage.bytes.map { ($0.rawValue, $1) }
                return (tree.path, Saved(bytes: Dictionary(uniqueKeysWithValues: bytes), partial: usage.partial))
            }
        }
        all[repo.path] = Dictionary(uniqueKeysWithValues: entries)
        store.set(try? JSONEncoder().encode(all), forKey: "storage")
    }
}

extension Int64 {
    // Sizes as Finder counts them, with three figures.
    var size: String {
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(self) / 1000
        var unit = 0
        while value >= 999.5, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        let digits = unit == 0 || value >= 99.95 ? 0 : value >= 9.995 ? 1 : 2
        return String(format: "%.\(digits)f %@", value, units[unit])
    }
}

extension StorageGroup {
    var title: String {
        switch self {
        case .dependencies: "Dependencies"
        case .build: "Build output"
        case .bundles: "Bundles"
        case .caches: "Caches"
        case .other: "Everything else"
        }
    }

    var examples: String {
        switch self {
        case .dependencies: "node_modules, Pods, vendor, virtual environments, Swift packages"
        case .build: "build, dist, .next, target, DerivedData, coverage"
        case .bundles: "Apps, frameworks, archives and installers"
        case .caches: ".cache, .turbo, .gradle and other tool caches"
        case .other: "Source files and whatever is not listed above"
        }
    }

    // Three hues that stay apart for every kind of colour vision, and two greys for what no tool run produced.
    var color: NSColor {
        switch self {
        case .dependencies: Tint.dependencies
        case .build: Tint.build
        case .bundles: Tint.bundles
        case .caches: Tint.caches
        case .other: Tint.other
        }
    }

    private enum Tint {
        static let dependencies = NSColor(light: 0x257DE0, dark: 0x338CED)
        static let build = NSColor(light: 0xF47230, dark: 0xE76624)
        static let bundles = NSColor(light: 0x00B894, dark: 0x00A888)
        static let caches = NSColor(light: 0x62626A, dark: 0xB4B4BC)
        static let other = NSColor(light: 0xC9C9CF, dark: 0x505056)
    }
}

extension StorageUsage {
    var summary: String {
        let parts = StorageGroup.allCases.compactMap { group in
            bytes[group].flatMap { $0 > 0 ? "\(group.title) \($0.size)" : nil }
        }
        return parts.joined(separator: ", ") + (partial ? ". Some folders could not be read." : "")
    }
}

extension Row.Meter {
    // Every row is measured against the largest one, so the bars of a list compare.
    init(_ usage: StorageUsage?, largest: Int64) {
        guard let usage else {
            self.init(parts: [])
            return
        }
        let full = Double(max(largest, usage.total, 1))
        self.init(
            parts: StorageGroup.allCases.map { Part(color: $0.color, share: Double(usage.bytes[$0] ?? 0) / full) },
            label: usage.total.size + (usage.partial ? "+" : ""))
    }
}
