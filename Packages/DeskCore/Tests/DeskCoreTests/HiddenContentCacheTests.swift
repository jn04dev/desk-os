import Foundation
import Observation
import Testing
@testable import DeskCore

@Suite("A hidden view keeps its last content and never private content past a lock")
@MainActor
struct HiddenContentCacheTests {
    typealias F = DeskChromeStateTests
    typealias Privacy = HiddenModePrivacyTests

    static func texts(_ store: DeskStore, _ spaceKey: String) -> [String] {
        store.feedSlice(for: spaceKey).items.map(\.text)
    }

    /// Runs one "body" the way SwiftUI does: tracked, and again after every invalidation.
    /// Returns how many of `updates` updates ran it.
    static func bodyRuns(updates: Int, store: DeskStore, _ body: () -> Void) -> Int {
        var runs = 0
        var probe = ObservationProbe()
        probe.track("body", body)
        for n in 0..<updates {
            store.handleSnapshotEvent(.snapshot(F.fleet(alphaTail: "reply \(n)", generatedAt: 2_000 + Double(n))))
            if probe.count > 0 {
                runs += 1
                probe = ObservationProbe()
                probe.track("body", body)
            }
        }
        return runs
    }

    @Test("Hidden: updates do not run the body. Shown again: the content is current")
    func hiddenBodyObservesNoUpdates() {
        let store = F.viewingAlpha()
        let cache = HiddenContentCache<[String]>()
        var isShown = true
        func body() -> [String] {
            cache.content(isShown: isShown, store: store) { Self.texts(store, "alpha") }
        }

        #expect(Self.bodyRuns(updates: 20, store: store) { _ = body() } == 20)
        #expect(body().last == "reply 19")

        isShown = false
        #expect(Self.bodyRuns(updates: 20, store: store) { _ = body() } == 0)
        store.handleSnapshotEvent(.snapshot(F.fleet(alphaTail: "newest", generatedAt: 3_000)))
        #expect(body().last == "reply 19")

        isShown = true
        #expect(body().last == "newest")
    }

    @Test("A view that starts out hidden still gets content once")
    func hiddenFromTheStart() {
        let store = F.viewingAlpha()
        let cache = HiddenContentCache<[String]>()
        #expect(!cache.content(isShown: false, store: store) { Self.texts(store, "alpha") }.isEmpty)
    }

    @Test("Every lock path runs the hidden body and drops the private copy", arguments: HiddenModePrivacyTests.LockPath.allCases)
    func lockDropsPrivateCopy(path: HiddenModePrivacyTests.LockPath) async throws {
        let (store, _) = try await Privacy.makePairedStore(
            initial: Privacy.fleet(tag: "0", policy: path.policy, generatedAt: 1_000, vaultPreview: false)
        )
        store.selectedSpaceKey = "vault"
        if path != .tightenFromOff {
            let isExpired = path == .sceneActiveAfterExpiry
            store.installLocalUnlockForTesting(expiresAt: Date().addingTimeInterval(isExpired ? -1 : 900))
        }
        let cache = HiddenContentCache<[String]>()
        _ = cache.content(isShown: true, store: store) { Self.texts(store, "vault") }
        func hidden() -> [String] {
            cache.content(isShown: false, store: store) { Self.texts(store, "vault") }
        }
        #expect(hidden().contains { $0.contains(Privacy.marker) })
        let probe = ObservationProbe()
        probe.track("hidden body") { _ = hidden() }

        switch path {
        case .lockNow:
            await store.lockLocalSpaces(notifyServer: true, showFeedback: false)
        case .unlockExpiredEvent:
            store.handleSnapshotEvent(.localUnlockExpired)
            #expect(await Privacy.waitUntil { !store.isLocalUnlocked })
        case .sceneActiveAfterExpiry:
            store.handleSceneBecameActive()
        case .backgroundAutoLock:
            await store.handleSceneEnteredBackground()
        case .tightenFromOff:
            await store.setLocalLockMode(.timeout15m)
        }

        #expect(probe.count == 1)
        #expect(!hidden().contains { $0.contains(Privacy.marker) })
        await store.snapshotStream.stop()
    }

    @Test("Unpairing drops the copy")
    func unpairDropsCopy() async throws {
        let (store, _) = try await Privacy.makePairedStore(
            initial: Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        )
        let cache = HiddenContentCache<[String]>()
        #expect(!cache.content(isShown: true, store: store) { Self.texts(store, "alpha") }.isEmpty)
        await store.unpair()
        #expect(cache.content(isShown: false, store: store) { Self.texts(store, "alpha") }.isEmpty)
    }
}
