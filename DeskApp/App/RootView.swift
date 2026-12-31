import DeskCore
import SwiftUI

struct RootView: View {
    @Bindable var store: DeskStore
    let notificationManager: DeskNotificationManager
    let tour: TourState
    @Environment(\.scenePhase) private var scenePhase
    /// The way back leads through `.inactive`, so the last phase alone does not tell.
    @State private var wasInBackground = false

    private var palette: DeskPalette {
        DeskPalette.forAppearance(store.appearance)
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("RootView")
        ZStack(alignment: .top) {
            palette.canvas.ignoresSafeArea()

            if store.isPaired {
                MainWorkspaceView(store: store, notificationManager: notificationManager, tour: tour)
            } else {
                PairingView(store: store)
            }

            if let toast = store.toast {
                ToastBanner(toast: toast)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(100)
            }
        }
        .environment(\.deskPalette, palette)
        // JND-113 / JND-120: views below stop repeating animations while the app is in the background or
        // the device is in Low Power Mode.
        .environment(\.deskSurfaceVisibility, store.surfaceVisibility)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .animation(.easeOut(duration: 0.2), value: store.toast?.id)
        .deskBodyRunOverlay()
        .task {
            await notificationManager.refreshStatus()
            // A store that arrives from a host switch is already loaded.
            if !store.isPaired { await store.bootstrap() }
            // Only now is it known whether this iPhone was paired before.
            tour.awaitWorkspaceIfNew(isPaired: store.isPaired)
            if store.isPaired {
                Task { await notificationManager.requestAuthorizationIfNotDetermined() }
            }
        }
        .onChange(of: store.isPaired) { _, paired in
            if paired {
                Task { await notificationManager.requestAuthorizationIfNotDetermined() }
            } else {
                tour.end()
                FeedFinishedTextStore.shared.removeAll()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background { wasInBackground = true }
            if newPhase == .active {
                let afterBackground = wasInBackground
                wasInBackground = false
                Task { await store.becameActive(afterBackground: afterBackground) }
            }
        }
    }
}

private struct ToastBanner: View {
    let toast: DeskToast
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(toast.isError ? palette.blocked : palette.working)
            Text(toast.message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(4)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(toast.isError ? palette.blocked.opacity(0.45) : palette.hairlineStrong, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 12, y: 6)
    }
}
