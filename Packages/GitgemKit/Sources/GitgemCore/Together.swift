import Foundation

/// Does something for each of many, only a few at a time.
@MainActor
func each<Item: Sendable>(_ items: [Item], atOnce limit: Int, _ work: @escaping @MainActor (Item) async -> Void) async {
    guard !items.isEmpty, !Task.isCancelled else { return }
    let limit = max(1, limit)
    var rest = items[...]
    await withTaskGroup(of: Void.self) { group in
        for item in items.prefix(limit) { group.addTask { await work(item) } }
        rest = rest.dropFirst(limit)
        while await group.next() != nil {
            if !Task.isCancelled, let item = rest.popFirst() { group.addTask { await work(item) } }
        }
    }
}

/// What `work` makes of each, all of them at the same time and in no particular order.
func gather<Item: Sendable, Value: Sendable>(_ items: some Sequence<Item>, _ work: @escaping @Sendable (Item) async -> Value) async -> [Value] {
    await withTaskGroup(of: Value.self) { group in
        for item in items { group.addTask { await work(item) } }
        var values: [Value] = []
        for await value in group { values.append(value) }
        return values
    }
}
