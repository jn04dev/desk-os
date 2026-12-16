import Foundation
import os

/// Snapshot of `BoundedLRUCache` utilization and hit/miss counters.
public struct BoundedLRUCacheStats: Equatable, Sendable {
    public let count: Int
    public let totalCost: Int
    public let hits: Int
    public let misses: Int
    public let evictions: Int

    public init(count: Int, totalCost: Int, hits: Int, misses: Int, evictions: Int) {
        self.count = count
        self.totalCost = totalCost
        self.hits = hits
        self.misses = misses
        self.evictions = evictions
    }
}

/// Thread-safe, O(1) bounded LRU cache supporting both maximum entry count and maximum total cost.
///
/// Backed by an index-based doubly-linked arena protected by `OSAllocatedUnfairLock` so lookups,
/// insertions, promotions, and evictions run in O(1) with zero ARC reference cycles.
/// Suitable for caching parsed `[MarkdownBlock]` arrays in `DeskCore` and styled `AttributedString`
/// runs in `DeskApp` / `DeskMacApp`.
public final class BoundedLRUCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private struct Slot {
        var key: Key
        var value: Value
        var cost: Int
        var prev: Int?
        var next: Int?
    }

    private struct Storage {
        var slots: [Slot?] = []
        var freeIndices: [Int] = []
        var indexByKey: [Key: Int] = [:]
        var head: Int?
        var tail: Int?
        var totalCost: Int = 0
        var hits: Int = 0
        var misses: Int = 0
        var evictions: Int = 0
        let maxEntries: Int
        let maxTotalCost: Int

        init(maxEntries: Int, maxTotalCost: Int) {
            self.maxEntries = max(1, maxEntries)
            self.maxTotalCost = max(1, maxTotalCost)
        }

        mutating func value(forKey key: Key) -> Value? {
            guard let idx = indexByKey[key], let slot = slots[idx] else {
                misses &+= 1
                return nil
            }
            hits &+= 1
            moveToHead(idx)
            return slot.value
        }

        mutating func insert(_ value: Value, forKey key: Key, cost rawCost: Int) {
            let cost = max(0, rawCost)

            // Reject single oversized entries so one huge document never wipes the entire cache.
            if cost > maxTotalCost {
                removeValue(forKey: key)
                return
            }

            if let existingIdx = indexByKey[key], var slot = slots[existingIdx] {
                totalCost = max(0, totalCost - slot.cost) + cost
                slot.value = value
                slot.cost = cost
                slots[existingIdx] = slot
                moveToHead(existingIdx)
                evictIfNeeded()
                return
            }

            let idx: Int
            let newSlot = Slot(key: key, value: value, cost: cost, prev: nil, next: head)
            if let recycled = freeIndices.popLast() {
                idx = recycled
                slots[idx] = newSlot
            } else {
                idx = slots.count
                slots.append(newSlot)
            }

            if let currentHead = head {
                slots[currentHead]?.prev = idx
            } else {
                tail = idx
            }
            head = idx
            indexByKey[key] = idx
            totalCost += cost
            evictIfNeeded()
        }

        mutating func removeValue(forKey key: Key) {
            guard let idx = indexByKey.removeValue(forKey: key) else { return }
            unlinkAndFree(idx)
        }

        mutating func removeAll() {
            slots.removeAll(keepingCapacity: false)
            freeIndices.removeAll(keepingCapacity: false)
            indexByKey.removeAll(keepingCapacity: false)
            head = nil
            tail = nil
            totalCost = 0
        }

        private mutating func moveToHead(_ idx: Int) {
            guard head != idx, let slot = slots[idx] else { return }
            let prevIdx = slot.prev
            let nextIdx = slot.next

            if let prevIdx {
                slots[prevIdx]?.next = nextIdx
            }
            if let nextIdx {
                slots[nextIdx]?.prev = prevIdx
            } else {
                tail = prevIdx
            }

            slots[idx]?.prev = nil
            slots[idx]?.next = head
            if let oldHead = head {
                slots[oldHead]?.prev = idx
            } else {
                tail = idx
            }
            head = idx
        }

        private mutating func evictIfNeeded() {
            while (indexByKey.count > maxEntries || totalCost > maxTotalCost), let lruIdx = tail {
                if let key = slots[lruIdx]?.key {
                    indexByKey.removeValue(forKey: key)
                }
                unlinkAndFree(lruIdx)
                evictions &+= 1
            }
        }

        private mutating func unlinkAndFree(_ idx: Int) {
            guard let slot = slots[idx] else { return }
            totalCost = max(0, totalCost - slot.cost)
            let prevIdx = slot.prev
            let nextIdx = slot.next

            if let prevIdx {
                slots[prevIdx]?.next = nextIdx
            } else {
                head = nextIdx
            }
            if let nextIdx {
                slots[nextIdx]?.prev = prevIdx
            } else {
                tail = prevIdx
            }

            slots[idx] = nil
            freeIndices.append(idx)
        }
    }

    private let lock: OSAllocatedUnfairLock<Storage>

    public let maxEntries: Int
    public let maxTotalCost: Int

    public init(maxEntries: Int = 512, maxTotalCost: Int = 4 * 1024 * 1024) {
        let clampedEntries = max(1, maxEntries)
        let clampedCost = max(1, maxTotalCost)
        self.maxEntries = clampedEntries
        self.maxTotalCost = clampedCost
        self.lock = OSAllocatedUnfairLock(
            initialState: Storage(maxEntries: clampedEntries, maxTotalCost: clampedCost)
        )
    }

    public func value(forKey key: Key) -> Value? {
        lock.withLock { $0.value(forKey: key) }
    }

    public func insert(_ value: Value, forKey key: Key, cost: Int = 1) {
        lock.withLock { $0.insert(value, forKey: key, cost: cost) }
    }

    /// Returns the cached value for `key` if present, otherwise computes it outside the lock,
    /// inserts it into the cache, and returns it.
    public func getOrInsert(_ key: Key, cost: Int = 1, compute: () -> Value) -> Value {
        if let existing = value(forKey: key) {
            return existing
        }
        let computed = compute()
        insert(computed, forKey: key, cost: cost)
        return computed
    }

    public func removeValue(forKey key: Key) {
        lock.withLock { $0.removeValue(forKey: key) }
    }

    public func removeAll() {
        lock.withLock { $0.removeAll() }
    }

    public var count: Int {
        lock.withLock { $0.indexByKey.count }
    }

    public var totalCost: Int {
        lock.withLock { $0.totalCost }
    }

    public var stats: BoundedLRUCacheStats {
        lock.withLock {
            BoundedLRUCacheStats(
                count: $0.indexByKey.count,
                totalCost: $0.totalCost,
                hits: $0.hits,
                misses: $0.misses,
                evictions: $0.evictions
            )
        }
    }
}

