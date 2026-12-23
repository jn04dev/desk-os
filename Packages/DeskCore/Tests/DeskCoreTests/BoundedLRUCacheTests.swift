import Foundation
import Testing
@testable import DeskCore

@Suite("BoundedLRUCache")
struct BoundedLRUCacheTests {
    @Test("BoundedLRUCache enforces maxEntries with true LRU promotion order")
    func lruEntryEvictionOrder() {
        let cache = BoundedLRUCache<String, Int>(maxEntries: 3, maxTotalCost: 100)
        cache.insert(1, forKey: "a", cost: 1)
        cache.insert(2, forKey: "b", cost: 1)
        cache.insert(3, forKey: "c", cost: 1)

        // Touch "a" so "b" becomes the least recently used.
        #expect(cache.value(forKey: "a") == 1)

        // Inserting "d" must evict "b", keeping "a", "c", "d".
        cache.insert(4, forKey: "d", cost: 1)
        #expect(cache.count == 3)
        #expect(cache.value(forKey: "b") == nil)
        #expect(cache.value(forKey: "a") == 1)
        #expect(cache.value(forKey: "c") == 3)
        #expect(cache.value(forKey: "d") == 4)
        #expect(cache.stats.evictions == 1)
    }

    @Test("BoundedLRUCache enforces maxTotalCost and rejects oversized single entries without wiping cache")
    func lruCostEvictionAndOversizedRejection() {
        let cache = BoundedLRUCache<String, String>(maxEntries: 10, maxTotalCost: 100)
        cache.insert("first", forKey: "k1", cost: 40)
        cache.insert("second", forKey: "k2", cost: 40)
        #expect(cache.totalCost == 80)

        // Adding a 35-cost entry exceeds 100 -> evicts LRU "k1", keeping "k2" + "k3" (cost 75).
        cache.insert("third", forKey: "k3", cost: 35)
        #expect(cache.value(forKey: "k1") == nil)
        #expect(cache.value(forKey: "k2") == "second")
        #expect(cache.value(forKey: "k3") == "third")
        #expect(cache.totalCost == 75)

        // Updating existing key adjusts totalCost accurately.
        cache.insert("second-bigger", forKey: "k2", cost: 60)
        #expect(cache.totalCost == 95)

        // Single item exceeding maxTotalCost (101 > 100) is NOT cached and does NOT wipe existing entries.
        cache.insert("huge", forKey: "kHuge", cost: 101)
        #expect(cache.value(forKey: "kHuge") == nil)
        #expect(cache.value(forKey: "k2") == "second-bigger")
        #expect(cache.value(forKey: "k3") == "third")
        #expect(cache.count == 2)
    }

    @Test("BoundedLRUCache is safe under concurrent reads and writes")
    func concurrentAccessSafety() async {
        let cache = BoundedLRUCache<Int, Int>(maxEntries: 64, maxTotalCost: 1024)
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for i in 0..<200 {
                        let key = (worker * 31 + i) % 128
                        _ = cache.getOrInsert(key, cost: 4) { key * 2 }
                        if i % 17 == 0 {
                            cache.removeValue(forKey: (key + 5) % 128)
                        }
                    }
                }
            }
        }
        #expect(cache.count <= 64)
        #expect(cache.totalCost <= 1024)
    }
}
