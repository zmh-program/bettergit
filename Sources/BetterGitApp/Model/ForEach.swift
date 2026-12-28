// Results that workers put aside until all of them are in.
@MainActor final class Gathered<Value> {
    var values: [String: Value] = [:]
}

extension Array where Element: Sendable {
    // Workers store their own results. Optimized Swift 6.4 builds end a task group early, and then crash, when a child
    // returns a tuple that contains a Result.
    @MainActor
    func forEach(atOnce limit: Int, _ work: @escaping @MainActor (Element) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            for (index, element) in enumerated() {
                if index >= limit { await group.next() }
                guard !Task.isCancelled else { return }
                group.addTask { await work(element) }
            }
        }
    }
}
