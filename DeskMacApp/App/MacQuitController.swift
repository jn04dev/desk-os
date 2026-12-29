import AppKit
import Carbon.HIToolbox
import DeskCore

/// Ends the Mac app: the reminder that agents keep running, and "Quit and Stop All Agents" (JND-203).
@MainActor
final class MacQuitController {
    private let store: DeskStore
    private let updater: MacUpdateManager
    private let reminder: QuitReminderStore
    private var isStoppingAgents = false
    private var hasSettledAgents = false

    init(store: DeskStore, updater: MacUpdateManager, reminder: QuitReminderStore = QuitReminderStore()) {
        self.store = store
        self.updater = updater
        self.reminder = reminder
    }

    // MARK: - Quit Desk

    func shouldTerminate() -> NSApplication.TerminateReply {
        let cause = self.cause
        // The answer about the agents is still to come. It either quits Desk or says what went wrong.
        if isStoppingAgents, cause == .person { return .terminateCancel }
        guard QuitReminder.isNeeded(cause: cause, isPaired: store.isPaired, store: reminder) else { return .terminateNow }
        let alert = Self.reminderAlert()
        let quits = alert.runModal() == .alertFirstButtonReturn
        let doNotRemindAgain = alert.suppressionButton?.state == .on
        return QuitReminder.finish(quits: quits, doNotRemindAgain: doNotRemindAgain, store: reminder)
            ? .terminateNow
            : .terminateCancel
    }

    private var cause: QuitCause {
        if updater.hasHandedOffToSwapper { return .update }
        if hasSettledAgents { return .afterStoppingAgents }
        // macOS names a reason only when it quits every app: log out, restart or shut down.
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        return reason == nil ? .person : .system
    }

    static func reminderAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = QuitCopy.Reminder.title
        alert.informativeText = QuitCopy.Reminder.body
        alert.addButton(withTitle: QuitCopy.Reminder.quit)
        alert.addButton(withTitle: QuitCopy.Reminder.cancel)
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = QuitCopy.Reminder.checkbox
        return alert
    }

    // MARK: - Quit and Stop All Agents

    func quitAndStopAllAgents() {
        guard !isStoppingAgents, !updater.isBusyInstalling else { return }
        guard Self.stopAlert(hub: store.remoteHubName).runModal() == .alertFirstButtonReturn else { return }
        isStoppingAgents = true
        store.showToast(QuitCopy.Stop.progress)
        Task {
            let outcome = await store.stopAllAgents()
            isStoppingAgents = false
            if let failure = QuitCopy.StopFailure(outcome),
               Self.failureAlert(failure).runModal() != .alertSecondButtonReturn {
                return
            }
            hasSettledAgents = true
            // An open sheet, Settings for one, would otherwise make macOS ignore the quit.
            for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
            NSApp.terminate(nil)
        }
    }

    static func stopAlert(hub: String?) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = QuitCopy.Stop.title
        alert.informativeText = QuitCopy.Stop.body(hub: hub)
        let confirm = alert.addButton(withTitle: QuitCopy.Stop.confirm)
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = "" // Return must not stop the agents.
        alert.addButton(withTitle: QuitCopy.Stop.cancel)
        return alert
    }

    static func failureAlert(_ failure: QuitCopy.StopFailure) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = failure.title
        alert.informativeText = failure.body
        alert.addButton(withTitle: QuitCopy.StopFailure.stay)
        alert.addButton(withTitle: QuitCopy.StopFailure.quitAnyway)
        return alert
    }
}
