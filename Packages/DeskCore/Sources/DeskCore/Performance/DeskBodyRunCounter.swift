import Foundation
import os

/// Counts named events (SwiftUI body runs) and reports them as per-second rates over a rolling
/// one-second window. Thread-safe and deliberately **not** `@Observable`: the debug overlay polls it
/// once a second, so counting a body run can never itself cause another body run.
public final class BodyRunRateMeter: Sendable {
    public struct Rate: Equatable, Sendable {
        public let name: String
        public let perSecond: Int

        public init(name: String, perSecond: Int) {
            self.name = name
            self.perSecond = perSecond
        }
    }

    private struct State {
        var counts: [String: Int] = [:]
        var windowStart: TimeInterval?
        var published: [Rate] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let now: @Sendable () -> TimeInterval

    public init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    /// Records one occurrence of `name`.
    public func record(_ name: String) {
        let t = now()
        state.withLock { s in
            Self.rollIfNeeded(&s, at: t)
            s.counts[name, default: 0] += 1
        }
    }

    /// Rates from the last completed one-second window, highest first. Names with no events in that
    /// window are omitted.
    public func rates() -> [Rate] {
        let t = now()
        return state.withLock { s in
            Self.rollIfNeeded(&s, at: t)
            return s.published
        }
    }

    public func reset() {
        state.withLock { $0 = State() }
    }

    private static func rollIfNeeded(_ s: inout State, at t: TimeInterval) {
        guard let start = s.windowStart else {
            s.windowStart = t
            return
        }
        let elapsed = t - start
        guard elapsed >= 1 else { return }
        if elapsed < 2 {
            s.published = s.counts
                .map { Rate(name: $0.key, perSecond: $0.value) }
                .sorted { $0.perSecond != $1.perSecond ? $0.perSecond > $1.perSecond : $0.name < $1.name }
        } else {
            // More than a whole window passed with no roll: the last window's counts are stale.
            s.published = []
        }
        s.counts.removeAll(keepingCapacity: true)
        s.windowStart = t
    }
}

/// Debug-only body-run counter behind the "body runs per second" overlay (JND-113, roadmap item 1).
///
/// Views call `DeskBodyRunCounter.tick("Sidebar")` at the top of `body`. In Release builds `tick` is
/// an empty inlinable function and the overlay is never shown. In Debug builds the overlay appears
/// only when launched with `-DeskShowBodyRunOverlay YES` (or the matching user default is set), so
/// day-to-day Debug runs look unchanged.
public enum DeskBodyRunCounter {
    public static let overlayDefaultsKey = "DeskShowBodyRunOverlay"

    public static let meter = BodyRunRateMeter()

    #if DEBUG
    public static func tick(_ name: String) {
        meter.record(name)
        DeskSignpost.event("BodyRun")
    }

    public static var isOverlayEnabled: Bool {
        UserDefaults.standard.bool(forKey: overlayDefaultsKey)
    }
    #else
    @inlinable @inline(__always)
    public static func tick(_ name: String) {}

    public static var isOverlayEnabled: Bool { false }
    #endif
}
