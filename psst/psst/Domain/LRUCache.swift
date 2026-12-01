//
//  LRUCache.swift
//  psst
//

import Foundation

// A dictionary that holds at most `capacity` entries: adding one more drops the one used longest ago.
// Reading an entry counts as using it. Eviction scans the entries, which is fine at the sizes used
// here (FocusMonitor keeps 500).
nonisolated struct LRUCache<Key: Hashable, Value> {
    let capacity: Int
    private var entries: [Key: Entry] = [:]
    private var clock: UInt64 = 0

    private struct Entry {
        var value: Value
        var used: UInt64
    }

    init(capacity: Int) {
        precondition(capacity > 0, "An LRU cache needs room for at least one entry")
        self.capacity = capacity
    }

    var count: Int { entries.count }

    // The value, marked as just used.
    mutating func value(for key: Key) -> Value? {
        guard entries[key] != nil else { return nil }
        clock += 1
        entries[key]?.used = clock
        return entries[key]?.value
    }

    // The value, without counting as a use.
    func peek(_ key: Key) -> Value? {
        entries[key]?.value
    }

    mutating func insert(_ value: Value, for key: Key) {
        clock += 1
        if entries[key] == nil, entries.count >= capacity,
           let oldest = entries.min(by: { $0.value.used < $1.value.used })?.key {
            entries[oldest] = nil
        }
        entries[key] = Entry(value: value, used: clock)
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}

nonisolated extension LRUCache: Sendable where Key: Sendable, Value: Sendable {}
