import Foundation
import os

extension SnapshotStreamEvent {
    var isSnapshot: Bool {
        if case .snapshot = self { return true }
        return false
    }
}

/// Latest-wins queue of snapshot-stream events waiting for the main actor (JND-113, A-03).
///
/// Every `.snapshot` event already carries a complete snapshot (`SnapshotStreamClient` applies deltas
/// on its own actor before calling back), so when several are waiting only the newest matters: a
/// `.snapshot` that follows another `.snapshot` replaces it. Every other event (`connected`,
/// `disconnected`, `deviceRevoked`, `localUnlockExpired`) is kept, in arrival order relative to the
/// snapshots around it.
struct SnapshotEventQueue: Sendable {
    private(set) var pending: [SnapshotStreamEvent] = []

    /// Adds `event`. Returns `true` when the queue was empty, meaning the caller must schedule one drain.
    mutating func enqueue(_ event: SnapshotStreamEvent) -> Bool {
        let wasEmpty = pending.isEmpty
        if event.isSnapshot, pending.last?.isSnapshot == true {
            pending[pending.count - 1] = event
        } else {
            pending.append(event)
        }
        return wasEmpty
    }

    /// Removes and returns everything waiting, oldest first.
    mutating func drain() -> [SnapshotStreamEvent] {
        let events = pending
        pending = []
        return events
    }
}

/// Thread-safe `SnapshotEventQueue` shared by the socket callback (any thread) and the main-actor drain.
/// One inbox per stream generation.
final class SnapshotEventInbox: Sendable {
    private let queue = OSAllocatedUnfairLock(initialState: SnapshotEventQueue())

    /// Returns `true` when the caller must schedule a drain (the inbox was empty).
    func enqueue(_ event: SnapshotStreamEvent) -> Bool {
        queue.withLock { $0.enqueue(event) }
    }

    func drain() -> [SnapshotStreamEvent] {
        queue.withLock { $0.drain() }
    }
}
