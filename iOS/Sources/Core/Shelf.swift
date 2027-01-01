import Foundation

// What was open a moment ago, so going back to it takes no time.
@MainActor
final class Shelf {
    private var items: [(key: AnyHashable, item: AnyObject)] = []
    private let limit: Int

    init(limit: Int = 16) { self.limit = limit }

    func take<Item: AnyObject>(_ key: some Hashable, _ make: () -> Item) -> Item {
        let key = AnyHashable([AnyHashable(ObjectIdentifier(Item.self)), AnyHashable(key)])
        let place = items.firstIndex { $0.key == key }
        let item = place.flatMap { items.remove(at: $0).item as? Item } ?? make()
        items.append((key, item))
        if items.count > limit { items.removeFirst(items.count - limit) }
        return item
    }

    func clear() { items = [] }
}
