#if canImport(Network)
import Foundation
import Network

/// Tells the store when a usable network (re)appears, on macOS and iOS, so that live updates resume with
/// it instead of after the current retry wait.
@MainActor
public final class DeskNetworkPathMonitor {
    private let monitor = NWPathMonitor()
    private weak var store: DeskStore?
    private var isStarted = false
    private var hasReportedInitialPath = false

    public init() {}

    /// Calling it again only re-targets the store.
    public func start(store: DeskStore) {
        self.store = store
        guard !isStarted else { return }
        isStarted = true
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            let isUsable = path.status == .satisfied
            MainActor.assumeIsolated {
                self?.pathDidChange(isUsable: isUsable)
            }
        }
        // On the main queue, which the handler relies on.
        monitor.start(queue: .main)
    }

    /// Any change that leaves a usable path counts, not just offline to online: a connection made over
    /// Wi-Fi is dead after a switch to cellular although the phone was never offline.
    private func pathDidChange(isUsable: Bool) {
        // The first report describes the network the app was launched on, not a change.
        guard hasReportedInitialPath else {
            hasReportedInitialPath = true
            return
        }
        guard isUsable, let store else { return }
        Task { await store.wakeLiveSync() }
    }
}
#endif
