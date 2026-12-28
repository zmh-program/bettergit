import Foundation

actor SharedReads<Value: Sendable> {
    private struct Pending {
        let generation: UUID
        let task: Task<Void, Never>
        var readers: [UUID: CheckedContinuation<Value, Error>]
    }

    private final class Box {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private var pending = [String: Pending]()
    private let cache: NSCache<NSString, Box>?

    private let cost: @Sendable (Value) -> Int

    init(capacity: Int = 0, bytes: Int = 0, cost: @escaping @Sendable (Value) -> Int = { _ in 0 }) {
        self.cost = cost
        cache = capacity > 0 ? NSCache() : nil
        cache?.countLimit = capacity
        cache?.totalCostLimit = bytes
    }

    func value(_ key: String, load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        if let hit = cache?.object(forKey: key as NSString) { return hit.value }
        let id = UUID()
        let value: Value = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if pending[key] == nil {
                    let task = Task {
                        do {
                            finish(key, id, .success(try await load()))
                        } catch {
                            finish(key, id, .failure(error))
                        }
                    }
                    pending[key] = Pending(generation: id, task: task, readers: [:])
                }
                pending[key]?.readers[id] = continuation
            }
        } onCancel: {
            Task { await self.leave(key, id) }
        }
        try Task.checkCancellation()
        return value
    }

    private func finish(_ key: String, _ generation: UUID, _ result: Result<Value, Error>) {
        guard pending[key]?.generation == generation, let batch = pending.removeValue(forKey: key) else { return }
        if case .success(let value) = result {
            cache?.setObject(Box(value), forKey: key as NSString, cost: cost(value))
        }
        for reader in batch.readers.values { reader.resume(with: result) }
    }

    private func leave(_ key: String, _ id: UUID) {
        guard let reader = pending[key]?.readers.removeValue(forKey: id) else { return }
        if pending[key]?.readers.isEmpty == true { pending.removeValue(forKey: key)?.task.cancel() }
        reader.resume(throwing: CancellationError())
    }
}
