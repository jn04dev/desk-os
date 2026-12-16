import Foundation
import Testing
@testable import DeskCore

/// JND-113 A-10 / D-14 privacy: a snapshot held back while the app is hidden, or cached by the LRU
/// merge memo, must never bring private local content back after any lock path redacted it.
@Suite("Hidden-mode apply never re-applies private content after a lock (JND-113)")
@MainActor
struct HiddenModePrivacyTests {
    typealias F = DeskChromeStateTests

    static let marker = "zq-private-"
    static let hiddenInterval: TimeInterval = 0.05

    enum LockPath: String, CaseIterable, Sendable {
        /// Manual lock (`lockLocalSpaces`), also what the unlock-expiry timer runs.
        case lockNow
        /// Server says the unlock expired (`.localUnlockExpired` socket event).
        case unlockExpiredEvent
        /// Scene becomes active after a `.timeout15m` unlock expired in the background.
        case sceneActiveAfterExpiry
        /// `.background` mode locks on entering the background.
        case backgroundAutoLock
        /// Policy tightened from `.off` (`setLocalLockMode`).
        case tightenFromOff

        var policy: LocalLockMode {
            switch self {
            case .tightenFromOff: return .off
            case .backgroundAutoLock: return .background
            case .lockNow, .unlockExpiredEvent, .sceneActiveAfterExpiry: return .timeout15m
            }
        }
    }

    // MARK: - Fixtures

    /// Fleet with ATHENA, a viewed `alpha` and a private `vault` whose feed and last line carry `tag`.
    /// `vaultPreview` sends the private Space as a 3-item lazy preview (fills the LRU merge memo).
    static func fleet(tag: String, policy: LocalLockMode, generatedAt: Double, vaultPreview: Bool) -> DeskSnapshot {
        let vaultFull = (0..<30).map { n in
            F.item("vault-m-\(n)", "\(marker)\(tag) message \(n)", local: true)
        }
        let vaultFeed = vaultPreview ? Array(vaultFull.suffix(3)) : vaultFull
        return F.snapshot(
            [
                F.space("athena", number: 0, isAthena: true, status: .idle, feed: F.feed("athena"), updatedAt: generatedAt),
                F.space("alpha", number: 1, feed: F.feed("alpha", tail: "alpha \(tag)"), updatedAt: generatedAt),
                F.space(
                    "vault",
                    number: 2,
                    feed: vaultFeed,
                    lastLine: "\(marker)\(tag) last line",
                    local: true,
                    updatedAt: generatedAt,
                    feedTotalCount: vaultFull.count,
                    feedTruncated: vaultPreview
                ),
            ],
            generatedAt: generatedAt,
            security: SnapshotSecurityPolicy(localLockMode: policy, requireBiometricStepUp: false)
        )
    }

    static func encodeWsSnapshot(_ snap: DeskSnapshot) throws -> WebSocketIncomingMessage {
        struct Envelope: Encodable {
            let type = "snapshot"
            let snapshot: DeskSnapshot
        }
        let data = try JSONEncoder().encode(Envelope(snapshot: snap))
        return .text(String(decoding: data, as: UTF8.self))
    }

