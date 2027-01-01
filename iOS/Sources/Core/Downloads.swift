import Foundation

// Saves pull requests before they are opened, to read them without a connection. It makes way while a reader loads and
// goes on with the rest afterwards.
@MainActor
final class Downloads {
    static let limit = 10
    static let width = 2

    private var reader: Reading?
    private var queue: [Pull] = []
    private var active: [Pull] = []
    private var budget = 0
    private var holds = 0
    private var job: Task<Void, Never>?
    private var stamp = UUID()
    // What was saved since the launch, by the change it was saved with. Asking the disk again would read all of it.
    private var saved: [PullID: Date] = [:]

    var isIdle: Bool { queue.isEmpty && active.isEmpty }

    // The newest list takes the place of what is left of the one before.
    func run(_ pulls: [Pull], with reader: Reading) {
        halt()
        self.reader = reader
        queue = pulls.filter { pull in saved[pull.id].map { $0 < pull.updated } ?? true }
        budget = Self.limit
        begin()
    }

    // Everything is forgotten, as the next one can be somebody else.
    func stop() {
        halt()
        (reader, queue, saved) = (nil, [], [:])
    }

    func hold() {
        holds += 1
        if holds == 1 { halt() }
    }

    func release() {
        holds -= 1
        begin()
    }

    private func begin() {
        guard holds == 0, job == nil, !queue.isEmpty, let reader else { return }
        job = Task { [stamp] in
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<Self.width { group.addTask { await self.work(stamp, reader) } }
            }
            guard self.stamp == stamp else { return }
            // Whatever is left was too much for one time. The next list has it again.
            (job, queue) = (nil, [])
        }
    }

    // What had begun is not lost. It goes first the next time.
    private func halt() {
        job?.cancel()
        job = nil
        stamp = UUID()
        queue.insert(contentsOf: active, at: 0)
        budget += active.count
        active = []
    }

    private func work(_ stamp: UUID, _ reader: Reading) async {
        while self.stamp == stamp, budget > 0, !queue.isEmpty {
            let pull = queue.removeFirst()
            active.append(pull)
            budget -= 1
            var isSaved = await reader.cached(pull.id)?.isCurrent(pull) == true
            guard self.stamp == stamp else { return }
            if isSaved {
                budget += 1
            } else {
                do {
                    try await reader.download(pull.id)
                    isSaved = true
                } catch ReaderError.offline, ReaderError.rejected {
                    // The others would fail in the same way.
                    if self.stamp == stamp { queue = [] }
                } catch {}
                guard self.stamp == stamp else { return }
            }
            active.removeAll { $0.id == pull.id }
            if isSaved { saved[pull.id] = pull.updated }
        }
    }
}

extension Edition {
    fileprivate func isCurrent(_ listed: Pull) -> Bool {
        pull.updated >= listed.updated && changes.warnings.isEmpty && comments.warnings.isEmpty
    }
}

extension Reading {
    // The same that a reader would have saved, without a trace of having been opened.
    fileprivate func download(_ id: PullID) async throws {
        let metadata = try await service.pull(id)
        let next = try await fetch(id, previous: await cached(id), metadata: metadata)
        try Task.checkCancellation()
        try await disk.save(next, key: Self.reviewKey(id), scope: scope)
    }
}
