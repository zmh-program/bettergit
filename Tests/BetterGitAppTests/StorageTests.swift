import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

private let repo = Repository.fixture("one")

private func tree(_ name: String) -> Worktree {
    Worktree(path: "/fixture/one/\(name)", branch: name, sha: String(repeating: "a", count: 40))
}

private func usage(_ megabytes: Int64) -> StorageUsage {
    StorageUsage(bytes: [.dependencies: megabytes * 750_000, .other: megabytes * 250_000])
}

private actor Journal {
    private(set) var entries: [String] = []
    func note(_ entry: String) { entries.append(entry) }
}

// Watches how many of the trees are measured, one reading per change.
@MainActor private func counts(_ footprint: Footprint, _ trees: [Worktree], until last: Int) async throws -> [Int] {
    var counts: [Int] = []
    let deadline = ContinuousClock.now + .seconds(3)
    while counts.last != last, ContinuousClock.now < deadline {
        let count = trees.filter { footprint.usage[$0.path] != nil }.count
        if counts.last != count { counts.append(count) }
        try await Task.sleep(for: .milliseconds(1))
    }
    return counts
}

@Test @MainActor func quickScansLandTogether() async throws {
    try await withStore { store in
        let trees = (1...5).map { tree("tree-\($0)") }
        let backend = Fixture(usage: { _ in
            try await Task.sleep(for: .milliseconds(2))
            return usage(10)
        })
        let footprint = Footprint(backend: backend, store: store, pace: .seconds(2))
        footprint.measure(trees, in: repo)
        #expect(footprint.isMeasuring)
        let seen = try await counts(footprint, trees, until: 5)
        #expect(seen == [0, 5])
        #expect(!footprint.isMeasuring)
        #expect(footprint.total(of: trees) == usage(50))
        #expect(footprint.largest(of: trees) == 10_000_000)
    }
}

@Test @MainActor func slowScansShowUpAsTheyFinish() async throws {
    try await withStore { store in
        let trees = (1...3).map { tree("tree-\($0)") }
        let backend = Fixture(usage: { _ in
            try await Task.sleep(for: .milliseconds(60))
            return usage(10)
        })
        let footprint = Footprint(backend: backend, store: store, pace: .milliseconds(20))
        footprint.measure(trees, in: repo)
        let seen = try await counts(footprint, trees, until: 3)
        #expect(seen == [0, 1, 2, 3])
    }
}

@Test @MainActor func scanStopsWhenAnotherProjectIsOpened() async throws {
    try await withStore { store in
        let journal = Journal()
        let slow = [tree("slow-1"), tree("slow-2")]
        let quick = [tree("quick")]
        let backend = Fixture(usage: { tree in
            guard tree.branch.hasPrefix("slow") else { return usage(1) }
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                await journal.note("stopped \(tree.branch)")
                throw error
            }
            return usage(100)
        })
        let footprint = Footprint(backend: backend, store: store)
        footprint.measure(slow, in: repo)
        try await Task.sleep(for: .milliseconds(20))
        footprint.measure(quick, in: .fixture("two"))
        try await reach { footprint.usage[quick[0].path] != nil && !footprint.isMeasuring }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await journal.entries == ["stopped slow-1"])
        #expect(slow.allSatisfy { footprint.usage[$0.path] == nil })
    }
}

@Test @MainActor func measuredSizesAreKeptAndRefreshedWhenAsked() async throws {
    try await withStore { store in
        let journal = Journal()
        let trees = [tree("main"), tree("topic")]
        let backend = Fixture(usage: { tree in
            await journal.note(tree.branch)
            return StorageUsage(bytes: [.build: 5_000_000], partial: tree.branch == "topic")
        })
        let footprint = Footprint(backend: backend, store: store)
        footprint.measure(trees, in: repo)
        try await reach { !footprint.isMeasuring }
        footprint.measure(trees, in: repo)
        #expect(!footprint.isMeasuring)
        #expect(await journal.entries == ["main", "topic"])

        let next = Footprint(backend: backend, store: store)
        #expect(next.usage[trees[1].path] == StorageUsage(bytes: [.build: 5_000_000], partial: true))
        next.measure(trees, in: repo)
        try await reach { !next.isMeasuring }
        #expect(await journal.entries.count == 4)
        footprint.measure([trees[0]], in: repo, force: true)
        try await reach { !footprint.isMeasuring }
        #expect(await journal.entries.count == 5)
        #expect(Footprint(backend: backend, store: store).usage.keys.sorted() == [trees[0].path])
    }
}

