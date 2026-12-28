import Foundation
import Testing

@testable import BetterGitCore

private func measure<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
    let start = DispatchTime.now().uptimeNanoseconds
    let result = try await body()
    print("READ", name, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000, "ms")
    return result
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_BENCH"] == "1"))
func localBench() async throws {
    let reader = Reader()
    let projects = await measure("discover") { await reader.discover() }
    let repo = try #require(projects.first { $0.name == ProcessInfo.processInfo.environment["BETTERGIT_TEST_PROJECT"] })
    let pulls = await measure("cached inbox") { await reader.cachedPulls(repo) }
    for number in [63, 75, 248] {
        let pr = try #require(pulls.first { $0.number == number })
        let result = try await measure("PR \(number) first") { try await reader.changes(repo, .pull(pr)) }
        _ = try await measure("PR \(number) hot") { try await reader.changes(repo, .pull(pr)) }
        _ = await measure("discussion \(number)") { await reader.cachedDiscussion(pr) }
        let files = result.changes.filter { !$0.binary && $0.path.contains(".ts") }.prefix(20)
        for pass in 1...2 {
            var values = [Double]()
            for file in files {
                let start = DispatchTime.now().uptimeNanoseconds
                let document = try await reader.diff(result, file)
                values.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                #expect(!document.text.isEmpty)
            }
            values.sort()
            if !values.isEmpty {
                print(
                    "READ files", number, pass, "n", values.count, "p50", values[values.count / 2], "p95",
                    values[Int(Double(values.count - 1) * 0.95)])
            }
        }
    }
    _ = try await measure("commits") { try await reader.commits(repo) }
    _ = try await measure("branches") { try await reader.branches(repo) }
    _ = try await measure("worktrees") { try await reader.worktrees(repo) }
    _ = try await measure("paths") { try await reader.paths(repo) }
}

@Test(
    .enabled(
        if: ProcessInfo.processInfo.environment["BETTERGIT_BENCH"] == "1"
            && ProcessInfo.processInfo.environment["BETTERGIT_OFFLINE"] == "1"))
func offlineLookupByNumber() async throws {
    let reader = Reader()
    let repo = try #require(
        await reader.discover().first { $0.name == ProcessInfo.processInfo.environment["BETTERGIT_TEST_PROJECT"] })
    let cached = try #require(await reader.cachedPulls(repo).first { $0.number == 248 })
    let resolved = try await reader.pull(repo, number: 248)
    #expect(resolved == cached)
    await #expect(throws: ReaderError.self) { _ = try await reader.pull(repo, number: 99_999_999) }
}
