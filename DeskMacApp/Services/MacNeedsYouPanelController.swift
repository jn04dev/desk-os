import AppKit
import DeskCore
import Observation
import SwiftUI

/// Shows the floating Needs You panel while the person works in another app, and takes it away when there
/// is nothing left, Desk comes to the front, or the setting is off.
@MainActor
final class MacNeedsYouPanelController {
    var onOpenSpace: ((String) -> Void)?

    private weak var store: DeskStore?
    private var observers: [NSObjectProtocol] = []
    private lazy var panel = MacNeedsYouPanel()
    private var isShown = false

    func start(store: DeskStore) {
        // Called again with every new window.
        guard self.store == nil else { return }
        self.store = store
        for (name, isInFront) in [
            (NSApplication.didBecomeActiveNotification, true),
            (NSApplication.didResignActiveNotification, false),
        ] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.store?.setDeskInFront(isInFront) }
            })
        }
        store.setDeskInFront(NSApp.isActive)
        follow()
    }

    /// Draws the current state and waits for the next change of anything it read.
    private func follow() {
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            // The new value is there only after this call.
            Task { @MainActor in self?.follow() }
        }
    }

    private func update() {
        guard let store else { return }
        let items = store.needsYouOverlay.items
        let palette = DeskPalette.forAppearance(store.appearance)
        guard store.isPaired, store.showNeedsYouOverlay, !items.isEmpty else {
            if isShown { panel.orderOut(nil) }
            isShown = false
            return
        }
        isShown = true
        panel.show(
            MacNeedsYouList(
                items: items,
                onOpen: { [weak self] item in
                    self?.store?.dismissNeedsYou(item.id)
                    self?.onOpenSpace?(item.spaceKey)
                },
                onDismiss: { [weak self] item in self?.store?.dismissNeedsYou(item.id) },
                onDismissAll: { [weak self] in self?.store?.dismissAllNeedsYou() }
            )
            .environment(\.deskPalette, palette)
        )
    }
}
