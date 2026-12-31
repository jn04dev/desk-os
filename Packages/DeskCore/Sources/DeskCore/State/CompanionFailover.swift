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
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .notPaired: return "Pair with your main Desk host first."
        case .sameAsPrimary: return "That is your main Desk host. Enter the companion's address."
        case .cancelled: return "Pairing stopped because this iPhone or the companion was unpaired."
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
    @ObservationIgnored private let primaryAPI: DeskAPIClient
    @ObservationIgnored private let transport: HTTPTransport
    @ObservationIgnored private let makeStore: @MainActor (DeskAuthManager) -> DeskStore
    @ObservationIgnored private var policy = CompanionFailoverPolicy()
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var isSwitching = false
    @ObservationIgnored private var lastTransition: Task<Void, Never>?
    /// Bumped by every removal and unpair, so a pairing still in flight then keeps nothing.
    @ObservationIgnored private var removals = 0
    /// Bumped by every unpair. A switch asked for before it must change nothing afterwards.
    @ObservationIgnored private var unpairs = 0
    /// The store a switch is loading and has not shown yet.
    @ObservationIgnored private var loadingStore: DeskStore?

    public init(
        primaryAuth: DeskAuthManager,
        companionAuth: DeskAuthManager,
        transport: HTTPTransport = URLSessionHTTPTransport(timeoutInterval: 5),
        makeStore: @escaping @MainActor (DeskAuthManager) -> DeskStore
    ) {
        self.primaryAuth = primaryAuth
        self.companionAuth = companionAuth
        self.api = DeskAPIClient(auth: companionAuth, transport: transport)
        self.primaryAPI = DeskAPIClient(auth: primaryAuth, transport: transport)
        self.transport = transport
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
        let removalsBefore = removals
        let url = await companionAuth.loadPersistedState()?.serverURL
        // A late load must not bring back a companion that was removed meanwhile.
        if !Task.isCancelled, removals == removalsBefore { companionURL = url }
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
        // Backgrounded, unpaired or removed while the probe was out: its answers mean nothing.
        guard !Task.isCancelled, !isSwitching, self.companionURL == companionURL, store.isPaired else { return }
        let next = policy.observe(primaryReachable: primaryUp, companionReachable: companionUp)
        if next != role { await serially { [self] in await switchHost(to: next) } }
    }

    private func isReachable(_ url: URL) async -> Bool {
        (try? await api.health(baseURL: url))?.ok == true
    }

    /// Switches and removals run one at a time, in the order asked, so none can land in the middle of
    /// another. An unpair does not wait here: it drops whatever was asked for before it.
    private func serially(_ transition: @escaping @MainActor () async -> Void) async {
        let previous = lastTransition
        let unpairsBefore = unpairs
        // Unstructured, so that backgrounding mid-switch does not cancel the new store's first load.
        let next = Task {
            await previous?.value
            if unpairs == unpairsBefore { await transition() }
        }
        lastTransition = next
        await next.value
    }

    /// Only ever called inside `serially`.
    private func switchHost(to next: DeskHostRole) async {
        guard next != role else { return }
        // Read again after every wait: once the phone is unpaired, this switch touches nothing.
        let unpairsBefore = unpairs
        isSwitching = true
        defer { if unpairs == unpairsBefore { isSwitching = false } }
        let old = store
        // The old host goes quiet before the new one loads, so nothing of it arrives afterwards.
        await Self.disconnect(old)
        guard unpairs == unpairsBefore else { return }
        let fresh = build(next)
        loadingStore = fresh
        fresh.setAppPresentation(old.appPresentation)
        await fresh.bootstrap()
        // That host may have been removed or unpaired while this was loading.
        let auth = next == .primary ? primaryAuth : companionAuth
        let stillPaired = await auth.isPaired()
        guard unpairs == unpairsBefore else { return await fresh.abandon() }
        loadingStore = nil
        guard stillPaired else {
            policy = CompanionFailoverPolicy()
            await Self.disconnect(fresh)
            guard unpairs == unpairsBefore else { return }
            guard next == .primary else { return await old.startLiveSync() }
            // Unpaired or revoked by the primary: the companion goes with it, and the pairing screen shows.
            await forgetCompanion()
            guard unpairs == unpairsBefore else { return }
            // The companion's widget glance and alerts go with it.
            await old.abandon()
            guard unpairs == unpairsBefore else { return }
            publish(build(.primary), as: .primary, after: old)
            return
        }
        // Unsent text follows the user, but only for Spaces the old host showed as not private.
        let shareable = Set(old.snapshot.spaces.filter { !$0.isPrivateLocal }.map(\.spaceKey))
        for key in old.composerDrafts.activeSpaceKeys where shareable.contains(key) {
            fresh.setComposerDraft(old.composerDraft(for: key), for: key)
        }
        publish(fresh, as: next, after: old)
        // The old host's screen was still up while the new one loaded and may have reconnected.
        await Self.disconnect(old)
    }

    private func publish(_ next: DeskStore, as role: DeskHostRole, after old: DeskStore) {
        next.setAppPresentation(old.appPresentation)
        // Text styled for the old host's messages is not kept for the new one.
        FeedFinishedTextStore.shared.removeAll()
        store = next
        self.role = role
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
        let removalsBefore = removals
        let response: ClaimDeviceResponse
        do {
            response = try await companionAuth.claimWithKeys { [api] keys in
                try await api.claim(baseURL: server, code: parsed.code, label: label.isEmpty ? "Desk iPhone" : label, keys: keys)
            } check: { [self] response in
                guard response.ok, response.token?.isEmpty == false else {
                    throw AuthStateError.serverRejected(response.error ?? "Pairing failed. Get a fresh code on the companion.")
                }
                guard await primaryAuth.isPaired(), await removals == removalsBefore else { throw CompanionPairingError.cancelled }
            }
        } catch {
            // Removing the companion meanwhile also throws the new keys away, which is what failed then.
            throw removals == removalsBefore ? error : CompanionPairingError.cancelled
        }
        guard let token = response.token else {
            throw AuthStateError.serverRejected("Pairing failed. Get a fresh code on the companion.")
        }
        guard await primaryAuth.isPaired(), removals == removalsBefore else { throw CompanionPairingError.cancelled }
        try await companionAuth.savePairing(
            serverURL: server,
            bearerToken: token,
            localUnlockSecret: nil,
            device: response.device
        )
        // Checked again: an unpair may have run while the credential was being saved.
        guard await primaryAuth.isPaired(), removals == removalsBefore else {
            try? await companionAuth.unpair()
            throw CompanionPairingError.cancelled
        }
        policy = CompanionFailoverPolicy()
        companionURL = server
        startMonitoring()
    }

    /// Forgets the companion and goes back to the primary.
    public func removeCompanion() async {
        await forgetCompanion()
        await serially { [self] in await switchHost(to: .primary) }
    }

    /// Unpairs this device from both hosts. Works from either one, with the primary unreachable, and does not
    /// wait for a host switch in flight: that switch is abandoned and both sign-ins are erased first.
    public func unpairAll() async {
        unpairs += 1
        let thisUnpair = unpairs
        lastTransition?.cancel()
        lastTransition = nil
        let loading = loadingStore
        loadingStore = nil
        // No probe starts a switch while this runs.
        isSwitching = true
        defer { if unpairs == thisUnpair { isSwitching = false } }
        dropCompanion()
        // A host with private Spaces unlocked is told to lock them. The requests are built before the
        // erase, which takes away what they need, and are never waited on.
        let primaryLock = await primaryAPI.heldLocalLockRequest()
        let companionLock = await api.heldLocalLockRequest()
        // The sign-ins go before anything that could take time.
        try? await primaryAuth.unpair()
        try? await companionAuth.unpair()
        for request in [primaryLock, companionLock].compactMap({ $0 }) {
            Task { [transport] in _ = try? await transport.data(for: request) }
        }
        await loading?.abandon()
        let old = store
        if role == .primary {
            await old.unpair()
        } else {
            await old.abandon()
            let primary = build(.primary)
            await primary.unpair()
            publish(primary, as: .primary, after: old)
        }
        // A companion load that began while this ran may have read the address before it was erased: it is
        // dropped whether it finishes before this or after.
        removals += 1
        companionURL = nil
    }

    /// Takes effect at once, ahead of any queued transition: a switch, load or pairing still in flight
    /// then finds no companion to use.
    private func forgetCompanion() async {
        dropCompanion()
        try? await companionAuth.unpair()
    }

    private func dropCompanion() {
        removals += 1
        stopMonitoring()
        companionURL = nil
        policy = CompanionFailoverPolicy()
    }
}
