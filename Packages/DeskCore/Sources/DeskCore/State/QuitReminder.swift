import Foundation

/// Remembers on this Mac that the person turned the quit reminder off.
public struct QuitReminderStore {
    public static let suppressedKey = "desk.mac.suppressQuitAgentReminder"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var isSuppressed: Bool {
        get { defaults.bool(forKey: Self.suppressedKey) }
        nonmutating set {
            if newValue {
                defaults.set(true, forKey: Self.suppressedKey)
            } else {
                defaults.removeObject(forKey: Self.suppressedKey)
            }
        }
    }
}

/// Why the Mac app is about to end.
public enum QuitCause: Sendable, Equatable {
    /// Quit Desk in the menu, Command Q, or Quit in the Dock.
    case person
    /// Log out, restart or shut down. A dialog here would hold up the whole Mac.
    case system
    /// The updater swaps the app and opens it again.
    case update
    /// "Quit and Stop All Agents" has already said what happens to the agents.
    case afterStoppingAgents
}

/// Whether quitting first says that the agents keep running (JND-203).
public enum QuitReminder {
    public static func isNeeded(cause: QuitCause, isPaired: Bool, store: QuitReminderStore) -> Bool {
        // Unpaired, Desk shows no agents, so there is nothing to remind of.
        cause == .person && isPaired && !store.isSuppressed
    }

    /// The answer to the reminder. Cancel changes nothing, the ticked checkbox included.
    /// Returns whether Desk quits.
    public static func finish(quits: Bool, doNotRemindAgain: Bool, store: QuitReminderStore) -> Bool {
        if quits, doNotRemindAgain { store.isSuppressed = true }
        return quits
    }
}
