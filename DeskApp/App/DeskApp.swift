import DeskCore
import SwiftUI

@main
struct DeskIOSApp: App {
    @State private var store: DeskStore
    private let nowPlayingController = NowPlayingVoiceController()
    private let notificationManager = DeskNotificationManager()

    init() {
        let engine = IOSAudioDuplexEngine()
        let serviceId = Bundle.main.bundleIdentifier ?? "dev.jn04.desk.ios"
        let auth = DeskAuthManager(
            secretStore: KeychainSecretStore(service: serviceId),
            hardwareKeyStore: KeychainHardwareKeyStore(service: serviceId)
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
                }
        }
    }
}
