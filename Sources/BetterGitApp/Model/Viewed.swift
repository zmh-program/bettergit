import Foundation
import Observation

// The files that were read, each with a mark of what it changed. A file that changes again is unread again.
@MainActor @Observable final class Viewed {
    private var marks: [String: String]
    @ObservationIgnored private var order: [String]
    @ObservationIgnored private let store: UserDefaults

    init(store: UserDefaults = .standard) {
        self.store = store
        let saved = (store.array(forKey: "viewed") as? [[String]] ?? []).filter { $0.count == 2 }
        order = saved.map { $0[0] }
        marks = Dictionary(saved.map { ($0[0], $0[1]) }, uniquingKeysWith: { $1 })
    }

    // Until the change is loaded, the mark is taken at its word.
    func contains(_ block: Block) -> Bool {
        guard let kept = marks[block.id] else { return false }
        return block.mark.map { $0 == kept } ?? true
    }

    func count(in blocks: [Block]) -> Int { blocks.count(where: contains) }

    func set(_ isViewed: Bool, _ block: Block) {
        order.removeAll { $0 == block.id }
        marks[block.id] = isViewed ? block.mark : nil
        if marks[block.id] != nil { order.append(block.id) }
        if order.count > 5000 {
            for id in order.prefix(1000) { marks[id] = nil }
            order.removeFirst(1000)
        }
        store.set(order.compactMap { id in marks[id].map { [id, $0] } }, forKey: "viewed")
    }

    // Forgets the mark on a file that has changed since it was read.
    func verify(_ block: Block) {
        guard let kept = marks[block.id], let mark = block.mark, mark != kept else { return }
        set(false, block)
    }
}
