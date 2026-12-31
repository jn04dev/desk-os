import DeskCore
import SwiftUI

@main
struct DeskIOSApp: App {
    /// Owns the store: the primary host's, or a companion's while the primary is unreachable.
    @State private var failover: CompanionFailover
    @State private var tour: TourState
    private var store: DeskStore { failover.store }
    /// App-level phase: the aggregate of every scene (background only when no scene is on screen).
    @Environment(\.scenePhase) private var scenePhase
    private let nowPlayingController = NowPlayingVoiceController()
    private let notificationManager = DeskNotificationManager()
    /// JND-120: Low Power Mode stops repeating decorations.
    private let powerStateMonitor = DeskPowerStateMonitor()
    private let networkPathMonitor = DeskNetworkPathMonitor()
    private let glanceWriter = WidgetGlanceWriter()

    init() {
        // Before anything here saves a setting: it looks whether Desk was used on this iPhone before.
        let onboarding = OnboardingStore.forThisApp()
        _tour = State(initialValue: TourState(stops: TourContent.stops(for: .phone), store: onboarding))
        let legacyServiceId = "dev.jn04.desk.ios"
        let serviceId = Bundle.main.bundleIdentifier ?? legacyServiceId
        // The companion pairing has its own Keychain namespace, so neither host's token can reach the other.
        let companionServiceId = "\(serviceId).companion"
        let coordinator = CompanionFailover(
            primaryAuth: DeskAuthManager(
                secretStore: KeychainSecretStore(service: serviceId, legacyService: legacyServiceId),
                hardwareKeyStore: KeychainHardwareKeyStore(service: serviceId, legacyService: legacyServiceId)
            ),
            companionAuth: DeskAuthManager(
                secretStore: KeychainSecretStore(service: companionServiceId),
                hardwareKeyStore: KeychainHardwareKeyStore(service: companionServiceId)
            ),
            makeStore: { auth in DeskStore(auth: auth, audioEngine: IOSAudioDuplexEngine()) }
        )
        notificationManager.onOpenSpace = { [weak coordinator] spaceKey in
            coordinator?.store.selectSpace(byKey: spaceKey, tab: .feed)
        }
        _failover = State(initialValue: coordinator)
    }

    var body: some Scene {
        WindowGroup {
            RootView(store: store, notificationManager: notificationManager, tour: tour)
                // A host switch starts from a fresh view tree, so nothing on screen outlives its host.
                .id(ObjectIdentifier(store))
                .safeAreaInset(edge: .top, spacing: 0) {
                    if failover.companionURL != nil, store.isPaired {
                        DeskHostIndicator(role: failover.role)
                            .environment(\.deskPalette, .forAppearance(store.appearance))
                    }
                }
                .environment(failover)
                .onAppear { attach(store) }
                .onChange(of: ObjectIdentifier(store)) { attach(store) }
                .onChange(of: store.isPaired) { wasPaired, isPaired in
                    // Unpaired or revoked by the primary: the companion goes with it.
                    if wasPaired, !isPaired, failover.role == .primary {
                        Task { await failover.removeCompanion() }
                    }
                }
        }
        // JND-113 D-14: the one place iOS reports visibility. `.inactive` stays visible; see
        // `DeskAppPresentation.ios(scenePhase:)` for why.
        .onChange(of: scenePhase, initial: true) { _, phase in
            store.setAppPresentation(.ios(scenePhase: Self.sample(phase)))
            switch phase {
            case .active: failover.startMonitoring()
            case .background: failover.stopMonitoring()
            default: break
            }
        }
    }

    private func attach(_ store: DeskStore) {
        store.voice.remoteControlBridge = nowPlayingController
        store.notifier = notificationManager
        store.onGlance = { [glanceWriter] in glanceWriter.show($0) }
        powerStateMonitor.start(store: store)
        networkPathMonitor.start(store: store)
    }

    private static func sample(_ phase: ScenePhase) -> DeskScenePhaseSample {
        switch phase {
        case .active: return .active
        case .inactive: return .inactive
        case .background: return .background
        @unknown default: return .active
        }
    }
}
