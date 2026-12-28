import Foundation

/// The names under which alerts are known to the system, without the prefix of the app. A resolved alert is
/// found and taken back by its name.
public enum DeskAlertName {
    public static func decision(_ id: String) -> String { "decision.\(id)" }

    public static func blocked(spaceKey: String, promptId: String? = nil) -> String {
        promptId.map { "blocked.\(spaceKey).\($0)" } ?? "blocked.\(spaceKey)"
    }

    /// The identifiers of alerts that are over. Whatever else the app has there is left alone.
    public static func stale(_ identifiers: [String], prefix: String, open: Set<String>) -> [String] {
        identifiers.filter { id in
            guard id.hasPrefix(prefix) else { return false }
            let name = String(id.dropFirst(prefix.count))
            return (name.hasPrefix("decision.") || name.hasPrefix("blocked.")) && !open.contains(name)
        }
    }
}

public extension DeskBlockedAlertPayload {
    var name: String { DeskAlertName.blocked(spaceKey: space.spaceKey, promptId: prompt?.id) }
}

public extension DeskAlertBatch {
    var names: Set<String> {
        Set(newDecisions.map { DeskAlertName.decision($0.id) } + newBlockers.map(\.name))
    }

    /// Splits the batch into the alerts whose name passes and the others.
    func split(_ passes: (String) -> Bool) -> (DeskAlertBatch, DeskAlertBatch) {
        func half(_ wanted: Bool) -> DeskAlertBatch {
            DeskAlertBatch(
                newDecisions: newDecisions.filter { passes(DeskAlertName.decision($0.id)) == wanted },
                newBlockers: newBlockers.filter { passes($0.name) == wanted }
            )
        }
        return (half(true), half(false))
    }
}

/// Decides when an alert rings on this device, and which alerts are still true (JND-146).
///
/// While somebody is at the Mac, the phone does not ring. It gives the alert to iOS with a delay instead, and
/// puts that delay off as long as the server says the Mac is in use. So nothing can get lost: when the phone
/// sleeps, loses the server or is closed, iOS shows the alert after `failOpenDelay` by itself.
public struct DeskAlertDelivery: Sendable {
    public static let failOpenDelay: TimeInterval = 180
    /// How often a waiting alert is checked again and put off.
    public static let recheckInterval: TimeInterval = 60

    public struct Step: Sendable {
        /// Show these now.
        public var ring = DeskAlertBatch.empty
        /// When given: exactly these wait from now on, and iOS shows them after `failOpenDelay`.
        public var ringLater: DeskAlertBatch?
        /// Every alert that is still true, when that changed. Any other one can go.
        public var openNames: Set<String>?
    }

    private struct Held {
        /// Name to "is private": a Space that turns private needs its alert written again.
        let alerts: [String: Bool]
        let since: Date
    }

    private var tracker = DeskAlertTracker()
    private var held: Held?
    private var openNames: Set<String>?

    public init() {}

    public var isHolding: Bool { held != nil }

    /// False once iOS has shown the waiting alerts by itself.
    public func isHolding(at now: Date) -> Bool {
        held.map { now < $0.since + Self.failOpenDelay } ?? false
    }

    /// `holds` is false on a device that always alerts, such as the Mac.
    public mutating func ingest(_ snap: DeskSnapshot, holds: Bool, now: Date) -> Step {
        guard !DeskAlertTracker.saysNothing(snap) else { return Step() }
        var step = Step()
        let found = tracker.ingest(snap)
        let open = Self.openNames(snap, tracker: tracker)
        if open != openNames {
            openNames = open
            step.openNames = open
        }

        // An alert of a settled Space waits until the Space is back.
        let (current, settled) = found.split(open.contains)
        var new = current
        tracker.forget(settled)
        if let held, !isHolding(at: now) {
            new = new.split { held.alerts[$0] == nil }.0
        }
        guard holds, snap.attendance?.macActive == true, !new.isEmpty else {
            // Once the time is up iOS shows them, maybe a moment late. Taking them back now could lose one.
            if isHolding(at: now) { step.ringLater = .empty }
            held = nil
            step.ring = new
            return step
        }

        tracker.forget(new)
        let alerts = Dictionary(
            new.newDecisions.map { (DeskAlertName.decision($0.id), $0.local) } + new.newBlockers.map { ($0.name, $0.space.isPrivateLocal) },
            uniquingKeysWith: { $0 || $1 }
        )
        // A little early, so that a check every `recheckInterval` always counts.
        if let held, held.alerts == alerts, now < held.since + Self.recheckInterval - 5 { return step }
        held = Held(alerts: alerts, since: now)
        step.ringLater = new
        return step
    }

    static func openNames(_ snap: DeskSnapshot, tracker: DeskAlertTracker) -> Set<String> {
        let settledIds = Set((snap.inbox?.settled ?? []).map(\.workspaceId))
        let settledKeys = Set(snap.spaces.filter { settledIds.contains($0.workspaceId) }.map(\.spaceKey))
        let decisions = snap.openDecisions.filter { !settledKeys.contains($0.spaceKey) }.map { DeskAlertName.decision($0.id) }
        return tracker.activeBlockerNames.filter { !settledKeys.contains($0.key) }.values.reduce(into: Set(decisions)) { $0.formUnion($1) }
    }
}
