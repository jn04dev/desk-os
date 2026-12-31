import AppKit
import DeskCore
import SwiftUI

@MainActor
final class DeskMacAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: DeskStore?
    weak var updater: MacUpdateManager?
    private var quitController: MacQuitController?

    func attach(store: DeskStore, updater: MacUpdateManager, quitController: MacQuitController) {
        self.store = store
        self.updater = updater
        self.quitController = quitController
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitController?.shouldTerminate() ?? .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let store, store.voice.isOpen {
            store.voice.hangUp()
        }
    }
}

@main
struct DeskMacApp: App {
    @NSApplicationDelegateAdaptor(DeskMacAppDelegate.self) private var appDelegate
    @State private var store: DeskStore
    @State private var router: DeskMacRouter
    @State private var updater: MacUpdateManager
    @State private var backend: EmbeddedBackendManager
    @State private var setupChecker: MacSetupChecker
    @State private var agentSignIn = AgentSignInChecker(probe: MacAgentSignInProbe())
    @State private var quitController: MacQuitController
    @State private var showSetupCheck = false

    private let nowPlayingController = MacNowPlayingVoiceController()
    private let notificationManager = MacNotificationManager()
    private let presentationMonitor = MacAppPresentationMonitor()
    /// JND-120: Low Power Mode stops repeating decorations.
    private let powerStateMonitor = DeskPowerStateMonitor()
    private let networkPathMonitor = DeskNetworkPathMonitor()
    private let needsYouPanel = MacNeedsYouPanelController()
    private let attendanceMonitor = MacAttendanceMonitor()

