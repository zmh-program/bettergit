import Foundation
import Testing

@testable import BetterGitCore

private actor Counter {
    var starts = 0
    func load() async throws -> Int {
        starts += 1
        try await Task.sleep(for: .milliseconds(150))
        return starts
    }
}

@Test func closingOneReaderKeepsTheOtherLive() async throws {
    let counter = Counter()
    let shared = SharedReads<Int>()
    let left = Task { try await shared.value("query") { try await counter.load() } }
    let right = Task { try await shared.value("query") { try await counter.load() } }
    try await Task.sleep(for: .milliseconds(50))
    left.cancel()
    await #expect(throws: CancellationError.self) { try await left.value }
    #expect(try await right.value == 1)
    #expect(try await shared.value("query") { try await counter.load() } == 2)
}

@Test func closingAllReadersCancelsTheRequest() async throws {
    let shared = SharedReads<Int>()
    let pending = Task {
        try await shared.value("query") {
            try await Task.sleep(for: .seconds(5))
            return 1
        }
    }
    try await Task.sleep(for: .milliseconds(30))
    let start = ContinuousClock.now
    pending.cancel()
    await #expect(throws: CancellationError.self) { try await pending.value }
    #expect(start.duration(to: .now) < .seconds(1))
    #expect(try await shared.value("query") { 2 } == 2)
}

@Test func cancelledReaderReturnsWhileAnotherReaderStillNeedsTheResult() async throws {
    let shared = SharedReads<Int>()
    let live = Task {
        try await shared.value("same") {
            try await Task.sleep(for: .milliseconds(850))
            return 7
        }
    }
    try await Task.sleep(for: .milliseconds(40))
    let stale = Task { try await shared.value("same") { 9 } }
    try await Task.sleep(for: .milliseconds(40))
    let start = ContinuousClock.now
    stale.cancel()
    await #expect(throws: CancellationError.self) { try await stale.value }
    #expect(start.duration(to: .now) < .milliseconds(350))
    #expect(try await live.value == 7)
}

@Test func cancelledRequestCannotCompleteItsReplacement() async throws {
    let shared = SharedReads<Int>()
    let obsolete = Task {
        try await shared.value("same") {
            do {
                try await Task.sleep(for: .seconds(4))
            } catch {
                await Task.detached { try? await Task.sleep(for: .milliseconds(40)) }.value
            }
            return 1
        }
    }
    try await Task.sleep(for: .milliseconds(50))
    obsolete.cancel()
    await #expect(throws: CancellationError.self) { try await obsolete.value }
    let fresh = try await shared.value("same") {
        try await Task.sleep(for: .milliseconds(120))
        return 2
    }
    #expect(fresh == 2)
}

@Test func onlySuccessfulImmutableReadsCanBeReused() async throws {
    let shared = SharedReads<Int>(capacity: 8)
    await #expect(throws: ReaderError.self) {
        try await shared.value("sha") { throw ReaderError("Missing objects") }
    }
    #expect(try await shared.value("sha") { 101 } == 101)
    #expect(try await shared.value("sha") { 202 } == 101)
    #expect(try await shared.value("another") { 202 } == 202)
}
