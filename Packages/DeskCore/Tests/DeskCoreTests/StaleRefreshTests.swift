import Foundation
import Testing
@testable import DeskCore

/// On return to the foreground the app asks for a snapshot over HTTP while the socket may be reporting that
/// the unlock has expired. The answer to a request made before a lock must not undo the lock.
@Suite("A refresh that a lock, an unpair or a newer snapshot overtakes is dropped", .timeLimit(.minutes(1)))
@MainActor
struct StaleRefreshTests {
    typealias Privacy = HiddenModePrivacyTests

    enum Overtaking: String, CaseIterable, Sendable { case unlockExpired, lock, serverLock, policyChange, unpair, newerSnapshot }

    @Test("The held answer changes nothing", arguments: Overtaking.allCases)
    func overtakenRefreshIsDropped(by overtaking: Overtaking) async throws {
        let policy: LocalLockMode = overtaking == .policyChange ? .off : .timeout15m
        let (store, transport) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: policy, generatedAt: 1_000, vaultPreview: false)
        )
        store.installLocalUnlockForTesting(expiresAt: .now.addingTimeInterval(900))
        transport.holdNext("/api/snapshot")
        let refresh = Task { await store.refreshNow() }
        #expect(await transport.waitForHeld("/api/snapshot"))

        let stale = try JSONEncoder().encode(Privacy.fleet(tag: "stale", policy: policy, generatedAt: 9_000, vaultPreview: false))
        func releaseStaleAnswer() async {
            transport.release("/api/snapshot", with: (stale, 200))
            await refresh.value
        }
        switch overtaking {
        case .unlockExpired:
            // Close code 4403. The answer arrives before the lock it asks for has run.
            store.handleSnapshotEvent(.localUnlockExpired)
            await releaseStaleAnswer()
            #expect(store.lastSnapshotGeneratedAt == 1_000)
            #expect(await pollUntil { !store.isLocalUnlocked })
        case .lock:
            await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        case .serverLock:
            store.handleSnapshotEvent(.snapshot(try LockScrubTests.hiddenByServer(
                Privacy.fleet(tag: "1", policy: policy, generatedAt: 2_000, vaultPreview: false)
            )))
        case .policyChange:
            transport.setAnswer(
                Data(#"{"ok":true,"localLockMode":"timeout_15m","requireBiometricStepUp":false}"#.utf8),
                for: "/api/settings/security"
            )
            await store.setLocalLockMode(.timeout15m)
        case .unpair:
            await store.unpair()
        case .newerSnapshot:
            store.handleSnapshotEvent(.snapshot(Privacy.fleet(tag: "newer", policy: policy, generatedAt: 2_000, vaultPreview: false)))
        }
        let appliedBefore = store.appliedSnapshotCount
        if overtaking != .unlockExpired { await releaseStaleAnswer() }

        #expect(store.appliedSnapshotCount == appliedBefore)
        #expect(store.lastSnapshotGeneratedAt != 9_000)
        let leaked = try Privacy.leakedText(store)
        #expect(leaked.isEmpty == (overtaking != .newerSnapshot), "\(leaked)")
        #expect(store.liveSpace(forKey: "alpha")?.feed.last?.text != "alpha stale")
        await store.snapshotStream.stop()
    }

    @Test("A snapshot held back while hidden never displaces a newer answer, and a newer one is not lost")
    func heldBackSnapshotAndRefresh() async throws {
        let interval = 0.05
        for heldBackDuringRequest in [false, true] {
            let (store, transport) = try await HeldTransport.makeStore(
                applying: Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false),
                hiddenInterval: heldBackDuringRequest ? 60 : interval
            )
            store.setAppPresentation(.hidden)
            store.handleSnapshotEvent(.snapshot(Privacy.fleet(tag: "1", policy: .off, generatedAt: 2_000, vaultPreview: false)))
            let heldBack = Privacy.fleet(
                tag: "held", policy: .off, generatedAt: heldBackDuringRequest ? 9_000 : 3_000, vaultPreview: false
            )
            if !heldBackDuringRequest { store.handleSnapshotEvent(.snapshot(heldBack)) }

            transport.holdNext("/api/snapshot")
            let refresh = Task { await store.refreshNow() }
            #expect(await transport.waitForHeld("/api/snapshot"))
            if heldBackDuringRequest { store.handleSnapshotEvent(.snapshot(heldBack)) }
            // Past the time at which a held-back snapshot applies by itself.
            try await Task.sleep(for: .seconds(interval * 4))
            let answer = Privacy.fleet(tag: "rest", policy: .off, generatedAt: 5_000, vaultPreview: false)
            transport.release("/api/snapshot", with: (try JSONEncoder().encode(answer), 200))
            await refresh.value
            #expect(store.liveSpace(forKey: "alpha")?.feed.last?.text == "alpha rest")

            store.setAppPresentation(.visible)
            #expect(store.liveSpace(forKey: "alpha")?.feed.last?.text == (heldBackDuringRequest ? "alpha held" : "alpha rest"))
            await store.snapshotStream.stop()
        }
    }

    @Test("A refresh that nothing overtakes is applied")
    func undisturbedRefreshIsApplied() async throws {
        let (store, transport) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        )
        try transport.setSnapshot(Privacy.fleet(tag: "fresh", policy: .off, generatedAt: 2_000, vaultPreview: false))
        await store.refreshNow()
        #expect(store.liveSpace(forKey: "alpha")?.feed.last?.text == "alpha fresh")
        #expect(store.isConnected)
        await store.snapshotStream.stop()
    }
}
