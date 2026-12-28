import Foundation
import Testing

@testable import BetterGitApp
@testable import BetterGitCore

@Test(
    .enabled(
        if: ProcessInfo.processInfo.environment["BETTERGIT_BENCH"] == "1"
            && ProcessInfo.processInfo.environment["BETTERGIT_OFFLINE"] == "1"))
@MainActor func switchingOfflineProjects() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let reader = Reader()
    let library = Library(backend: reader, store: defaults)
    let browser = Browser(library: library, preferences: Preferences(store: defaults))
    library.choose(await reader.discover())
    await library.start()
    let project = try #require(
        library.repositories.first { $0.name == ProcessInfo.processInfo.environment["BETTERGIT_TEST_PROJECT"] })
    let mobile = try #require(
        library.repositories.first { $0.name == ProcessInfo.processInfo.environment["BETTERGIT_TEST_PEER"] })
    let pull = try #require(await reader.cachedPulls(project).first { $0.number == 248 })
    browser.go(.project(project))
    browser.pullState = .all
    browser.open(Subject(repo: project, kind: .pull(pull, .all)))
    try await waitForReading { browser.page?.subject.pull?.number == 248 }
    #expect(browser.page?.discussion?.threads.count == 2)
    let first = browser.page
    browser.go(.project(mobile))
    browser.show(.commits)
    try await waitForReading { !browser.entries.isEmpty }
    let entry = try #require(browser.entries.first)
    browser.open(entry)
    try await waitForReading { browser.page?.subject.item == entry.item }
    var times = [Double]()
    for _ in 0..<10 {
        let start = DispatchTime.now().uptimeNanoseconds
        browser.go(.project(project))
        browser.show(.pulls)
        #expect(browser.page === first)
        #expect(browser.selection?.pull?.number == 248)
        times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        browser.go(.project(mobile))
        browser.show(.commits)
        #expect(browser.page?.subject.item == entry.item)
    }
    try await Task.sleep(for: .milliseconds(320))
    #expect(browser.page?.subject.item == entry.item)
    #expect(browser.entries.first?.repo == mobile)
    print("NAVIGATION", times.sorted()[5], times.max() ?? 0)
}

@MainActor private func waitForReading(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(4)
    while !ready() && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(ready())
}