    init() {
        // Before anything here saves a setting: it looks whether Desk was used on this Mac before.
        let onboarding = OnboardingStore.forThisApp()
        let serviceId = Bundle.main.bundleIdentifier ?? "dev.jn04.desk.mac"
        let keychain = MacKeychainSecretStore(service: serviceId)
        let hardwareKeys = KeychainHardwareKeyStore(
            service: serviceId,
            useDataProtectionKeychain: true
        )
        let auth = DeskAuthManager(secretStore: keychain, hardwareKeyStore: hardwareKeys)
        let audioEngine = MacAudioDuplexEngine()
        let deskStore = DeskStore(auth: auth, audioEngine: audioEngine)
        let deskRouter = DeskMacRouter(onboarding: onboarding)
        deskStore.voice.remoteControlBridge = nowPlayingController
        deskStore.notifier = notificationManager
        let openSpace: (String) -> Void = { [weak deskStore, weak deskRouter] spaceKey in
            guard let deskStore else { return }
            deskRouter?.selectSpace(byKey: spaceKey, store: deskStore, tab: .feed)
            NSApp.activate()
            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                window.makeKeyAndOrderFront(nil)
            }
        }
        notificationManager.onOpenSpace = openSpace
        needsYouPanel.onOpenSpace = openSpace
        _store = State(initialValue: deskStore)
        _router = State(initialValue: deskRouter)
        let updateManager = MacUpdateManager(store: deskStore)
        _updater = State(initialValue: updateManager)
        let backendManager = EmbeddedBackendManager(system: MacBackendSystem.current())
        _backend = State(initialValue: backendManager)
        _setupChecker = State(initialValue: MacSetupChecker(
            store: deskStore, probe: MacSetupProbe(), hasBuiltInServer: { backendManager.startsServerItself }
        ))
        _quitController = State(initialValue: MacQuitController(
            store: deskStore, updater: updateManager, backend: backendManager
        ))
    }

    var body: some Scene {
        WindowGroup("Desk") {
            MacRootView(
                store: store,
                router: router,
                updater: updater,
                notificationManager: notificationManager,
                backend: backend,
                setupChecker: setupChecker,
                agentSignIn: agentSignIn,
                showSetupCheck: $showSetupCheck
            )
            .onAppear {
                store.voice.remoteControlBridge = nowPlayingController
                store.notifier = notificationManager
                appDelegate.attach(store: store, updater: updater, quitController: quitController)
                presentationMonitor.start(store: store, backend: backend)
                powerStateMonitor.start(store: store)
                networkPathMonitor.start(store: store)
                needsYouPanel.start(store: store)
                attendanceMonitor.start(store: store) { [notificationManager, store] in
                    notificationManager.canNotify || store.showNeedsYouOverlay
                }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands {
            DeskMacCommands(store: store, router: router, updater: updater)
            DeskMacAppMenuCommands(
                store: store,
                updater: updater,
                quitController: quitController,
                setup: router.setup,
                showSetupCheck: $showSetupCheck
            )
        }
    }
}

/// The items of the Desk menu about this Mac and about quitting (JND-203).
private struct DeskMacAppMenuCommands: Commands {
    let store: DeskStore
    let updater: MacUpdateManager
    let quitController: MacQuitController
    let setup: SetupWizardState
    @Binding var showSetupCheck: Bool

    var body: some Commands {
        CommandGroup(before: .appSettings) {
            Button(TourCopy.menuItem) { setup.open() }
            Button(MacSetupCopy.menuItem) { showSetupCheck = true }
        }
        CommandGroup(after: .appTermination) {
            Button(QuitCopy.Stop.menuItem) { quitController.quitAndStopAllAgents() }
                .disabled(!store.isPaired || updater.isBusyInstalling)
        }
    }
}

private struct DeskMacCommands: Commands {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Bindable var updater: MacUpdateManager

    var body: some Commands {
        let _ = DeskBodyRunCounter.tick("DeskMacCommands")
        CommandGroup(replacing: .newItem) {}

        CommandGroup(after: .appInfo) {
            // Works unpaired too: the public signed release feed needs no Desk Server.
            Button("Check for Updates...") {
                updater.checkForUpdates(userInitiated: true)
            }
            .disabled(updater.isBusyInstalling)
        }

        CommandGroup(after: .toolbar) {
            Button(router.isSidebarExpanded ? "Hide Spaces Sidebar" : "Show Spaces Sidebar") {
                router.isSidebarExpanded.toggle()
            }
            .keyboardShortcut("s", modifiers: [.command, .control])
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings...") {
                router.showSettings = true
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(!store.isPaired)
        }

        CommandMenu("Spaces") {
            Button("Quick Jump...") {
                router.showQuickJump.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(!store.isPaired)

            Button("Next Waiting Space") {
                router.jumpToNextWaitingSpace(store: store)
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(!store.isPaired || store.chrome.waitingSpaces.isEmpty)

            Button("New Space...") {
                router.showCreateSpace = true
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!store.isPaired)

            Button(PlainTerminalCopy.newTerminal) {
                Task { await store.createTerminal() }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!store.isPaired || store.isCreatingTerminal)

            Divider()

            Button("Roadmap") {
                router.openTopLevel(.roadmap)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!store.isPaired)

            Button("File Map") {
                router.openTopLevel(.files)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(!store.isPaired)

            Divider()

            // Stored, already sorted order: no re-sort of the Spaces per menu entry.
            let spaces = store.chrome.sortedSpaces
            ForEach(0..<9, id: \.self) { idx in
                let label = idx < spaces.count
                    ? spaces[idx].label
                    : "Space \(idx + 1)"
                Button(label) {
                    router.selectSpaceByIndex(idx, store: store)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
                .disabled(!store.isPaired || idx >= spaces.count)
            }
        }

        CommandMenu("Workspace") {
            Button("Feed") {
                store.selectedTab = .feed
            }
            .keyboardShortcut("1", modifiers: [.command, .option])
            .disabled(!store.isPaired)

            Button("Terminal") {
                store.selectedTab = .terminal
            }
            .keyboardShortcut("2", modifiers: [.command, .option])
            .disabled(!store.isPaired)

            Button("Bookmarks...") {
                router.showBookmarks = true
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(!store.isPaired)

            Divider()

            Button(store.voice.isOpen ? "Hang Up Live Voice" : "Start Live Voice") {
                router.toggleVoice(store: store)
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled(!store.isPaired) // in a private Space it says why there is no Live Voice

            Button(store.voice.isMuted ? "Unmute Live Voice" : "Mute Live Voice") {
                store.voice.toggleMute()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(!store.voice.isOpen)

            Divider()

            Button("Refresh Now") {
                if router.destination == .files {
                    store.masterFiles.load(rescan: true)
                }
                Task {
                    await store.refreshNow()
                    if router.destination == .roadmap {
                        await store.refreshLinearRoadmap()
                    }
                }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!store.isPaired)

            Button("Switch Appearance") {
                store.setAppearance(store.appearance == .studioDark ? .warmLight : .studioDark)
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
        }
    }
}
