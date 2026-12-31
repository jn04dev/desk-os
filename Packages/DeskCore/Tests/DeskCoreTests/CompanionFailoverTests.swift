import Foundation
import Testing
@testable import DeskCore

private let primaryURL = URL(string: "https://primary.example.ts.net")!
private let companionURL = URL(string: "https://companion.example.ts.net")!

private func space(_ key: String, local: Bool) -> Space {
    Space(
        spaceKey: key, workspaceId: "w-\(key)", number: 1, label: key, isAthena: false, focused: false,
        status: .waiting, summary: "", checklist: [], checklistSource: .live, ctxPct: 0, activeOffload: nil,
        paneCount: 0, tabCount: 0, openDecisionCount: 0, blockedCount: 0, local: local, primaryPaneId: "p",
        panes: [], feed: [], artifacts: [], updatedAt: 0
    )
}

/// Both fake hosts show the same two Spaces.
private let snapshot = DeskSnapshot(
    schemaVersion: "desk-v2-1", generatedAt: 1, port: 8766, portKind: .remote, herdrOnline: true,
    herdrError: nil, spaces: [space("space-a", local: false), space("space-private", local: true)],
    decisions: [], permissions: [], rolloverCandidates: [], voice: .standby, telemetry: .empty,
    reviewQueue: nil, security: nil
)

/// Two fake hosts behind one transport: which of them answer health checks, and every request made.
private final class TwoHosts: @unchecked Sendable {
    private let lock = NSLock()
    private var downHosts: Set<String> = []
    let transport = MockHTTPTransport()
    private var socketFactories: [MockWebSocketFactory] = []