    static func makePairedAuth() async throws -> DeskAuthManager {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-hidden-privacy",
            localUnlockSecret: nil,
            device: PairedDeviceSummary(id: "dev-1", label: "Test Mac", pairedAt: 1000, lastUsedAt: 1000, expiresAt: 9_999_999_999_000)
        )
        return auth
    }

    /// A paired store that applied `initial` over the socket, with a short hidden interval.
    /// `restSnapshot` (if set) answers `GET /api/snapshot`; otherwise that request fails.
    static func makePairedStore(initial: DeskSnapshot, restSnapshot: DeskSnapshot? = nil) async throws -> (DeskStore, MockWebSocketTask) {
        let auth = try await makePairedAuth()
        let wsTask = MockWebSocketTask()
        wsTask.pushIncoming(try encodeWsSnapshot(initial))
        let transport = MockHTTPTransport()
        let restBody = try restSnapshot.map { try JSONEncoder().encode($0) }
        transport.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/api/settings/security") {
                return (Data(#"{"ok":true,"localLockMode":"timeout_15m","requireBiometricStepUp":false}"#.utf8), 200)
            }
            if path.hasSuffix("/api/local-unlock") {
                return (Data(#"{"ok":true,"locked":true}"#.utf8), 200)
            }
            if path.hasSuffix("/api/snapshot") {
                if let restBody { return (restBody, 200) }
                return (Data(#"{"ok":false,"error":"unavailable"}"#.utf8), 503)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "HiddenModePrivacyTests-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.5,
            hiddenSnapshotApplyInterval: hiddenInterval
        )
        await store.bootstrap()
        return (store, wsTask)
    }

    /// Every place private text could surface: both snapshots, chrome summaries and feed slices.
    static func leakedText(_ store: DeskStore) throws -> [String] {
        var found: [String] = []
        let json = String(decoding: try JSONEncoder().encode(store.snapshot), as: UTF8.self)
        if json.contains(marker) { found.append("snapshot") }
        for summary in store.chrome.sortedSpaces {
            let texts = [summary.lastLine ?? "", summary.gitBranch ?? "", String(describing: summary.primaryPaneMetadata)]
                + summary.panes.map { "\($0.title) \($0.cwd ?? "")" }
            if texts.contains(where: { $0.contains(marker) }) { found.append("chrome.\(summary.spaceKey)") }
        }
        for space in store.snapshot.spaces {
            let slice = store.feedSlice(for: space.spaceKey)
            if slice.items.contains(where: { $0.text.contains(marker) }) { found.append("slice.\(space.spaceKey)") }
        }
        return found
    }

    static func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    // MARK: - Tests

    @Test("No lock path lets a held-back hidden snapshot or the merge memo bring private content back", arguments: LockPath.allCases)
    func lockPathsDropHeldBackPrivateContent(path: LockPath) async throws {
        let (store, _) = try await Self.makePairedStore(
            initial: Self.fleet(tag: "0", policy: path.policy, generatedAt: 1_000, vaultPreview: false)
        )
        store.selectedSpaceKey = "alpha"
        if path != .tightenFromOff {
            let expiresAt = path == .sceneActiveAfterExpiry ? Date().addingTimeInterval(-1) : Date().addingTimeInterval(900)
            store.installLocalUnlockForTesting(expiresAt: expiresAt)
        }
        #expect(store.localLockMode == path.policy)
        // Unlocked (or lock off): private content is visible, so the checks below mean something.
        #expect(try !Self.leakedText(store).isEmpty)

        // Hidden: the first snapshot applies at once (a lazy preview that fills the merge memo),
        // the next one is held back.
        store.setAppPresentation(.hidden)
        store.handleSnapshotEvent(.snapshot(Self.fleet(tag: "1", policy: path.policy, generatedAt: 2_000, vaultPreview: true)))
        #expect(store.backgroundMergeMemoCount > 0)
        store.handleSnapshotEvent(.snapshot(Self.fleet(tag: "2", policy: path.policy, generatedAt: 3_000, vaultPreview: true)))
        #expect(store.hasPendingHiddenSnapshot)

        let appliedBeforeLock = store.appliedSnapshotCount
        switch path {
        case .lockNow:
            await store.lockLocalSpaces(notifyServer: true, showFeedback: false)
        case .unlockExpiredEvent:
            store.handleSnapshotEvent(.localUnlockExpired)
            // Before the lock task even runs, the held-back snapshot is dropped, not applied.
            #expect(!store.hasPendingHiddenSnapshot)
            #expect(store.appliedSnapshotCount == appliedBeforeLock)
            #expect(await Self.waitUntil { !store.isLocalUnlocked })
        case .sceneActiveAfterExpiry:
            store.handleSceneBecameActive()
        case .backgroundAutoLock:
            await store.handleSceneEnteredBackground()
        case .tightenFromOff:
            await store.setLocalLockMode(.timeout15m)
            #expect(store.localLockMode == .timeout15m)
        }
        let appliedAtLock = store.appliedSnapshotCount

        #expect(!store.isLocalUnlocked)
        #expect(!store.hasPendingHiddenSnapshot)
        #expect(store.backgroundMergeMemoCount == 0)
        #expect(try Self.leakedText(store).isEmpty, "private content after \(path.rawValue)")

        // Past the hidden interval, then back to visible: nothing held back may apply.
        try await Task.sleep(for: .seconds(Self.hiddenInterval * 4))
        store.setAppPresentation(.visible)
        #expect(store.appliedSnapshotCount == appliedAtLock)
        #expect(store.backgroundMergeMemoCount == 0)
        #expect(try Self.leakedText(store).isEmpty, "private content after \(path.rawValue) and return to visible")
        await store.snapshotStream.stop()
    }

    @Test("A REST snapshot drops the held-back socket snapshot, which never applies over it later")
    func restSnapshotDiscardsHeldBackSnapshot() async throws {
        let rest = Self.fleet(tag: "rest", policy: .off, generatedAt: 5_000, vaultPreview: false)
        let (store, _) = try await Self.makePairedStore(
            initial: Self.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false),
            restSnapshot: rest
        )
        store.setAppPresentation(.hidden)
        store.handleSnapshotEvent(.snapshot(Self.fleet(tag: "1", policy: .off, generatedAt: 2_000, vaultPreview: false)))
        store.handleSnapshotEvent(.snapshot(Self.fleet(tag: "2", policy: .off, generatedAt: 3_000, vaultPreview: false)))
        #expect(store.hasPendingHiddenSnapshot)

        await store.refreshNow()
        #expect(!store.hasPendingHiddenSnapshot)
        #expect(store.hiddenFlushDeadline == nil)
        let alphaTail = { store.snapshot.spaces.first { $0.spaceKey == "alpha" }?.feed.last?.text }
        #expect(alphaTail() == "alpha rest")

        try await Task.sleep(for: .seconds(Self.hiddenInterval * 4))
        store.setAppPresentation(.visible)
        #expect(alphaTail() == "alpha rest")
        await store.snapshotStream.stop()
    }

    @Test("An immediate hidden apply cancels the old flush timer, so the next held-back snapshot waits a full interval")
    func immediateHiddenApplyReschedulesFlush() throws {
        let store = F.makeStore(hiddenInterval: Self.hiddenInterval)
        store.setAppPresentation(.hidden)
        store.handleSnapshotEvent(.snapshot(F.fleet(alphaTail: "h1", generatedAt: 1)))
        store.handleSnapshotEvent(.snapshot(F.fleet(alphaTail: "h2", generatedAt: 2)))
        #expect(store.hiddenFlushDeadline != nil)

        // Keep the main actor busy past the interval so the flush timer is due but has not run,
        // as when the app is busy: the next snapshot then applies at once.
        Thread.sleep(forTimeInterval: Self.hiddenInterval * 1.4)
        store.handleSnapshotEvent(.snapshot(F.fleet(alphaTail: "h3", generatedAt: 3)))
        #expect(store.snapshot.spaces.first { $0.spaceKey == "alpha" }?.feed.last?.text == "h3")
        #expect(store.hiddenFlushDeadline == nil, "the overdue timer must be cancelled with the snapshot it served")

        store.handleSnapshotEvent(.snapshot(F.fleet(alphaTail: "h4", generatedAt: 4)))
        let deadline = try #require(store.hiddenFlushDeadline)
        #expect(deadline > ContinuousClock.now, "a new timer, a full interval after the immediate apply")
    }
}
