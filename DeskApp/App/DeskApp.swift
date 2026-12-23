import DeskCore
import SwiftUI

@main
struct DeskIOSApp: App {
    @State private var store: DeskStore
    /// App-level phase: the aggregate of every scene (background only when no scene is on screen).
    @Environment(\.scenePhase) private var scenePhase
    private let nowPlayingController = NowPlayingVoiceController()
    private let notificationManager = DeskNotificationManager()
    /// JND-120: Low Power Mode stops repeating decorations.
    private let powerStateMonitor = DeskPowerStateMonitor()
    private let networkPathMonitor = DeskNetworkPathMonitor()

    init() {
        let engine = IOSAudioDuplexEngine()
        let legacyServiceId = "dev.jn04.desk.ios"
        let serviceId = Bundle.main.bundleIdentifier ?? legacyServiceId
        let auth = DeskAuthManager(
            secretStore: KeychainSecretStore(service: serviceId, legacyService: legacyServiceId),
            hardwareKeyStore: KeychainHardwareKeyStore(service: serviceId, legacyService: legacyServiceId)
        )
        let deskStore = DeskStore(auth: auth, audioEngine: engine)
        deskStore.voice.remoteControlBridge = nowPlayingController
        deskStore.notifier = notificationManager
        notificationManager.onOpenSpace = { [weak deskStore] spaceKey in
            deskStore?.selectSpace(byKey: spaceKey, tab: .feed)
        }
        _store = State(initialValue: deskStore)
    }

    var body: some Scene {
        WindowGroup {
            RootView(store: store, notificationManager: notificationManager)
                .onAppear {
                    store.voice.remoteControlBridge = nowPlayingController
                    store.notifier = notificationManager
                    powerStateMonitor.start(store: store)
                    networkPathMonitor.start(store: store)
                }
        }
        // JND-113 D-14: the one place iOS reports visibility. `.inactive` stays visible; see
        // `DeskAppPresentation.ios(scenePhase:)` for why.
        .onChange(of: scenePhase, initial: true) { _, phase in
            store.setAppPresentation(.ios(scenePhase: Self.sample(phase)))
        }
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
