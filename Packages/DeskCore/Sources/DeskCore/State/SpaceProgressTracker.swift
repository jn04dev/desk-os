import Foundation
import Observation

/// What the progress pill in the iPhone header says.
public struct SpaceProgress: Equatable, Sendable {
    public enum Phase: Sendable { case working, done }

    public let spaceKey: String
    public let label: String
    public let phase: Phase
    /// The work runs in another Space than the one on screen.
    public let isElsewhere: Bool

    public var title: String {
        let text = phase == .working ? "Working..." : "Done"
        return isElsewhere ? "\(label): \(text)" : text
    }
}

/// Follows two pieces of work from "Working..." to "Done": the last task that Live Voice handed to another
/// Space, and the turn in the Space on screen. The first wins, because nothing else on screen shows it.
///
/// Snapshots say when an agent works. A completion event only adds turns so short that no snapshot saw them.
@MainActor
@Observable
public final class SpaceProgressTracker {
    enum VoiceEvent: Equatable, Sendable {
        case dispatched(label: String)
        case finished(AgentCompletion)
    }

    private struct Work: Equatable {
        let spaceKey: String
        var label = ""
        let since: Date
        var hasStarted = false
        var isBlocked = false
        var idleSince: Date?
        var doneAt: Date?

        /// When to give up on a handed-over task that no snapshot shows as started.
        var startDeadline: Date? {
            doneAt == nil && !hasStarted && !isBlocked ? since.addingTimeInterval(SpaceProgressTracker.startSeconds) : nil
        }

        var phase: SpaceProgress.Phase? {
            if doneAt != nil { return .done }
            return hasStarted && !isBlocked ? .working : nil
        }
    }

    /// Agents show idle for a moment between two steps.
    static let settleSeconds: TimeInterval = 2
    static let doneHereSeconds: TimeInterval = 6
    static let doneElsewhereSeconds: TimeInterval = 300
    /// A task that no snapshot shows as started by then was over at once, or never began.
    nonisolated static let startSeconds: TimeInterval = 30

    public private(set) var pill: SpaceProgress?
    /// Goes up when the reader taps the pill of the Space on screen. The Feed then scrolls to its end.
    public private(set) var jumpToLatestRequests = 0

    @ObservationIgnored private var viewed: Work?
    @ObservationIgnored private var dispatched: Work?
    /// When the timer fires next. Always later than the last `refresh()`, or it would spin. Read by tests.
    @ObservationIgnored private(set) var nextChange: Date?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date

    init(now: @escaping () -> Date) {
        self.now = now
    }

    public func requestJumpToLatest() {
        jumpToLatestRequests += 1
    }

    /// Call it for every snapshot and every change of the Space on screen.
    func observe(spaces: [Space], viewedKey: String?) {
        let date = now()
        if viewed?.spaceKey != viewedKey {
            viewed = viewedKey.map { Work(spaceKey: $0, since: date) }
            // Opening the Space of a running task keeps its pill. Opening a finished one is having seen it.
            if let opened = dispatched, opened.spaceKey == viewedKey, opened.doneAt == nil {
                viewed?.hasStarted = opened.hasStarted
            }
        }
        if dispatched?.spaceKey == viewedKey { dispatched = nil }
        viewed = viewed.flatMap { Self.updated($0, from: spaces, at: date) }
        dispatched = dispatched.flatMap { work in
            spaces.contains { $0.spaceKey == work.spaceKey && $0.isVoiceSealed } ? nil : Self.updated(work, from: spaces, at: date)
        }
        refresh()
    }

    func handle(_ event: VoiceEvent, spaces: [Space]) {
        switch event {
        case .dispatched(let label):
            let matches = spaces.filter { $0.label == label && !$0.isVoiceSealed }
            guard matches.count == 1, let space = matches.first, space.spaceKey != viewed?.spaceKey else { return }
            // The task was delivered, so it counts as started until a snapshot says more.
            dispatched = Self.updated(Work(spaceKey: space.spaceKey, since: now()), from: spaces, at: now())
        case .finished(let completion):
            guard let space = spaces.first(where: { $0.spaceKey == completion.spaceKey }), Self.isIdle(space) else { return }
            if viewed?.spaceKey == space.spaceKey { finish(&viewed) }
            if dispatched?.spaceKey == space.spaceKey { finish(&dispatched) }
        }
        refresh()
    }

    /// Applies what only the passing of time changes, publishes the pill and waits for the next such change.
    func refresh() {
        let date = now()
        Self.settle(&viewed, doneSeconds: Self.doneHereSeconds, at: date)
        Self.settle(&dispatched, doneSeconds: Self.doneElsewhereSeconds, at: date)
        if let deadline = dispatched?.startDeadline, date >= deadline { dispatched = nil }

        let next = Self.progress(dispatched, phase: dispatched.flatMap { $0.phase ?? ($0.isBlocked ? nil : .working) }, isElsewhere: true)
            ?? Self.progress(viewed, phase: viewed?.phase, isElsewhere: false)
        if pill != next { pill = next }

        timer?.cancel()
        timer = nil
        let changes = [
            viewed?.idleSince?.addingTimeInterval(Self.settleSeconds),
            viewed?.doneAt?.addingTimeInterval(Self.doneHereSeconds),
            dispatched?.idleSince?.addingTimeInterval(Self.settleSeconds),
            dispatched?.doneAt?.addingTimeInterval(Self.doneElsewhereSeconds),
            dispatched?.startDeadline,
        ]
        nextChange = changes.compactMap { $0 }.min()
        guard let nextChange else { return }
        let delay = max(0.05, nextChange.timeIntervalSince(date))
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    // MARK: - Private

    private func finish(_ work: inout Work?) {
        guard work?.doneAt == nil else { return }
        work?.hasStarted = true
        work?.idleSince = nil
        work?.doneAt = now()
    }

    private static func isIdle(_ space: Space) -> Bool {
        !space.isActivelyWorking && !space.isBlocked && (space.status == .idle || space.status == .done)
    }

    /// `nil` once the Space is gone.
    private static func updated(_ work: Work, from spaces: [Space], at date: Date) -> Work? {
        guard let space = spaces.first(where: { $0.spaceKey == work.spaceKey }) else { return nil }
        var next = work
        next.label = space.label
        next.isBlocked = false
        if space.isActivelyWorking {
            next.hasStarted = true
            next.idleSince = nil
            next.doneAt = nil
        } else if isIdle(space) {
            if next.hasStarted, next.doneAt == nil { next.idleSince = next.idleSince ?? date }
        } else if space.isBlocked || space.status == .waiting {
            next.isBlocked = true // the turn is not over: it waits for the owner
            next.idleSince = nil
        } else {
            next.hasStarted = false // stopped, or not known: nothing was finished
            next.idleSince = nil
        }
        return next
    }

    private static func settle(_ work: inout Work?, doneSeconds: TimeInterval, at date: Date) {
        if let idle = work?.idleSince, date.timeIntervalSince(idle) >= settleSeconds {
            work?.idleSince = nil
            work?.doneAt = date
        }
        if let done = work?.doneAt, date.timeIntervalSince(done) >= doneSeconds {
            work?.doneAt = nil
            work?.hasStarted = false
        }
    }

    private static func progress(_ work: Work?, phase: SpaceProgress.Phase?, isElsewhere: Bool) -> SpaceProgress? {
        guard let work, let phase else { return nil }
        return SpaceProgress(spaceKey: work.spaceKey, label: work.label, phase: phase, isElsewhere: isElsewhere)
    }
}
