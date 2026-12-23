import Foundation
import Testing
@testable import DeskCore

/// Finished Feed messages keep their styled text and measured sizes across Space switches.
@Suite("Finished Feed text store")
@MainActor
struct FeedFinishedTextStoreTests {
    private static func key(_ text: String, fontSize: Double = 14, isDark: Bool = true, isBoldText: Bool = false) -> FeedTextKey {
        FeedTextKey(text: text, fontSize: fontSize, isDark: isDark, isBoldText: isBoldText)
    }

    @Test("Showing the same message again builds and measures nothing")
    func remountReusesTextAndHeight() {
        let store = FeedFinishedTextStore()
        var builds = 0
        var measured: [Double?] = []
        func mount(width: Double?) -> (FeedFinishedText, FeedTextSize) {
            let finished = store.text(for: Self.key("Hello")) {
                builds += 1
                return NSAttributedString(string: "Hello")
            }
            let size = finished.size(width: width) { width in
                measured.append(width)
                return FeedTextSize(width: width ?? 90, height: 6000 / (width ?? 90))
            }
            return (finished, size)
        }

        let first = mount(width: 300)
        let again = mount(width: 300)
        #expect(again.0 === first.0)
        #expect(again.1 == first.1)
        #expect(builds == 1)
        #expect(measured == [300])

        #expect(mount(width: 600).1.height < first.1.height, "another width gets its own height")
        #expect(mount(width: 300).1 == first.1)
        #expect(builds == 1)
        #expect(measured == [300, 600])
    }

    @Test("Another text, font size, palette or Bold Text setting is another finished text")
    func everyInputIsPartOfTheKey() {
        let store = FeedFinishedTextStore()
        let keys = [
            Self.key("Hello"),
            Self.key("Hello!"),
            Self.key("Hello", fontSize: 15),
            Self.key("Hello", isDark: false),
            Self.key("Hello", isBoldText: true),
        ]
        for (index, key) in keys.enumerated() {
            let finished = store.text(for: key) { NSAttributedString(string: "built \(index)") }
            #expect(finished.attributed.string == "built \(index)")
            #expect(finished.size(width: 300) { _ in FeedTextSize(width: 300, height: Double(index)) }.height == Double(index))
        }
        #expect(store.stats.count == keys.count)
    }

    @Test("The shared text cannot change after it is built")
    func sharedTextIsImmutable() {
        let built = NSMutableAttributedString(string: "Hello")
        let finished = FeedFinishedTextStore().text(for: Self.key("Hello")) { built }
        built.append(NSAttributedString(string: " world"))
        #expect(finished.attributed.string == "Hello")
        #expect(!(finished.attributed is NSMutableAttributedString))
    }

    @Test("Going round ten full Spaces builds every message once")
    func holdsTenFullSpaces() {
        let store = FeedFinishedTextStore()
        var builds = 0
        for round in 1...2 {
            for space in 0..<10 {
                for row in 0..<150 {
                    let text = "Space \(space) message \(row)"
                    _ = store.text(for: Self.key(text)) {
                        builds += 1
                        return NSAttributedString(string: text)
                    }
                }
            }
            #expect(builds == 1500, "round \(round)")
        }
    }

    @Test("Held text is bounded in bytes; a message over the bound is still shown")
    func boundedInBytes() {
        let store = FeedFinishedTextStore(maxEntries: 100, maxTextBytes: 1000)
        for row in 0..<20 {
            let text = "\(row) " + String(repeating: "é", count: 100)
            _ = store.text(for: Self.key(text)) { NSAttributedString(string: text) }
        }
        #expect(store.stats.totalCost <= 1000)
        #expect(store.stats.count == 4)

        let huge = String(repeating: "x", count: 1001)
        #expect(store.text(for: Self.key(huge)) { NSAttributedString(string: huge) }.attributed.string == huge)
        #expect(store.stats.count == 4)
    }

    /// The views fill the shared store, so locking or unpairing must leave none of it behind.
    @Test("Locking private Spaces and unpairing empty the shared store", arguments: ["lock", "unpair"])
    func lockAndUnpairEmptyTheSharedStore(path: String) async throws {
        typealias Privacy = HiddenModePrivacyTests
        let initial = Privacy.fleet(tag: "finished", policy: .timeout15m, generatedAt: 1000, vaultPreview: false)
        let (store, _) = try await Privacy.makePairedStore(initial: initial)
        let key = Self.key("\(Privacy.marker)finished text \(path)")
        func show(_ text: String) -> String {
            FeedFinishedTextStore.shared.text(for: key) { NSAttributedString(string: text) }.attributed.string
        }

        _ = show("before")
        if path == "lock" {
            await store.lockLocalSpaces(notifyServer: false)
        } else {
            await store.unpair()
        }
        #expect(show("after") == "after", "the text held before the \(path) must be gone")
    }
}
