import Foundation
import Testing

@testable import BetterGitApp

@MainActor
private func eventually(_ test: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !test() && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(test())
}

@Test @MainActor func instantAndSlowLoading() async throws {
    var started: [String] = []
    let slow = AsyncStream<Void>.makeStream()
    defer { slow.continuation.finish() }
    let query = Query<String, String> { key in
        started.append(key)
        if key == "fast" {
            try await Task.sleep(for: .milliseconds(10))
        } else {
            var answer = slow.stream.makeAsyncIterator()
            _ = await answer.next()
        }
        return key
    }
    query.open("fast")
    try await eventually { query.value == "fast" }
    #expect(!query.isLoading)

    // A busy test run can hold up a look, so the placeholder is timed from the moment the slow one was asked for.
    let asked = ContinuousClock.now
    query.open("slow")
    #expect(query.value == "fast" && query.isLoading)
    try await eventually { query.value == nil }
    #expect(ContinuousClock.now - asked >= .milliseconds(180))
    #expect(started == ["fast", "slow"])
    #expect(query.result?.key == "slow" && query.isLoading)
    slow.continuation.finish()
    try await eventually { query.value == "slow" }
    #expect(!query.isLoading)
}

@Test @MainActor func cachedRefresh() async throws {
    let query = Query<Int, String>(
        seed: { _ in "cached" },
        fetch: { _ in
            try await Task.sleep(for: .milliseconds(450))
            return "fresh"
        })
    query.open(1)
    // A busy test run can hold up a look, so what was shown is checked, not when.
    var shown: [String?] = []
    try await eventually {
        if query.result != nil, shown.last != query.value { shown.append(query.value) }
        return query.value == "fresh"
    }
    #expect(shown == ["cached", "fresh"])
    query.refresh()
    #expect(query.value == "fresh")
    query.close()
    #expect(query.result == nil)
}

@Test @MainActor func oldPlaceholderCannotReplaceNewSelection() async throws {
    let query = Query<Int, Int> { key in
        if key != 2 {
            _ = await Task.detached { try? await Task.sleep(for: .milliseconds(450)) }.value
        }
        return key
    }
    query.open(1)
    try await Task.sleep(for: .milliseconds(30))
    query.open(2)
    try await eventually { query.value == 2 }
    try await Task.sleep(for: .milliseconds(270))
    #expect(query.value == 2)
    try await Task.sleep(for: .milliseconds(200))
    #expect(query.value == 2)
    query.open(3)
    try await Task.sleep(for: .milliseconds(30))
    query.close()
    try await Task.sleep(for: .milliseconds(270))
    #expect(query.result?.key == nil)
    #expect(!query.isLoading)
}

@Test @MainActor func savedValuesAreReadAheadWithoutBeingShown() async throws {
    var read: [Int] = []
    let miss = AsyncStream<Void>.makeStream()
    defer { miss.continuation.finish() }
    let query = Query<Int, String>(
        seed: { key in
            read.append(key)
            if key == 3 {
                var completion = miss.stream.makeAsyncIterator()
                _ = await completion.next()
                return nil
            }
            try? await Task.sleep(for: .milliseconds(key == 4 ? 300 : 5))
            return "saved \(key)"
        },
        fetch: { key in
            try await Task.sleep(for: .milliseconds(450))
            return "fresh \(key)"
        })
    query.open(1)
    try await eventually { query.value == "saved 1" }
    query.prime([1, 2, 3])
    query.prime([2, 3])
    try await eventually { query.cached(2) == "saved 2" && read == [1, 2, 3] }
    #expect(query.result?.key == 1 && query.value == "saved 1")

    query.open(2)
    #expect(query.value == "saved 2")
    query.prime([2, 3, 4])
    miss.continuation.finish()
    query.open(4)
    #expect(query.value == "saved 2")
    try await eventually { query.value == "saved 4" }
    try await Task.sleep(for: .milliseconds(40))
    #expect(query.result?.key == 4 && query.value == "saved 4")
    #expect(read.filter { $0 == 3 }.count == 1)
    query.prime([2, 3])
    try await eventually { read.filter { $0 == 3 }.count == 2 }
    #expect(read.filter { $0 == 2 }.count == 1)
}

@Test @MainActor func readingAheadTakesTurns() async throws {
    var (running, most, started) = (0, 0, [Int]())
    let query = Query<Int, Int> { key in
        started.append(key)
        running += 1
        most = max(most, running)
        try await Task.sleep(for: .milliseconds(key == 9 ? 400 : 15))
        running -= 1
        return key
    }
    query.prefetch([1, 2, 3, 4, 5, 6], atOnce: 2)
    #expect(query.cached(1) == nil)
    query.open(3)
    try await eventually { (1...6).allSatisfy { query.cached($0) == $0 } }
    #expect(most <= 3 && started.filter { $0 == 3 }.count == 1)

    query.prefetch([9, 7, 8], atOnce: 1)
    try await Task.sleep(for: .milliseconds(30))
    query.prefetch([7], atOnce: 1)
    try await eventually { query.cached(7) == 7 }
    try await Task.sleep(for: .milliseconds(40))
    #expect(query.cached(8) == nil && query.cached(9) == nil && started.filter { $0 == 8 }.isEmpty)
}

@Test @MainActor func readingAheadTellsWhatArrived() async throws {
    var arrived: [Int] = []
    let query = Query<Int, Int> { key in
        if key == 2 { throw CancellationError() }
        return key
    }
    query.prefetch([1, 2, 3], atOnce: 1) { arrived.append($0) }
    try await eventually { query.cached(3) == 3 }
    #expect(arrived == [1, 3])
}
