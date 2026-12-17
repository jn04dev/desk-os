import Foundation
import Testing
@testable import DeskCore

@Suite("JND-120 motion policy: Low Power Mode, Reduce Motion, visibility")
struct DeskMotionPolicyTests {
    // MARK: - DeskSurfaceVisibility

    @Test(
        "Repeating decorations run only when on screen, Reduce Motion off and Low Power Mode off",
        arguments: [false, true], [false, true]
    )
    func repeatingAnimationTruthTable(reduceMotion: Bool, lowPowerMode: Bool) {
        let visible = DeskSurfaceVisibility(presentation: .visible, isLowPowerMode: lowPowerMode)
        #expect(visible.allowsRepeatingAnimation(reduceMotion: reduceMotion) == (!reduceMotion && !lowPowerMode))
        // Off screen never animates, whatever the other inputs.
        let hidden = DeskSurfaceVisibility(presentation: .hidden, isLowPowerMode: lowPowerMode)
        #expect(!hidden.allowsRepeatingAnimation(reduceMotion: reduceMotion))
        #expect(!visible.covered(when: true).allowsRepeatingAnimation(reduceMotion: reduceMotion))
    }

    @Test("Low Power Mode stops motion but does not change what is on screen (terminal mirror keeps streaming)")
    func lowPowerModeDoesNotHideSurfaces() {
        let lowPower = DeskSurfaceVisibility(presentation: .visible, isLowPowerMode: true)
        #expect(lowPower.isOnScreen)
        #expect(!lowPower.allowsRepeatingAnimation(reduceMotion: false))
        #expect(DeskTerminalMirrorPolicy.action(isOnScreen: lowPower.isOnScreen, paneId: "w1:p1", streamingPaneId: "w1:p1") == .keepStreaming)
    }

    @Test("Cover keeps Low Power Mode, and Low Power Mode never removes cover")
    func coverCarriesLowPowerMode() {
        let lowPower = DeskSurfaceVisibility(presentation: .visible, isLowPowerMode: true)
        #expect(lowPower.covered(when: false).isLowPowerMode)
        #expect(lowPower.covered(when: true).isLowPowerMode)
        #expect(lowPower.covered(when: true).isCovered)
        #expect(DeskSurfaceVisibility.visible.covered(when: true).covered(when: false).isCovered)
    }

    @Test("Defaults: visible, uncovered, not in Low Power Mode, so decorations may run")
    func defaults() {
        #expect(!DeskSurfaceVisibility.visible.isLowPowerMode)
        #expect(DeskSurfaceVisibility.visible.allowsRepeatingAnimation(reduceMotion: false))
        #expect(DeskSurfaceVisibility(presentation: .visible) == .visible)
    }

    // MARK: - DeskStore

    @MainActor
    private static func makeStore() -> DeskStore {
        DeskStore(
            auth: DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore()),
            transport: MockHTTPTransport(),
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "desk.test.motion.\(UUID().uuidString)")!
        )
    }

    @Test("DeskStore: surfaceVisibility combines presentation and Low Power Mode")
    @MainActor
    func storeSurfaceVisibility() {
        let store = Self.makeStore()
        #expect(!store.isLowPowerMode)
        #expect(store.surfaceVisibility == .visible)

        store.setLowPowerMode(true)
        #expect(store.surfaceVisibility == DeskSurfaceVisibility(presentation: .visible, isLowPowerMode: true))
        #expect(!store.surfaceVisibility.allowsRepeatingAnimation(reduceMotion: false))
        #expect(store.surfaceVisibility.isOnScreen)

        store.setAppPresentation(.hidden)
        #expect(store.surfaceVisibility == DeskSurfaceVisibility(presentation: .hidden, isLowPowerMode: true))

        store.setLowPowerMode(false)
        store.setAppPresentation(.visible)
        #expect(store.surfaceVisibility.allowsRepeatingAnimation(reduceMotion: false))
    }

    @Test("DeskStore: setLowPowerMode notifies observers only when the value changes")
    @MainActor
    func storeLowPowerModeWritesOnlyOnChange() {
        let store = Self.makeStore()
        let changes = Counter()
        func observe() {
            withObservationTracking {
                _ = store.surfaceVisibility
            } onChange: {
                // Fires synchronously in the writer (`setLowPowerMode` on the main actor).
                MainActor.assumeIsolated {
                    changes.value += 1
                }
            }
        }

        observe()
        store.setLowPowerMode(false) // same value: no change
        #expect(changes.value == 0)
        store.setLowPowerMode(true)
        #expect(changes.value == 1)

        observe()
        store.setLowPowerMode(true) // same value again
        #expect(changes.value == 1)
    }

    // MARK: - DeskPowerStateMonitor

    @Test("Power monitor: samples on start, follows NSProcessInfoPowerStateDidChange, stops on stop()")
    @MainActor
    func powerMonitorFollowsNotifications() async throws {
        let store = Self.makeStore()
        let center = NotificationCenter()
        let source = Counter()
        let monitor = DeskPowerStateMonitor(center: center, isLowPowerModeEnabled: { source.value == 1 })

        source.value = 1
        monitor.start(store: store)
        #expect(store.isLowPowerMode)

        source.value = 0
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        try await Self.waitUntil { !store.isLowPowerMode }
        #expect(!store.isLowPowerMode)

        // Posted from another thread, as the system does.
        source.value = 1
        await Task.detached { center.post(name: .NSProcessInfoPowerStateDidChange, object: nil) }.value
        try await Self.waitUntil { store.isLowPowerMode }
        #expect(store.isLowPowerMode)

        monitor.stop()
        source.value = 0
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.isLowPowerMode, "a stopped monitor must not report")
    }

    @MainActor
    private static func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Main-actor counter shared with observation and sampling closures.
@MainActor
private final class Counter {
    var value = 0
}