    init() {
        transport.handler = { [self] request in
            let host = request.url?.host ?? ""
            if lock.withLock({ downHosts.contains(host) }) { throw URLError(.cannotConnectToHost) }
            switch request.url?.path ?? "" {
            case "/api/snapshot":
                return (try JSONEncoder().encode(snapshot), 200)
            case "/api/health":
                return (Data(#"{"ok":true,"service":"desk-v2"}"#.utf8), 200)
            case "/api/claim":
                let device = #"{"id":"dev-c","label":"Desk iPhone","pairedAt":0,"lastUsedAt":0,"expiresAt":4000000000000}"#
                return (Data(#"{"ok":true,"token":"companion-token","device":\#(device)}"#.utf8), 200)
            default:
                return (Data(#"{"ok":false,"error":"not faked"}"#.utf8), 500)
            }
        }
    }

    func set(_ url: URL, up: Bool) {
        lock.withLock {
            if up { downHosts.remove(url.host!) } else { downHosts.insert(url.host!) }
        }
    }

    func socketFactory() -> MockWebSocketFactory {
        let factory = MockWebSocketFactory()
        lock.withLock { socketFactories.append(factory) }
        return factory
    }

    /// Every request that left, over HTTP or WebSocket.
    var requests: [URLRequest] {
        transport.recordedRequests + lock.withLock { socketFactories }.compactMap(\.lastRequest)
    }
}

/// Every store the failover made, shown or not.
@MainActor
private final class BuiltStores {
    var all: [DeskStore] = []
}

/// What the iPhone holds outside the app: the widget's glance and the delivered or waiting alerts. Like the app,
/// a test attaches it to the store on screen only.
@MainActor
private final class Phone: DeskAlertNotifier {
    var widget: DeskGlance?
    var hasAlerts = true

    func attach(to store: DeskStore) throws {
        store.notifier = self
        store.onGlance = { [self] in widget = $0 }
        widget = try #require(DeskGlance(snapshot, now: Date(timeIntervalSince1970: 1)))
    }

    func notifyNewDecision(_ card: DecisionCard) {}
    func notifySpaceBlocked(_ space: Space, prompt: PermissionPrompt?) {}
    func withdrawAlerts(exceptOpen names: Set<String>) { if names.isEmpty { hasAlerts = false } }
}

@MainActor
private struct Rig {
    let hosts = TwoHosts()
    let built = BuiltStores()
    let primarySecrets = InMemorySecretStore()
    let companionSecrets = InMemorySecretStore()
    let primaryAuth: DeskAuthManager
    let companionAuth: DeskAuthManager
    let failover: CompanionFailover

    /// `claims`, when given, carries the failover's own requests (health checks and the pairing claim);
    /// `stores` carries the stores' requests.
    init(claims: HTTPTransport? = nil, stores: HTTPTransport? = nil) async throws {
        primaryAuth = DeskAuthManager(secretStore: primarySecrets, hardwareKeyStore: InMemoryHardwareKeyStore())
        companionAuth = DeskAuthManager(secretStore: companionSecrets, hardwareKeyStore: InMemoryHardwareKeyStore())
        try await primaryAuth.savePairing(
            serverURL: primaryURL,
            bearerToken: "primary-token",
            localUnlockSecret: nil,
            device: nil
        )
        let hosts = self.hosts
        let built = self.built
        let defaults = UserDefaults(suiteName: "desk.tests.companion.\(UUID().uuidString)")!
        failover = CompanionFailover(
            primaryAuth: primaryAuth,
            companionAuth: companionAuth,
            transport: claims ?? hosts.transport,
            makeStore: { auth in
                let store = DeskStore(
                    auth: auth,
                    transport: stores ?? hosts.transport,
                    wsFactory: hosts.socketFactory(),
                    audioEngine: MockAudioDuplexEngine(),
                    defaults: defaults,
                    startupSnapshotFallbackDelay: 0
                )
                built.all.append(store)
                return store
            }
        )
        await failover.store.bootstrap()
    }

    func pairCompanion() async throws {
        try await failover.pairCompanion(
            rawInput: "companion-pairing-code-123",
            serverURLText: companionURL.absoluteString,
            deviceLabel: "Phone"
        )
        // The tests drive probes by hand.
        failover.stopMonitoring()
    }

    func probe(_ times: Int) async {
        for _ in 0..<times { await failover.probe() }
    }

    /// No request may carry the other host's token.
    func expectTokensStayedHome(sourceLocation: SourceLocation = #_sourceLocation) {
        for request in hosts.requests {
            guard let auth = request.value(forHTTPHeaderField: "Authorization") else { continue }
            let expected = request.url?.host == primaryURL.host ? "Bearer primary-token" : "Bearer companion-token"
            #expect(auth == expected, "\(request.url?.absoluteString ?? "")", sourceLocation: sourceLocation)
        }
    }
}

@Suite("Companion failover policy")
struct CompanionFailoverPolicyTests {
    @Test("Leaves the primary only after two misses, and only for a companion that answers")
    func failsOver() {
        var policy = CompanionFailoverPolicy()
        #expect(policy.observe(primaryReachable: false, companionReachable: true) == .primary)
        #expect(policy.observe(primaryReachable: true, companionReachable: true) == .primary)
        #expect(policy.observe(primaryReachable: false, companionReachable: true) == .primary)
        #expect(policy.observe(primaryReachable: false, companionReachable: false) == .primary)
        #expect(policy.observe(primaryReachable: false, companionReachable: true) == .companion)
    }

    @Test("Returns only after the primary answers twice in a row")
    func returns() {
        var policy = CompanionFailoverPolicy()
        policy.observe(primaryReachable: false, companionReachable: true)
        policy.observe(primaryReachable: false, companionReachable: true)
        #expect(policy.observe(primaryReachable: true, companionReachable: false) == .companion)
        #expect(policy.observe(primaryReachable: false, companionReachable: false) == .companion)
        #expect(policy.observe(primaryReachable: true, companionReachable: false) == .companion)
        #expect(policy.observe(primaryReachable: true, companionReachable: false) == .primary)
    }
}

@Suite("Companion failover")
@MainActor
struct CompanionFailoverTests {
    @Test("With no companion paired, nothing is probed and nothing changes")
    func offByDefault() async throws {
        let rig = try await Rig()
        await rig.failover.loadCompanion()
        rig.hosts.set(primaryURL, up: false)
        let before = rig.hosts.transport.recordedRequests.count
        await rig.probe(3)
        #expect(rig.failover.companionURL == nil)
        #expect(rig.failover.role == .primary)
        #expect(rig.hosts.transport.recordedRequests.count == before)
    }

    @Test("Pairing a companion sends no token and leaves the primary pairing alone")
    func pairingIsSeparate() async throws {
        let rig = try await Rig()
        try await rig.pairCompanion()

        let claim = try #require(rig.hosts.requests.first { $0.url?.path == "/api/claim" })
        #expect(claim.url?.host == companionURL.host)
        #expect(claim.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(await rig.companionAuth.currentBearerToken() == "companion-token")
        #expect(await rig.primaryAuth.currentBearerToken() == "primary-token")
        #expect(rig.failover.companionURL?.host == companionURL.host)
        #expect(rig.failover.role == .primary)
    }

    @Test("Refuses the primary host as its own companion, and plain HTTP")
    func refusesBadCompanions() async throws {
        let rig = try await Rig()
        let before = rig.hosts.transport.recordedRequests.count
        await #expect(throws: CompanionPairingError.sameAsPrimary) {
            try await rig.failover.pairCompanion(
                rawInput: "companion-pairing-code-123",
                serverURLText: primaryURL.absoluteString,
                deviceLabel: ""
            )
        }
        await #expect(throws: (any Error).self) {
            try await rig.failover.pairCompanion(
                rawInput: "companion-pairing-code-123",
                serverURLText: "http://companion.example.ts.net",
                deviceLabel: ""
            )
        }
        #expect(rig.hosts.transport.recordedRequests.count == before)
        #expect(rig.failover.companionURL == nil)
    }

    @Test("Moves to the companion and back, keeping unsent text and each token on its own host")
    func failsOverAndReturns() async throws {
        let rig = try await Rig()
        try await rig.pairCompanion()
        rig.failover.store.setComposerDraft("half a thought", for: "space-a")
        rig.failover.store.setComposerDraft("about private work", for: "space-private")
        rig.failover.store.setComposerDraft("for a Space nobody shows", for: "space-gone")
        let styled = FeedTextKey(text: "from the primary \(UUID())", fontSize: 13, isDark: true)
        _ = FeedFinishedTextStore.shared.text(for: styled) { NSAttributedString(string: styled.text) }

        rig.hosts.set(primaryURL, up: false)
        await rig.probe(1)
        #expect(rig.failover.role == .primary)
        await rig.probe(1)
        #expect(rig.failover.role == .companion)
        #expect(URL(string: rig.failover.store.serverURLString)?.host == companionURL.host)
        #expect(rig.failover.store.composerDraft(for: "space-a") == "half a thought")
        #expect(rig.failover.store.composerDraft(for: "space-private").isEmpty)
        #expect(rig.failover.store.composerDraft(for: "space-gone").isEmpty)
        #expect(!FeedFinishedTextStore.shared.holds(styled))

        rig.hosts.set(primaryURL, up: true)
        await rig.probe(2)
        #expect(rig.failover.role == .primary)
        #expect(rig.failover.store.serverURLString == primaryURL.absoluteString)
        #expect(rig.failover.store.composerDraft(for: "space-a") == "half a thought")
        #expect(rig.hosts.requests.contains { $0.value(forHTTPHeaderField: "Authorization") == "Bearer companion-token" })
        rig.expectTokensStayedHome()
    }

    @Test("Stays on the primary when both hosts are down")
    func bothDown() async throws {
        let rig = try await Rig()
        try await rig.pairCompanion()
        rig.hosts.set(primaryURL, up: false)
        rig.hosts.set(companionURL, up: false)
        await rig.probe(4)
        #expect(rig.failover.role == .primary)
    }

    @Test("Removing the companion goes back to the primary and forgets only the companion")
    func remove() async throws {
        let rig = try await Rig()
        try await rig.pairCompanion()
        rig.hosts.set(primaryURL, up: false)
        await rig.probe(2)
        await rig.failover.removeCompanion()

        #expect(rig.failover.role == .primary)
        #expect(rig.failover.companionURL == nil)
        #expect(!rig.companionSecrets.hasStoredValue(for: .bearerToken))
        #expect(rig.primarySecrets.hasStoredValue(for: .bearerToken))
        await rig.failover.loadCompanion()
        #expect(rig.failover.companionURL == nil)
    }

    @Test("A pairing still in flight when the phone is unpaired keeps no credential")
    func unpairDuringPairing() async throws {
        let held = HeldTransport()
        held.holdNext("/api/claim")
        let rig = try await Rig(claims: held)
        let pairing = Task { try await rig.pairCompanion() }
        #expect(await held.waitForHeld("/api/claim"))
        await rig.failover.unpairAll()
        let device = #"{"id":"dev-c","label":"Desk iPhone","pairedAt":0,"lastUsedAt":0,"expiresAt":4000000000000}"#
        held.release("/api/claim", json: #"{"ok":true,"token":"companion-token","device":\#(device)}"#)

        await #expect(throws: CompanionPairingError.cancelled) { try await pairing.value }
        #expect(!rig.companionSecrets.hasStoredValue(for: .bearerToken))
        #expect(rig.failover.companionURL == nil)
    }

    @Test(
        "Unpairing or removing while the companion is still loading ends on the primary",
        arguments: [true, false]
    )
    func changeDuringSwitch(unpairing: Bool) async throws {
        let held = HeldTransport()
        let rig = try await Rig(stores: held)
        try await rig.pairCompanion()
        rig.hosts.set(primaryURL, up: false)
        await rig.probe(1)
        held.holdNext("/api/snapshot")
        let switching = Task { await rig.failover.probe() }
        #expect(await held.waitForHeld("/api/snapshot"))

        let change = Task {
            if unpairing { await rig.failover.unpairAll() } else { await rig.failover.removeCompanion() }
        }
        // The credential goes at once, while the switch is still in flight.
        #expect(await pollUntil { !rig.companionSecrets.hasStoredValue(for: .bearerToken) })
        held.release("/api/snapshot", json: "{}", status: 503)
        await switching.value
        await change.value

        #expect(rig.failover.role == .primary)
        #expect(rig.failover.store.isPaired == !unpairing)
        #expect(rig.failover.companionURL == nil)
        #expect(rig.primarySecrets.hasStoredValue(for: .bearerToken) == !unpairing)
    }

    @Test(
        "Unpair erases the primary sign-in without waiting for a host switch, and the switch changes nothing",
        arguments: [DeskHostRole.companion, .primary]
    )
    func unpairErasesAtOnce(switchingTo next: DeskHostRole) async throws {
        let held = HeldTransport()
        let rig = try await Rig(stores: held)
        try await rig.pairCompanion()
        rig.hosts.set(primaryURL, up: false)
        if next == .primary {
            await rig.probe(2)
            rig.hosts.set(primaryURL, up: true)
        }
        await rig.probe(1)
        held.holdNext("/api/snapshot")
        let switching = Task { await rig.failover.probe() }
        #expect(await held.waitForHeld("/api/snapshot"))
        let loading = try #require(rig.built.all.last)
        #expect(loading !== rig.failover.store)

        var unpaired = false
        let unpair = Task {
            await rig.failover.unpairAll()
            unpaired = true
        }
        // All of this while the new host is still loading.
        #expect(await pollUntil { unpaired })
        #expect(!rig.primarySecrets.hasStoredValue(for: .bearerToken))
        #expect(!rig.primarySecrets.hasStoredValue(for: .activePairing))
        #expect(!rig.companionSecrets.hasStoredValue(for: .bearerToken))
        #expect(!rig.failover.store.isPaired)
        #expect(rig.failover.role == .primary)
        #expect(rig.failover.companionURL == nil)
        // The store that was still loading is finished too, not only the one on screen.
        #expect(!loading.isPaired)

        let shown = rig.failover.store
        let requestsBefore = held.requests.count
        held.release("/api/snapshot", with: (try JSONEncoder().encode(snapshot), 200))
        await switching.value
        await unpair.value

        #expect(rig.failover.store === shown)
        #expect(!rig.failover.store.isPaired)
        #expect(rig.failover.store.snapshot.spaces.isEmpty)
        #expect(!loading.isPaired)
        #expect(loading.snapshot.spaces.isEmpty)
        #expect(rig.failover.role == .primary)
        #expect(!rig.primarySecrets.hasStoredValue(for: .bearerToken))
        #expect(!rig.companionSecrets.hasStoredValue(for: .bearerToken))
        #expect(held.requests.count == requestsBefore)
    }

    @Test(
        "Unpair tells a host with private Spaces unlocked to lock them",
        arguments: [DeskHostRole.primary, .companion]
    )
    func unpairLocksPrivateSpaces(unlockedOn host: DeskHostRole) async throws {
        let rig = try await Rig()
        try await rig.pairCompanion()
        if host == .companion {
            rig.hosts.set(primaryURL, up: false)
            await rig.probe(2)
        }
        let auth = host == .primary ? rig.primaryAuth : rig.companionAuth
        await auth.setLocalUnlockSession(token: "unlock", expiresAtEpochMs: 4_000_000_000_000)

        await rig.failover.unpairAll()

        func locks() -> [URLRequest] {
            rig.hosts.transport.recordedRequests.filter { $0.url?.path == "/api/local-unlock" }
        }
        #expect(await pollUntil { !locks().isEmpty })
        #expect(locks().count == 1)
        #expect(locks().first?.httpMethod == "DELETE")
        #expect(locks().first?.url?.host == (host == .primary ? primaryURL : companionURL).host)
        #expect(locks().first?.value(forHTTPHeaderField: "Authorization") != nil)
        rig.expectTokensStayedHome()
    }

    @Test("Unpair erases without waiting for the lock request, which carries the live session token")
    func unpairDoesNotWaitForTheLock() async throws {
        let held = HeldTransport()
        held.holdNext("/api/local-unlock")
        let rig = try await Rig(claims: held)
        await rig.primaryAuth.setLocalUnlockSession(token: "unlock", expiresAtEpochMs: 4_000_000_000_000)
        #expect(await rig.primaryAuth.setDeviceSession(token: "session-token", expiresAtEpochMs: 4_000_000_000_000))

        var unpaired = false
        let unpair = Task {
            await rig.failover.unpairAll()
            unpaired = true
        }
        #expect(await held.waitForHeld("/api/local-unlock"))
        #expect(await pollUntil { unpaired })
        #expect(!rig.primarySecrets.hasStoredValue(for: .bearerToken))
        #expect(held.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer session-token")
        held.release("/api/local-unlock", json: #"{"ok":true,"locked":true}"#)
        await unpair.value
    }

    @Test("A switch still waiting its turn when the phone is unpaired never starts")
    func unpairDropsQueuedSwitch() async throws {
        let rig = try await Rig()
        try await rig.pairCompanion()
        rig.hosts.set(primaryURL, up: false)
        await rig.probe(1)
        let probing = Task { await rig.failover.probe() }
        let unpair = Task { await rig.failover.unpairAll() }
        await probing.value
        await unpair.value

        #expect(rig.failover.role == .primary)
        #expect(!rig.failover.store.isPaired)
        #expect(!rig.primarySecrets.hasStoredValue(for: .bearerToken))
        #expect(!rig.companionSecrets.hasStoredValue(for: .bearerToken))
    }

    @Test(
        "Unpair on the companion clears its widget glance and alerts without waiting for a switch back",
        arguments: [false, true]
    )
    func unpairClearsCompanionLeftovers(whileSwitchingBack: Bool) async throws {
        let held = HeldTransport()
        let rig = try await Rig(stores: held)
        try await rig.pairCompanion()
        rig.hosts.set(primaryURL, up: false)
        await rig.probe(1)
        held.holdNext("/api/snapshot")
        let failingOver = Task { await rig.failover.probe() }
        #expect(await held.waitForHeld("/api/snapshot"))
        held.release("/api/snapshot", with: (try JSONEncoder().encode(snapshot), 200))
        await failingOver.value
        #expect(rig.failover.role == .companion)
        let phone = Phone()
        try phone.attach(to: rig.failover.store)

        var switching: Task<Void, Never>?
        if whileSwitchingBack {
            rig.hosts.set(primaryURL, up: true)
            await rig.probe(1)
            held.holdNext("/api/snapshot")
            switching = Task { await rig.failover.probe() }
            #expect(await held.waitForHeld("/api/snapshot"))
        }
        await rig.failover.unpairAll()

        #expect(phone.widget == nil)
        #expect(!phone.hasAlerts)
        if let switching {
            held.release("/api/snapshot", with: (try JSONEncoder().encode(snapshot), 200))
            await switching.value
            #expect(phone.widget == nil)
        }
    }

    @Test("A primary pairing found gone on the way back takes the companion with it")
    func primaryGoneOnReturn() async throws {
        let rig = try await Rig()
        try await rig.pairCompanion()
        rig.hosts.set(primaryURL, up: false)
        await rig.probe(2)
        let phone = Phone()
        try phone.attach(to: rig.failover.store)
        try await rig.primaryAuth.unpair()
        rig.hosts.set(primaryURL, up: true)
        await rig.probe(2)

        #expect(phone.widget == nil)
        #expect(!phone.hasAlerts)
        #expect(rig.failover.role == .primary)
        #expect(!rig.failover.store.isPaired)
        #expect(rig.failover.companionURL == nil)
        #expect(!rig.companionSecrets.hasStoredValue(for: .bearerToken))
    }

    @Test("A companion that forgets this phone does not unpair the primary")
    func revokedByCompanion() async throws {
        let rig = try await Rig()
        try await rig.pairCompanion()
        rig.hosts.set(primaryURL, up: false)
        await rig.probe(2)
        let revoked = try #require(rig.failover.store.deviceRevocationHandler)
        await revoked()

        #expect(rig.failover.role == .primary)
        #expect(rig.failover.store.isPaired)
        #expect(!rig.companionSecrets.hasStoredValue(for: .bearerToken))
        #expect(rig.primarySecrets.hasStoredValue(for: .bearerToken))
    }

    @Test("Unpairing from the companion clears both pairings, even with the primary down")
    func unpairAll() async throws {
        let rig = try await Rig()
        try await rig.pairCompanion()
        rig.hosts.set(primaryURL, up: false)
        await rig.probe(2)
        await rig.failover.unpairAll()

        #expect(rig.failover.role == .primary)
        #expect(!rig.failover.store.isPaired)
        #expect(rig.failover.companionURL == nil)
        #expect(!rig.companionSecrets.hasStoredValue(for: .bearerToken))
        #expect(!rig.primarySecrets.hasStoredValue(for: .bearerToken))
        rig.expectTokensStayedHome()
    }
}
