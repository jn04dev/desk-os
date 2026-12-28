import DeskCore
import Foundation
import UserNotifications

/// Takes alerts back from Notification Center, silently, once they are answered (JND-146). It asks the system
/// what is there, so alerts of an earlier launch go too.
@MainActor
final class DeskAlertWithdrawal {
    private let prefix: String
    private var openNames: Set<String> = []

    /// `prefix` stands before each `DeskAlertName` in the identifiers of this app.
    init(prefix: String) {
        self.prefix = prefix
    }

    func keepOnly(_ names: Set<String>) {
        openNames = names
        let center = UNUserNotificationCenter.current()
        // The answers come on a queue of the system. By then more may be open, so the check comes last.
        center.getDeliveredNotifications { @Sendable [weak self] shown in
            let ids = shown.map(\.request.identifier)
            Task { @MainActor in
                guard let stale = self?.stale(ids), !stale.isEmpty else { return }
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale)
            }
        }
        center.getPendingNotificationRequests { @Sendable [weak self] waiting in
            let ids = waiting.map(\.identifier)
            Task { @MainActor in
                guard let stale = self?.stale(ids), !stale.isEmpty else { return }
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: stale)
            }
        }
    }

    private func stale(_ identifiers: [String]) -> [String] {
        DeskAlertName.stale(identifiers, prefix: prefix, open: openNames)
    }
}