@Test @MainActor func branchSizesAreAskedOncePerCommit() async throws {
    try await withStore { store in
        let journal = Journal()
        let (first, second) = (String(repeating: "1", count: 40), String(repeating: "2", count: 40))
        let branches = [
            Branch(name: "main", sha: first, current: true, remote: false),
            Branch(name: "copy", sha: first, current: false, remote: false),
            Branch(name: "topic", sha: second, current: false, remote: false),
            Branch(name: "origin/other", sha: String(repeating: "3", count: 40), current: false, remote: true),
        ]
        let backend = Fixture(snapshot: { sha in
            await journal.note(String(sha.prefix(1)))
            try await Task.sleep(for: .milliseconds(sha == first ? 5 : 40))
            return sha == first ? 1_000 : 2_000
        })
        let footprint = Footprint(backend: backend, store: store)
        footprint.weigh(branches, in: repo)
        var seen: [Int] = []
        let deadline = ContinuousClock.now + .seconds(3)
        while seen.last != 3, ContinuousClock.now < deadline {
            let count = branches.filter { footprint.size(of: $0) != nil }.count
            if seen.last != count { seen.append(count) }
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(seen == [0, 3])
        #expect(branches.map { footprint.size(of: $0) } == [1_000, 1_000, 2_000, nil])
        footprint.weigh(branches, in: repo)
        try await Task.sleep(for: .milliseconds(20))
        #expect(await journal.entries.sorted() == ["1", "2"])
    }
}

@Test func sizesAreWrittenWithThreeFigures() {
    #expect(Int64(0).size == "0 KB")
    #expect(Int64(12_340).size == "12 KB")
    #expect(Int64(38_240_000).size == "38.2 MB")
    #expect(Int64(204_100_000).size == "204 MB")
    #expect(Int64(999_600_000).size == "1.00 GB")
    #expect(Int64(1_530_000_000).size == "1.53 GB")
    #expect(Int64(14_240_000_000).size == "14.2 GB")
}

@Test @MainActor func meterSharesAreMeasuredAgainstTheLargestTree() {
    let meter = Row.Meter(usage(100), largest: 200_000_000)
    #expect(meter.label == "100 MB")
    #expect(meter.parts.map(\.share) == [0.375, 0, 0, 0, 0.125])
    #expect(meter.parts.map(\.color) == StorageGroup.allCases.map(\.color))
    #expect(Row.Meter(StorageUsage(bytes: [.caches: 2_000_000], partial: true), largest: 0).label == "2.00 MB+")
    #expect(Row.Meter(nil, largest: 10).parts.isEmpty && Row.Meter(nil, largest: 10).label.isEmpty)
}

@Test @MainActor func weighingOneProjectLeavesAnotherAlone() async throws {
    try await withStore { store in
        let main = Branch(name: "main", sha: "a", current: true, remote: false)
        let topic = Branch(name: "topic", sha: "b", current: false, remote: false)
        let backend = Fixture(snapshot: { sha in
            try await Task.sleep(for: .milliseconds(20))
            return sha == "a" ? 1_000 : 2_000
        })
        let footprint = Footprint(backend: backend, store: store)
        footprint.weigh([main], in: repo)
        footprint.weigh([topic], in: Repository.fixture("two"))
        try await reach { footprint.size(of: topic) != nil }
        #expect(footprint.size(of: main) == 1_000 && footprint.size(of: topic) == 2_000)
    }
}
