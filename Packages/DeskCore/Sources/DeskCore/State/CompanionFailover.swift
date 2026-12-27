import Foundation
import Observation

/// Which Desk host the app is talking to.
public enum DeskHostRole: String, Sendable, Equatable {
    case primary
    case companion

    public var label: String { self == .primary ? "Primary" : "Companion" }
}

public enum CompanionPairingError: Error, LocalizedError, Equatable, Sendable {
    case notPaired
    case sameAsPrimary

    public var errorDescription: String? {
        switch self {
        case .notPaired: return "Pair with your main Desk host first."
        case .sameAsPrimary: return "That is your main Desk host. Enter the companion's address."
        }
    }
}

/// Picks the host from reachability probes. It takes two misses in a row to leave the primary and two
/// answers in a row to go back, so one dropped request never flaps the app.
public struct CompanionFailoverPolicy: Equatable, Sendable {
    public static let probesToSwitch = 2
    public private(set) var role: DeskHostRole = .primary
    private var streak = 0

    public init() {}

    /// `companionReachable` only matters while on the primary: nothing is gained by leaving it for a
    /// host that is down too.
    @discardableResult
    public mutating func observe(primaryReachable: Bool, companionReachable: Bool) -> DeskHostRole {
        let pointsAway = role == .primary ? !primaryReachable : primaryReachable
        streak = pointsAway ? streak + 1 : 0
        guard streak >= Self.probesToSwitch else { return role }
        if role == .primary, !companionReachable { return role }
        role = role == .primary ? .companion : .primary
        streak = 0
        return role
    }
}

/// Keeps the app on the primary Desk host and moves it to an always-on companion while the primary is
/// unreachable.
///
/// Each host has its own `DeskAuthManager` (its own Keychain namespace) and each switch builds a new
/// `DeskStore`, so one host's token, session or cached content can never reach the other. With no
/// companion paired, nothing here runs.
@MainActor
@Observable
public final class CompanionFailover {
    public private(set) var store: DeskStore
    public private(set) var role: DeskHostRole = .primary
    /// The paired companion's address, or nil when there is none.
    public private(set) var companionURL: URL?

    @ObservationIgnored private let primaryAuth: DeskAuthManager
    @ObservationIgnored private let companionAuth: DeskAuthManager
    @ObservationIgnored private let api: DeskAPIClient
    @ObservationIgnored private let makeStore: @MainActor (DeskAuthManager) -> DeskStore
    @ObservationIgnored private var policy = CompanionFailoverPolicy()
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var isSwitching = false

    public init(
        primaryAuth: DeskAuthManager,
        companionAuth: DeskAuthManager,
        transport: HTTPTransport = URLSessionHTTPTransport(timeoutInterval: 5),
        makeStore: @escaping @MainActor (DeskAuthManager) -> DeskStore
    ) {
        self.primaryAuth = primaryAuth
        self.companionAuth = companionAuth
        self.api = DeskAPIClient(auth: companionAuth, transport: transport)
        self.makeStore = makeStore
        self.store = makeStore(primaryAuth)
    }

    // MARK: - Monitoring

