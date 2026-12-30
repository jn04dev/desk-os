import AppKit
import DeskCore

/// Reports whether any Desk window can be seen to `DeskStore.setAppPresentation(_:)` (JND-113 A-10), and
/// tells the store when the Mac wakes from sleep.
///
/// Hidden when the app is hidden (Cmd-H) or every Desk window is minimised, closed, fully occluded,
/// on another desktop, or the display sleeps. The rule itself is `DeskAppPresentation.mac(...)` in
/// DeskCore; this class only samples AppKit when something relevant changes.
@MainActor
final class MacAppPresentationMonitor {
    private weak var store: DeskStore?
    private var backend: EmbeddedBackendManager?
    private var observers: [NSObjectProtocol] = []
    private var isRecomputeScheduled = false

    func start(store: DeskStore, backend: EmbeddedBackendManager) {
        self.store = store
        self.backend = backend
        if observers.isEmpty {
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSApplication.didHideNotification,
                NSApplication.didUnhideNotification,
                NSApplication.didBecomeActiveNotification,
                NSApplication.didChangeScreenParametersNotification,
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.willCloseNotification,
            ]
            for name in names {
                // `object: nil`: every window of this app, including ones SwiftUI opens later.
                let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.scheduleRecompute()
                    }
                }
                observers.append(token)
            }
            // Workspace notifications have their own centre.
            observers.append(
                NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didWakeNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let store = self.store else { return }
                        let backend = self.backend
                        Task { await store.refreshAfterWake(backend: backend) }
                    }
                }
            )
        }
        // No sample here: called from the first window's `onAppear`, before AppKit has ordered it in,
        // it would read "no window seen". The store starts `.visible`, and the window's first
        // occlusion / key / activation notification brings the real value.
    }

    /// Coalesces bursts (one occlusion change per window) and runs after `willClose` has finished, when
    /// the closing window no longer reports itself as visible.
    private func scheduleRecompute() {
        guard !isRecomputeScheduled else { return }
        isRecomputeScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isRecomputeScheduled = false
                self.recompute()
            }
        }
    }

    private func recompute() {
        guard let store else { return }
        let samples = NSApp.windows
            .filter(Self.isDeskContentWindow)
            .map {
                DeskWindowVisibilitySample(
                    isOrderedIn: $0.isVisible,
                    isMiniaturized: $0.isMiniaturized,
                    isOcclusionVisible: $0.occlusionState.contains(.visible)
                )
            }
        store.setAppPresentation(.mac(appIsHidden: NSApp.isHidden, windows: samples))
    }

    /// Desk's own content windows: the SwiftUI `WindowGroup` windows. Panels, menus, tooltips and sheet
    /// windows cannot become main and are ignored (a sheet is only visible while its parent is).
    private static func isDeskContentWindow(_ window: NSWindow) -> Bool {
        window.canBecomeMain && !(window is NSPanel)
    }
}
