import Foundation
import Testing
@testable import DeskCore

@Suite("BoundedLRUCache & MarkdownBlockCache")
struct MarkdownBlockCacheTests {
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

    @Test("MarkdownBlockCache caches parsed blocks, matches MarkdownBlockParser.parse, and bounds memory")
    func markdownBlockCacheBehavior() {
        let cache = MarkdownBlockCache(maxEntries: 4, maxTotalBytes: 256)
        let sample = """
        # Heading

        - Item **one**
        - Item `two`

        ```swift
        let x = 42
        ```
        """

        // Empty input returns empty without populating cache.
        #expect(cache.blocks(for: "") == [])
        #expect(cache.count == 0)

        let parsed = cache.blocks(for: sample)
        #expect(parsed == MarkdownBlockParser.parse(sample))
        #expect(cache.stats.misses == 1)
        #expect(cache.stats.hits == 0)

        // Second lookup is a cache hit.
        let cached = cache.blocks(for: sample)
        #expect(cached == parsed)
        #expect(cache.stats.hits == 1)

        // Exceeding entry/byte budget evicts old entries cleanly.
        for i in 0..<10 {
            _ = cache.blocks(for: "Paragraph number \(i) with some extra text for byte accounting.")
        }
        #expect(cache.count <= 4)
        #expect(cache.totalBytes <= 256)

        cache.removeAll()
        #expect(cache.count == 0)
        #expect(cache.totalBytes == 0)
    }

    @Test("MarkdownBlockParser.parseCached returns identical AST via shared cache")
    func sharedParseCached() {
        MarkdownBlockCache.shared.removeAll()
        let input = "## Shared Cache\n\nHello **world**."
        let first = MarkdownBlockParser.parseCached(input)
        let second = MarkdownBlockParser.parseCached(input)
        #expect(first == MarkdownBlockParser.parse(input))
        #expect(second == first)
        #expect(MarkdownBlockCache.shared.count >= 1)
        MarkdownBlockCache.shared.removeAll()
    }
}
