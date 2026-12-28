/// What the brief "Copied" pill says and how long it stays (JND-181). The Mac and iPhone pills share it.
public enum CopiedFeedback {
    public static let label = "Copied"
    public static let visibleDuration: Duration = .milliseconds(1_600)
    /// Gap between the pill and the bottom of the area copied from, clear of the Feed's "Jump to latest".
    public static let bottomClearance: Double = 52
}

/// Ends the pill's time on screen. Every copy restarts that time, so a quick second copy is never cut
/// short by the first one's dismissal.
@MainActor
public final class CopiedFeedbackTimer {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    private let sleep: Sleep
    private var pending: Task<Void, Never>?
    /// Which restart is current. A sleep that has just ended cannot be cancelled any more, so it is
    /// compared with this before it may expire anything.
    private var current: UInt64 = 0

    public init(sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// Calls `onExpire` after `CopiedFeedback.visibleDuration`, replacing any earlier call still waiting.
    /// The returned task ends when this wait is over, expired or replaced.
    @discardableResult
    public func restart(onExpire: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        cancel()
        let mine = current
        // Holds `self` until the wait ends, at most one visible duration.
        let task = Task {
            do {
                try await self.sleep(CopiedFeedback.visibleDuration)
            } catch {
                return
            }
            guard self.current == mine else { return }
            self.pending = nil
            onExpire()
        }
        pending = task
        return task
    }

    public func cancel() {
        current &+= 1
        pending?.cancel()
        pending = nil
    }
}
