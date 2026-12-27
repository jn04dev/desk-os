import DeskCore
import SwiftUI

struct RootView: View {
    @Bindable var store: DeskStore
    let notificationManager: DeskNotificationManager
    @Environment(\.scenePhase) private var scenePhase

    private var palette: DeskPalette {
        DeskPalette.forAppearance(store.appearance)
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("RootView")
        ZStack(alignment: .top) {
            palette.canvas.ignoresSafeArea()

            if store.isPaired {
                MainWorkspaceView(store: store, notificationManager: notificationManager)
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
            if store.isPaired {
                Task { await notificationManager.requestAuthorizationIfNotDetermined() }
            }
        }
        .onChange(of: store.isPaired) { _, paired in
            if paired {
                Task { await notificationManager.requestAuthorizationIfNotDetermined() }
            } else {
                FeedFinishedTextStore.shared.removeAll()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active, store.isPaired {
                Task {
                    await store.wakeLiveSync()
                    if store.isSnapshotStreamConnected {
                        // Tiny WS refresh probe tests suspended-socket liveness without a redundant HTTP GET.
                        await store.snapshotStream.requestRefresh()
                    } else {
                        await store.refreshNow()
                    }
                }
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