    /// Call when the app comes to the foreground. Ends by itself when no companion is paired.
    public func startMonitoring() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            await self?.loadCompanion()
            while !Task.isCancelled, let self, self.companionURL != nil {
                await self.probe()
                try? await Task.sleep(for: .seconds(self.role == .primary ? 5 : 15))
            }
        }
    }

    /// Call when the app goes to the background: nothing is probed there.
    public func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
    }

    public func loadCompanion() async {
        let url = await companionAuth.loadPersistedState()?.serverURL
        // A cancelled monitor must not bring back a companion that was removed meanwhile.
        if !Task.isCancelled { companionURL = url }
    }

    /// One probe cycle. A live primary connection needs no request at all.
    public func probe() async {
        guard !isSwitching, store.isPaired, let companionURL else { return }
        if role == .primary, store.isSnapshotStreamConnected {
            policy.observe(primaryReachable: true, companionReachable: false)
            return
        }
        // Never pull a live call away just because the primary is back.
        if role == .companion, ![.off, .error, .idleReset].contains(store.voice.status) { return }

        let primaryUp = await isReachable(await primaryAuth.currentServerURL())
        var companionUp = false
        if role == .primary, !primaryUp { companionUp = await isReachable(companionURL) }
        // Unpaired or removed while the probe was out.
        guard self.companionURL == companionURL, store.isPaired else { return }
        let next = policy.observe(primaryReachable: primaryUp, companionReachable: companionUp)
        // Unstructured, so that backgrounding mid-switch does not cancel the new store's first load.
        if next != role { await Task { await self.switchHost(to: next) }.value }
    }

    private func isReachable(_ url: URL) async -> Bool {
        (try? await api.health(baseURL: url))?.ok == true
    }

    private func switchHost(to next: DeskHostRole) async {
        guard !isSwitching else { return }
        isSwitching = true
        defer { isSwitching = false }
        let old = store
        let fresh = build(next)
        fresh.setAppPresentation(old.appPresentation)
        old.voice.hangUp()
        await fresh.bootstrap()
        // That host may have been removed or unpaired while this was loading.
        let auth = next == .primary ? primaryAuth : companionAuth
        guard await auth.isPaired() else {
            policy = CompanionFailoverPolicy()
            await Self.disconnect(fresh)
            return
        }
        // Unsent text follows the user.
        for key in old.composerDrafts.activeSpaceKeys {
            fresh.setComposerDraft(old.composerDraft(for: key), for: key)
        }
        store = fresh
        role = next
        await Self.disconnect(old)
    }

    private func build(_ role: DeskHostRole) -> DeskStore {
        let next = makeStore(role == .primary ? primaryAuth : companionAuth)
        if role == .companion {
            next.deviceRevocationHandler = { [weak self] in
                await self?.removeCompanion()
                self?.store.showToast("The companion forgot this iPhone. Pair it again to use it.", isError: true)
            }
        }
        return next
    }

    private static func disconnect(_ store: DeskStore) async {
        store.voice.hangUp()
        await store.snapshotStream.stop()
        await store.terminalStream.disconnect()
    }

    // MARK: - Pairing

    /// Claims a one-time code from the companion (`desk-server-pair`) into the companion's own Keychain
    /// namespace. The primary pairing is not touched.
    public func pairCompanion(rawInput: String, serverURLText: String, deviceLabel: String) async throws {
        guard let primary = await primaryAuth.loadPersistedState() else { throw CompanionPairingError.notPaired }
        let typed = serverURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        let unknown = URL(string: DeskProtocolConstants.defaultRemoteHost)!
        let fallback = typed.isEmpty ? unknown : try DeskURLPolicy.validateBaseURL(typed, allowLoopbackHTTP: false)
        guard let parsed = DeskAuthManager.parsePairingInput(raw: rawInput, fallbackServerURL: fallback) else {
            throw AuthStateError.invalidPairingCode
        }
        if parsed.serverURL == unknown { throw URLPolicyError.unsupportedHost }
        let server = try DeskURLPolicy.validateBaseURL(parsed.serverURL.absoluteString, allowLoopbackHTTP: false)
        if DeskURLPolicy.originHeaderValue(for: server) == DeskURLPolicy.originHeaderValue(for: primary.serverURL) {
            throw CompanionPairingError.sameAsPrimary
        }
        let label = deviceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let response = try await api.claim(
            baseURL: server,
            code: parsed.code,
            label: label.isEmpty ? "Desk iPhone" : label
        )
        guard response.ok, let token = response.token, !token.isEmpty else {
            throw AuthStateError.serverRejected(response.error ?? "Pairing failed. Get a fresh code on the companion.")
        }
        try await companionAuth.savePairing(
            serverURL: server,
            bearerToken: token,
            localUnlockSecret: nil,
            device: response.device
        )
        policy = CompanionFailoverPolicy()
        companionURL = server
        startMonitoring()
    }

    /// Forgets the companion and goes back to the primary.
    public func removeCompanion() async {
        stopMonitoring()
        companionURL = nil
        policy = CompanionFailoverPolicy()
        // Credentials first: a switch or a load still in flight then finds nothing to use.
        try? await companionAuth.unpair()
        if role == .companion { await switchHost(to: .primary) }
    }

    /// Unpairs this device from both hosts. Works from either one, with the primary unreachable.
    public func unpairAll() async {
        stopMonitoring()
        companionURL = nil
        policy = CompanionFailoverPolicy()
        let old = store
        let primary = role == .primary ? old : build(.primary)
        await primary.unpair()
        store = primary
        role = .primary
        if old !== primary {
            primary.setAppPresentation(old.appPresentation)
            await Self.disconnect(old)
        }
        try? await companionAuth.unpair()
    }
}
