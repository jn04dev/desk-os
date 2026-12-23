import Foundation
import Testing

/// SwiftUI cannot run inside `swift test`, so this pins where the hidden Mac Feed keeps its copy.
/// `HiddenContentCacheTests` checks that such a copy is dropped on every lock path and on unpairing.
@Suite("The hidden Mac Feed keeps private content only in HiddenContentCache")
struct MacHiddenFeedLockGuardTests {
    @Test("The Feed and its composer read what they show through the cache")
    func feedReadsThroughCache() throws {
        let feed = try MacSourceGuard.structSource(named: "MacFeedView", in: "DeskMacApp/Views/MacFeedView.swift")
        #expect(feed.contains("freezeCache.renderState.content(isShown: isActive, store: store)"))
        #expect(feed.contains("freezeCache.composer.content(isShown: isActive, store: store)"))
        #expect(!feed.contains("freezeCache.last"))
    }

    @Test("Row actions hold a binding, not the view and its copy")
    func rowActionsDoNotKeepTheView() throws {
        let feed = try MacSourceGuard.structSource(named: "MacFeedView", in: "DeskMacApp/Views/MacFeedView.swift")
        #expect(feed.contains("[presented = $sendToSpacePayload]"))
    }
}
