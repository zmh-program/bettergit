import Foundation
import Observation

@MainActor @Observable
final class Query<Key: Hashable & Sendable, Value: Sendable> {
    struct Result {
        let key: Key
        var value: Value?
        var failure: String?
    }

    private(set) var result: Result?
    private(set) var key: Key?
    private(set) var isLoading = false

    var value: Value? { result?.value }

    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let capacity: Int
    @ObservationIgnored private let isFinal: (Key) -> Bool
    @ObservationIgnored private let isRevision: (Key, Key) -> Bool
    @ObservationIgnored private let seed: (@MainActor (Key) async -> Value?)?
    @ObservationIgnored private let fetch: @MainActor (Key) async throws -> Value
    @ObservationIgnored private let isSame: (Value, Value) -> Bool
    @ObservationIgnored private var cache: [Key: Value] = [:]
    @ObservationIgnored private var recent: [Key] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var placeholder: Task<Void, any Error>?
    @ObservationIgnored private var ahead: [Key: Task<Void, Never>] = [:]
    @ObservationIgnored private var waiting: [Key] = []
    @ObservationIgnored private var limit = Int.max
    @ObservationIgnored private var arrival: ((Key) -> Void)?
    @ObservationIgnored private var primed: Set<Key> = []

    init(
        patience: Duration = .milliseconds(200), capacity: Int = 32, isFinal: @escaping (Key) -> Bool = { _ in false },
        isRevision: @escaping (Key, Key) -> Bool = { _, _ in false },
        isSame: @escaping (Value, Value) -> Bool = { _, _ in false }, seed: (@MainActor (Key) async -> Value?)? = nil,
        fetch: @escaping @MainActor (Key) async throws -> Value
    ) {
        self.patience = patience
        self.capacity = capacity
        self.isFinal = isFinal
        self.isRevision = isRevision
        self.isSame = isSame
        self.seed = seed
        self.fetch = fetch
    }

    func open(_ key: Key) {
        guard self.key != key || (!isLoading && !isFinal(key)) || result?.failure != nil else { return }
        self.key = key
        load(key)
    }

    func refresh() {
        guard let key else { return }
        load(key)
    }

    func close() {
        stop()
        key = nil
        result = nil
    }

    func cached(_ key: Key) -> Value? { cache[key] }

    func settle() async { await task?.value }

    // Reads what was saved for keys that may be opened next, so each has something to show in its first frame.
    // A key with nothing saved yet is asked about again the next time.
    func prime(_ keys: [Key]) {
        guard let seed else { return }
        let due = keys.filter { cache[$0] == nil && primed.insert($0).inserted }
        guard !due.isEmpty else { return }
        Task { [weak self] in
            for key in due {
                let value = await seed(key)
                guard let self else { return }
                guard let value else {
                    primed.remove(key)
                    continue
                }
                guard cache[key] == nil else { continue }
                if self.key == key { present(value, for: key) } else { store(value, for: key) }
            }
        }
    }

    // Fetches ahead of the reader, a few keys at a time, and tells which ones arrived. Keys that are no longer asked
    // for are given up.
    func prefetch(_ keys: [Key], atOnce limit: Int = .max, then arrival: ((Key) -> Void)? = nil) {
        self.limit = limit
        self.arrival = arrival
        for (key, task) in ahead where !keys.contains(key) {
            task.cancel()
            ahead[key] = nil
        }
        waiting = keys.filter { cache[$0] == nil && ahead[$0] == nil && $0 != self.key }
        advance()
    }

    private func advance() {
        while ahead.count < limit, !waiting.isEmpty {
            let key = waiting.removeFirst()
            ahead[key] = Task(priority: .utility) { [weak self, fetch] in
                let value = try? await fetch(key)
                guard !Task.isCancelled, let self else { return }
                ahead[key] = nil
                if let value {
                    store(value, for: key)
                    arrival?(key)
                }
                advance()
            }
        }
    }

    func update(_ value: Value, for key: Key) {
        store(value, for: key)
        if self.key == key { result = Result(key: key, value: value) }
    }

    private func load(_ key: Key) {
        stop()
        ahead.removeValue(forKey: key)?.cancel()
        waiting.removeAll { $0 == key }
        advance()
        if let value = cache[key] {
            present(value, for: key)
            if isFinal(key) { return }
        }
        isLoading = true
        placeholder = Task {
            try await Task.sleep(for: patience)
            try Task.checkCancellation()
            if let shown = result, shown.value != nil, shown.key == key || isRevision(shown.key, key) { return }
            result = Result(key: key)
        }
        task = Task {
            if cache[key] == nil, let seed, let value = await seed(key) {
                guard !Task.isCancelled else { return }
                present(value, for: key)
            }
            do {
                let value = try await fetch(key)
                guard !Task.isCancelled else { return }
                present(value, for: key)
            } catch {
                guard !Task.isCancelled else { return }
                let value = result?.key == key ? result?.value : nil
                result = Result(
                    key: key, value: value,
                    failure: error is CancellationError ? "The request was interrupted." : error.localizedDescription)
            }
            stop()
        }
    }

    // A cancelled request can keep running for a while, so its placeholder is stopped separately.
    private func stop() {
        task?.cancel()
        placeholder?.cancel()
        isLoading = false
    }

    private func present(_ value: Value, for key: Key) {
        store(value, for: key)
        if let result, result.key == key, result.failure == nil, let current = result.value, isSame(current, value) {
            return
        }
        result = Result(key: key, value: value)
    }

    private func store(_ value: Value, for key: Key) {
        cache[key] = value
        recent.removeAll { $0 == key }
        recent.append(key)
        if recent.count > capacity {
            let oldest = recent.removeFirst()
            cache[oldest] = nil
            primed.remove(oldest)
        }
    }
}
