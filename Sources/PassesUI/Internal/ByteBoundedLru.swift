import Foundation

/// Least-recently-used map whose entries' weights, as `weigh` gives them, total at most `maxBytes`.
/// An entry heavier than `maxBytes` is not kept. Safe to call from any thread.
final class ByteBoundedLru<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    private final class Node {
        let key: Key
        let value: Value
        let weight: Int
        // Towards the least and the most recently used end.
        unowned(unsafe) var older: Node?
        unowned(unsafe) var newer: Node?

        init(key: Key, value: Value, weight: Int) {
            self.key = key
            self.value = value
            self.weight = weight
        }
    }

    private let maxBytes: Int
    private let weigh: @Sendable (Key, Value) -> Int
    private let lock = NSLock()
    // The one strong reference to each node.
    private var nodes: [Key: Node] = [:]
    private unowned(unsafe) var oldest: Node?
    private unowned(unsafe) var newest: Node?
    private var totalBytes = 0
    private var clears = 0

    init(maxBytes: Int, weigh: @escaping @Sendable (Key, Value) -> Int) {
        precondition(maxBytes > 0, "maxBytes must be positive, was \(maxBytes)")
        self.maxBytes = maxBytes
        self.weigh = weigh
    }

    var bytes: Int { locked { totalBytes } }

    /// Advanced by `clear`, so a value computed from before a clear is not kept after it.
    var generation: Int { locked { clears } }

    func value(for key: Key) -> Value? { locked { use(key) } }

    /// Returns the value already held for `key`, else keeps `value` unless `clear` ran since `generation`.
    func putIfAbsent(_ value: Value, for key: Key, since generation: Int) -> Value? {
        let weight = weigh(key, value)
        return locked {
            if let held = use(key) { return held }
            guard generation == clears, weight <= maxBytes else { return nil }
            let node = Node(key: key, value: value, weight: weight)
            nodes[key] = node
            append(node)
            totalBytes += weight
            while totalBytes > maxBytes, let eldest = oldest {
                unlink(eldest)
                totalBytes -= eldest.weight
                let key = eldest.key
                nodes[key] = nil
            }
            return nil
        }
    }

    func clear() {
        locked {
            oldest = nil
            newest = nil
            nodes = [:]
            totalBytes = 0
            clears += 1
        }
    }

    // The functions below run with the lock held.

    private func use(_ key: Key) -> Value? {
        guard let node = nodes[key] else { return nil }
        unlink(node)
        append(node)
        return node.value
    }

    private func append(_ node: Node) {
        node.older = newest
        node.newer = nil
        newest?.newer = node
        newest = node
        if oldest == nil { oldest = node }
    }

    private func unlink(_ node: Node) {
        node.older?.newer = node.newer
        node.newer?.older = node.older
        if oldest === node { oldest = node.newer }
        if newest === node { newest = node.older }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
