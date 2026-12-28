import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["BETTERGIT_BENCH"] == "1"))
@MainActor func offlinePageTiming() async throws {
    let reader = Reader()
    let repo = try #require(
        await reader.discover().first { $0.name == ProcessInfo.processInfo.environment["BETTERGIT_TEST_PROJECT"] })
    let pulls = await reader.cachedPulls(repo)
    for number in [63, 75, 248] {
        let pr = try #require(pulls.first { $0.number == number })
        let subject = Subject(repo: repo, kind: .pull(pr, .all))
        let start = ContinuousClock.now
        let page = try await Page.open(subject, backend: reader)
        let first = start.duration(to: .now)
        page.resume()
        defer { page.suspend() }
        let deadline = start + .seconds(15)
        while page.blocks.contains(where: { block in
            if case .loading = block.content { return true }
            return false
        }) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let loaded = start.duration(to: .now)
        #expect(loaded < .seconds(15))
        #expect(page.blocks.count == pr.changedFiles)
        let metrics = Metrics(style: Style(), width: 900)
        let height = page.blocks.reduce(0.0) { $0 + $1.height(metrics) }
        let lines = page.blocks.reduce(0) { $0 + ($1.diff?.lines.count ?? 0) }
        let measured = start.duration(to: .now)
        #expect(height > 0)
        if number == 248 {
            let thread = try #require(page.threads.first { !$0.outdated })
            let block = try #require(page.blocks.first { $0.path == thread.path })
            let anchor = try #require(block.anchors.keys.first)
            #expect(block.diff?.lines[anchor].new == thread.line)
            #expect(block.anchors.count == 1)
            #expect(page.discussion?.threads.contains { $0.outdated } == true)
        }
        print("PAGE", number, first, loaded, measured, Int(height), lines)
    }
}
