import Foundation
import Observation

// MARK: - Undo window for irreversible agenda actions (Desk 1.5.0, JND-114)
//
// Allow / Approve / Deny in the Mac agenda rail answer an agent for good. They go through this queue,
// which holds the action for a short window (default 2.8 s) so an inline Undo button or Esc can
// cancel a misclick. It carries over the retired Queue view's A/R hotkey pattern: one action is
// pending at a time, and scheduling another commits the earlier one at once.

/// One pending action, as shown in the undo toast.
public struct DeskPendingAction: Equatable, Sendable, Identifiable {
    public let id: UUID
    /// What the action answers (for example `"permission:<id>"`), so a row can show its pending state.
    public let targetID: String
    /// Toast text, for example `"Allow · BETA"`.
    public let label: String

    public init(id: UUID = UUID(), targetID: String, label: String) {
        self.id = id
        self.targetID = targetID
        self.label = label
    }
}

@MainActor
@Observable
public final class DeskUndoableActionQueue {
    public nonisolated static let defaultDelay: Duration = .milliseconds(2_800)

    /// The action waiting out its undo window, if any.
    public private(set) var pending: DeskPendingAction?

    public let delay: Duration
    @ObservationIgnored private var pendingOperation: (@MainActor () async -> Void)?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    /// Operations released for running (by the timer or `commitNow`) but not yet started.
    @ObservationIgnored private var releasedOperations: [UUID: @MainActor () async -> Void] = [:]
    /// Count of operations that have started running (test hook).
    @ObservationIgnored public private(set) var committedCount: Int = 0

    public init(delay: Duration = DeskUndoableActionQueue.defaultDelay) {
        self.delay = delay
    }

    /// Holds `operation` for the undo window, then runs it. An earlier pending action commits at once.
    public func schedule(
        targetID: String,
        label: String,
        operation: @escaping @MainActor () async -> Void
    ) {
        commitNow()
        let action = DeskPendingAction(targetID: targetID, label: label)
        pending = action
        pendingOperation = operation
        let id = action.id
        let delay = self.delay
        // Strong capture on purpose: if the rail (and this queue's owner) goes away mid-window, the
        // user's choice is still sent when the window ends. `cancel()` ends the task early.
        timerTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self.releaseAndRun(id)
        }
    }

    /// Whether `targetID` is the action waiting out its window.
    public func isPending(targetID: String) -> Bool {
        pending?.targetID == targetID
    }

    /// Drops the pending action without running it. Returns `true` when there was one.
    @discardableResult
    public func cancel() -> Bool {
        guard pending != nil else { return false }
        timerTask?.cancel()
        timerTask = nil
        pending = nil
        pendingOperation = nil
        return true
    }

    /// Runs the pending action now instead of at the end of its window (used when its view goes away
    /// or another action is scheduled). Does nothing when nothing is pending.
    public func commitNow() {
        guard let action = pending else { return }
        timerTask?.cancel()
        timerTask = nil
        release(action.id)
        let id = action.id
        // Strong capture: commitNow runs from `onDisappear`, so the owner may be gone before this starts.
        Task {
            await self.runReleased(id)
        }
    }

    private func releaseAndRun(_ id: UUID) async {
        guard pending?.id == id else { return }
        timerTask = nil
        release(id)
        await runReleased(id)
    }

    /// Moves the pending operation out of the pending slot, so a cancel can no longer reach it and it
    /// can run at most once.
    private func release(_ id: UUID) {
        guard pending?.id == id, let operation = pendingOperation else { return }
        pending = nil
        pendingOperation = nil
        releasedOperations[id] = operation
    }

    private func runReleased(_ id: UUID) async {
        guard let operation = releasedOperations.removeValue(forKey: id) else { return }
        committedCount += 1
        await operation()
    }
}
