import Foundation

/// Reports Low Power Mode to `DeskStore.setLowPowerMode(_:)` on macOS and iOS (JND-120).
///
/// Foundation only: `ProcessInfo.isLowPowerModeEnabled` and `NSProcessInfoPowerStateDidChange` exist on
/// both platforms, so the app targets share this one observer. The rule that uses the value is
/// `DeskSurfaceVisibility.allowsRepeatingAnimation(reduceMotion:)`.
@MainActor
public final class DeskPowerStateMonitor {
    private let center: NotificationCenter
    private let isLowPowerModeEnabled: @MainActor () -> Bool
    private weak var store: DeskStore?
    private var token: (any NSObjectProtocol)?

    /// - Parameters:
    ///   - center: where the power-state notification is posted (tests pass their own).
    ///   - isLowPowerModeEnabled: samples the current state (tests pass a stub).
    public init(
        center: NotificationCenter = .default,
        isLowPowerModeEnabled: @escaping @MainActor () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    ) {
        self.center = center
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
    }

    /// Samples now and on every power-state change. Calling it again only re-targets the store.
    public func start(store: DeskStore) {
        self.store = store
        if token == nil {
            // Posted on an arbitrary thread; `.main` brings it to the main actor.
            token = center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
        }
        refresh()
    }

    /// Stops observing. The store keeps the last reported value.
    public func stop() {
        if let token {
            center.removeObserver(token)
        }
        token = nil
    }

    private func refresh() {
        store?.setLowPowerMode(isLowPowerModeEnabled())
    }
}
