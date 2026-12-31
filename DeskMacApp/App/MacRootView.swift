import DeskCore
import SwiftUI

struct MacRootView: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Bindable var updater: MacUpdateManager
    let notificationManager: MacNotificationManager
    let backend: EmbeddedBackendManager
    let setupChecker: MacSetupChecker
    let agentSignIn: AgentSignInChecker
    @Binding var showSetupCheck: Bool

    private var palette: DeskPalette {
        DeskPalette.forAppearance(store.appearance)
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacRootView")
        ZStack(alignment: .top) {
            palette.canvas.ignoresSafeArea()

            if store.isPaired {
                MacWorkspaceView(
                    store: store,
                    router: router,
                    updater: updater,
                    notificationManager: notificationManager
                )
            } else {
                MacPairingView(store: store, backend: backend, setupChecker: setupChecker)
            }

            if router.showQuickJump && store.isPaired {
                MacQuickJumpOverlay(store: store, router: router)
                    .transition(.opacity)
                    .zIndex(90)
            }

            if let toast = store.toast {
                MacToastBanner(toast: toast)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(100)
            }
        }
        .frame(minWidth: 820, minHeight: 540)
        .deskBodyRunOverlay()
        .environment(\.deskPalette, palette)
        // JND-113 / JND-120: views below stop repeating animations while hidden or in Low Power Mode, and
        // pause the terminal mirror while hidden.
        .environment(\.deskSurfaceVisibility, store.surfaceVisibility)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .animation(.easeOut(duration: 0.16), value: store.toast?.id)
        .animation(.easeOut(duration: 0.14), value: router.showQuickJump)
        // Attached at the root (not the workspace) so Check for Updates also works before pairing.
        .sheet(isPresented: $updater.showUpdateSheet) {
            MacUpdateSheet(updater: updater)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .sheet(isPresented: $showSetupCheck) {
            MacSetupCheckSheet(checker: setupChecker, store: store)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        // Also before pairing: the setup is what gets a new Mac connected.
        .sheet(
            isPresented: Binding(get: { router.setup.isPresented }, set: { if !$0 { router.setup.later() } }),
            onDismiss: { openAwaitedTour() }
        ) {
            MacSetupWizardView(
                wizard: router.setup, store: store, checker: setupChecker, agents: agentSignIn, backend: backend
            )
            .environment(\.deskPalette, palette)
            .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .task {
            await notificationManager.refreshStatus()
            await store.bootstrap()
            router.syncSelectionFromStore(store)
            if store.isPaired {
                Task { await notificationManager.requestAuthorizationIfNotDetermined() }
            }
            // Calm, silent check: Desk Server when connected, plus the public signed feed.
            updater.scheduleStartupCheckIfNeeded()
            // Only now is it known whether this Mac is paired.
            router.setup.openIfNew(isPaired: store.isPaired, isVoiceCallActive: store.voice.isOpen)
            await setupChecker.checkOnFirstRun()
        }
        .onChange(of: store.isPaired) { _, paired in
            // The first screen is back, and what the check said about the connection is out of date.
            if !paired { Task { await setupChecker.check() } }
        }
        .onChange(of: store.spaceKeys) { _, _ in
            router.syncSelectionFromStore(store)
        }
        .onChange(of: store.newSpacesShown) {
            if let key = store.selectedSpaceKey { router.destination = .space(key) }
        }
        .onChange(of: store.voice.errorMessage) { _, nextError in
            guard let nextError, !nextError.isEmpty, !store.voice.busyTakeoverPending else { return }
            let activeSpaceKey: String? = switch router.destination {
            case .space(let key): key
            case .none: store.selectedSpaceKey
            case .roadmap, .files: nil
            }
            let isViewingStaleSpaceFeed = store.voice.staleAgySpaceKey != nil
                && store.voice.staleAgySpaceKey == activeSpaceKey
                && store.selectedTab == .feed
                && !router.isFilePreviewOpen
            if !isViewingStaleSpaceFeed {
                store.showToast(nextError, isError: true)
            }
        }
        // Here and not in the workspace, which goes away on unpair together with the preview: the sidebars
        // must come back then too.
        .onChange(of: store.activeFilePreviewRequest != nil, initial: true) { _, isOpen in
            router.filePreviewChanged(isOpen: isOpen)
        }
        .onChange(of: store.isConnected) { _, connected in
            if connected && store.isPaired {
                updater.scheduleStartupCheckIfNeeded()
            }
        }
        .onChange(of: store.isPaired) { _, paired in
            if paired {
                // Also at launch, when the saved pairing has been read.
                Task { await store.useBackend(backend) }
                router.syncSelectionFromStore(store)
                router.setup.didPair()
                Task { await notificationManager.requestAuthorizationIfNotDetermined() }
                if store.isConnected {
                    updater.scheduleStartupCheckIfNeeded()
                }
            } else {
                router.destination = nil
                router.showQuickJump = false
                router.showSettings = false
                router.tour.end()
                router.setup.didUnpair()
                updater.resetForUnpair()
                updater.scheduleStartupCheckIfNeeded()
            }
        }
    }

    /// The setup's window has closed. Where this Mac is not connected yet, the tour waits for the workspace.
    private func openAwaitedTour() {
        router.tour.openIfAwaited(
            isPaired: store.isPaired,
            isVoiceCallActive: store.voice.isOpen || store.voice.busyTakeoverPending
        )
    }
}

private struct MacToastBanner: View {
    let toast: DeskToast
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(toast.isError ? palette.blocked : palette.working)
            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(toast.isError ? palette.blocked.opacity(0.45) : palette.hairlineStrong, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        .frame(maxWidth: 460)
    }
}
