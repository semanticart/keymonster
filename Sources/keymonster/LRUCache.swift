import Foundation

/// Fixed-capacity LRU cache keyed by `Key`. Supports optional values cleanly
/// via `contains(_:)` so callers can store negative cache hits (`nil`).
struct LRUCache<Key: Hashable, Value> {
    let capacity: Int
    private var values: [Key: Value] = [:]
    private var order: [Key] = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    var count: Int { values.count }

    /// Snapshot of currently cached key-value pairs without altering recency.
    var snapshot: [Key: Value] { values }

    func contains(_ key: Key) -> Bool {
        values.index(forKey: key) != nil
    }

    mutating func value(forKey key: Key) -> Value? {
        guard let value = values[key] else { return nil }
        touch(key)
        return value
    }

    mutating func set(_ value: Value, forKey key: Key) {
        let existed = values.index(forKey: key) != nil
        values[key] = value
        if existed {
            touch(key)
            return
        }
        order.append(key)
        while order.count > capacity {
            let evicted = order.removeFirst()
            values.removeValue(forKey: evicted)
        }
    }

    @discardableResult
    mutating func removeValue(forKey key: Key) -> Value? {
        order.removeAll { $0 == key }
        return values.removeValue(forKey: key)
    }

    mutating func removeAll() {
        values.removeAll()
        order.removeAll()
    }

    private mutating func touch(_ key: Key) {
        if order.last == key { return }
        order.removeAll { $0 == key }
        order.append(key)
    }
}

extension LRUCache: Sendable where Key: Sendable, Value: Sendable {}