/// Thread-safe bounded LRU cache for parsed `[MarkdownBlock]` ASTs keyed by raw Markdown text.
///
/// Defaults to 512 entries and 4 MB total UTF-8 byte cost so active Space feeds (<= 150 items each)
/// remain hot across re-renders without unbounded memory growth.
public final class MarkdownBlockCache: Sendable {
    public static let defaultMaxEntries: Int = 512
    public static let defaultMaxTotalBytes: Int = 4 * 1024 * 1024

    public static let shared = MarkdownBlockCache()

    private let cache: BoundedLRUCache<String, [MarkdownBlock]>

    public init(
        maxEntries: Int = defaultMaxEntries,
        maxTotalBytes: Int = defaultMaxTotalBytes
    ) {
        self.cache = BoundedLRUCache(maxEntries: maxEntries, maxTotalCost: maxTotalBytes)
    }

    public func blocks(for text: String) -> [MarkdownBlock] {
        guard !text.isEmpty else { return [] }
        let byteCost = max(1, text.utf8.count)
        return cache.getOrInsert(text, cost: byteCost) {
            MarkdownBlockParser.parse(text)
        }
    }

    /// Cached blocks for `text`, without parsing or inserting on a miss.
    public func cachedBlocks(for text: String) -> [MarkdownBlock]? {
        guard !text.isEmpty else { return [] }
        return cache.value(forKey: text)
    }

    /// Stores blocks already parsed elsewhere (a streamed reply's final text, parsed incrementally).
    /// Only final texts belong here: a streaming row never inserts its intermediate texts.
    public func insert(_ blocks: [MarkdownBlock], for text: String) {
        guard !text.isEmpty else { return }
        cache.insert(blocks, forKey: text, cost: max(1, text.utf8.count))
    }

    public func removeAll() {
        cache.removeAll()
    }

    public var count: Int { cache.count }
    public var totalBytes: Int { cache.totalCost }
    public var stats: BoundedLRUCacheStats { cache.stats }
}

public extension MarkdownBlockParser {
    /// Parses Markdown text via the shared bounded LRU `MarkdownBlockCache`.
    static func parseCached(_ input: String) -> [MarkdownBlock] {
        MarkdownBlockCache.shared.blocks(for: input)
    }
}
