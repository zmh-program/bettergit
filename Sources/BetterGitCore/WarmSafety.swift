import Darwin
import Foundation

enum WarmBudget {
    static let limit = 500_000
    static let exceeded = ReaderError("Automatic review stopped at its CNY 0.50 budget.")
    static let unavailable = ReaderError("Agent needs verified API usage for automatic reviews.")

    // All amounts are micro-yuan. Bound one request at peak Flash prices, allowing for harness overhead.
    static func reserve(bytes: Int, spent: Int) throws -> Int {
        guard DSH.model == "deepseek-flash", (0...140_000).contains(bytes), (0..<limit).contains(spent)
        else { throw exceeded }
        let total = spent + 2 * (bytes + 8192) + 8 * 8192
        guard total < limit else { throw exceeded }
        return total
    }

    static func charge(before: Insight.Usage?, after: Insight.Usage?) throws -> Int {
        guard let after, after.model == DSH.model else { throw unavailable }
        let input = after.input - (before?.input ?? 0)
        let hit = after.hit - (before?.hit ?? 0)
        let output = after.output - (before?.output ?? 0)
        guard input > 0, hit >= 0, hit <= input, output > 0 else { throw unavailable }
        return 2 * (input - hit) + (hit + 24) / 25 + 8 * output
    }
}

extension Reader {
    func meteredWarm(
        _ prompt: String, key: String, previousKeys: [String] = [],
        ask: @escaping @Sendable (String) async throws -> String
    ) async throws -> String {
        try Task.checkCancellation()
        let ledger = "warm/cost/" + key
        let spent: Int =
            store.get(ledger)
            ?? previousKeys.reduce(0) { total, old in
                total + min(WarmBudget.limit, max(0, store.get("warm/cost/" + old) ?? 0))
            }
        let reserved = try WarmBudget.reserve(bytes: prompt.utf8.count, spent: spent)
        guard let meter = DSH.meter, store.put(ledger, reserved) else { throw WarmBudget.unavailable }
        let before = meter.value
        // Keep the full reservation on interruption or missing usage, including across app launches.
        let result: Result<String, Error>
        do { result = .success(try await ask(prompt)) } catch { result = .failure(error) }
        guard let actual = try? WarmBudget.charge(before: before, after: meter.value) else {
            if case .failure(let error) = result { throw error }
            throw WarmBudget.unavailable
        }
        guard store.put(ledger, spent + actual) else { throw WarmBudget.unavailable }
        guard spent + actual < WarmBudget.limit else { throw WarmBudget.exceeded }
        return try result.get()
    }

    // Keep the descriptor open through ref verification and SQLite publication in both the app and CLI.
    func warmLock(_ key: String) async throws -> Int32 {
        let name = key.replacingOccurrences(of: "/", with: "-") + ".lock"
        let path = store.root.appendingPathComponent(name).path
        let failure = ReaderError("Could not coordinate this review with another Better Git process.")
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw failure }
        do {
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK || errno == EINTR else { throw failure }
                try await Task.sleep(for: .milliseconds(80))
            }
            try Task.checkCancellation()
            return fd
        } catch {
            close(fd)
            throw error
        }
    }
}
