import Foundation

/// Keeps a Live Voice call going when the network under it changes, for example from Wi-Fi to 5G (JND-168).
///
/// The rules alone: no sockets, no tasks, no clock. `VoiceSessionController` feeds it what happened and
/// carries out the effects it returns, in order. The transitions are those proved in TLA+
/// (`VoiceHandoffFixed`):
///
/// - A path change does not end a call. The socket gets `probeTimeout` to prove it still works, and only a
///   pong to the newest probe counts, because an older one may have left before the change.
/// - Replies of a reconnect attempt are bound to its `token`. Tokens are never reused, so a late reply from
///   an earlier attempt, or an earlier handoff, is never taken for the current one.
/// - Every phase but `live` has a deadline, so a handoff always ends: live again, or a clean hang-up.
/// - A close code that means "you may not" or "this call is over" is never answered with a reconnect.
struct VoiceHandoff: Sendable {
    struct Timing: Sendable {
        var probeTimeout: TimeInterval = 2.5
        /// From the first sign of trouble until the call is given up.
        var budget: TimeInterval = 20
        var attemptTimeout: TimeInterval = 8
        /// Wait before each attempt; the last one repeats.
        var backoff: [TimeInterval] = [0, 0.5, 1, 2, 4]
        /// A connection that lasted less than this does not earn a new budget, so one that keeps failing
        /// right after it opened cannot reconnect for ever.
        var stableAfter: TimeInterval = 5
    }

    enum Phase: Sendable, Equatable {
        /// No call, or one that is not up yet, is paused, or streams no audio.
        case off
        case live
        /// The path changed: the uplink is held until a pong or the deadline.
        case probing
        /// The old socket is gone. Waiting for the next attempt, or for a usable network.
        case waiting
        case attempting
    }

    enum End: Sendable, Equatable {
        case closed(code: Int)
        case timedOut
    }

    enum Effect: Sendable, Equatable {
        /// Keep new microphone audio in a short buffer instead of sending it.
        case holdUplink
        case releaseUplink
        case sendProbe(id: Int)
        /// Close the socket without waiting for it, and silence its audio. The audio engine keeps running.
        case dropLink
        case attempt(token: Int)
        /// The current attempt is over: cancel its request and close its socket, if it has one.
        case abandonAttempt
        /// Replaces any earlier timer.
        case startTimer(TimeInterval)
        case stopTimer
        case resumed
        case end(End)
    }

    private(set) var phase: Phase = .off
    private(set) var token = 0
    /// The session the server is to end before it opens the next one.
    private(set) var resumeSessionId: String?

    private let timing: Timing
    private var pingId = 0
    private var probeId: Int?
    private var attempts = 0
    private var deadline: TimeInterval?
    private var liveSince: TimeInterval = 0
    private var isNetworkUsable = true

    init(timing: Timing = Timing()) {
        self.timing = timing
    }

    /// True from the loss of the old socket until the new one is ready.
    var isReconnecting: Bool { phase == .waiting || phase == .attempting }

    /// Every ping of a call has its own id, so a pong to a routine one never answers a probe.
    mutating func nextPingId() -> Int {
        pingId += 1
        return pingId
    }

    /// The call ended, or paused: nothing to keep alive. Network state and tokens carry over.
    mutating func reset() {
        phase = .off
        resumeSessionId = nil
        probeId = nil
        attempts = 0
        deadline = nil
    }

    mutating func sessionReady(sessionId: String?, now: TimeInterval) -> [Effect] {
        if let sessionId, !sessionId.isEmpty { resumeSessionId = sessionId }
        switch phase {
        case .off:
            phase = .live
            liveSince = now
            return []
        case .attempting:
            phase = .live
            liveSince = now
            return [.stopTimer, .resumed]
        case .live, .probing, .waiting:
            return []
        }
    }

    mutating func pathChanged(isUsable: Bool, now: TimeInterval) -> [Effect] {
        isNetworkUsable = isUsable
        switch phase {
        case .off, .attempting:
            return [] // an attempt has its own deadline
        case .live:
            // Probe even without a usable path: a server on this same Mac still answers.
            noteTrouble(now: now)
            phase = .probing
            return [.holdUplink, probe(), .startTimer(timing.probeTimeout)]
        case .probing:
            // The first deadline stands, however often the path changes meanwhile.
            return [probe()]
        case .waiting:
            return isUsable ? beginAttempt(now: now) : scheduleNext(now: now)
        }
    }

    /// `id` is nil from a server that does not send it back.
    mutating func pong(id: Int?) -> [Effect] {
        guard phase == .probing, let probeId, id == nil || id == probeId else { return [] }
        phase = .live
        self.probeId = nil
        return [.stopTimer, .releaseUplink]
    }

    mutating func timerFired(now: TimeInterval) -> [Effect] {
        switch phase {
        case .off, .live:
            return []
        case .probing:
            return drop(now: now)
        case .waiting:
            if isExpired(now: now) { return finish(.timedOut) }
            return isNetworkUsable ? beginAttempt(now: now) : scheduleNext(now: now)
        case .attempting:
            return attemptFailed(token: token, now: now)
        }
    }

    mutating func sessionIssued(token: Int, sessionId: String?) {
        guard isCurrent(token: token), let sessionId, !sessionId.isEmpty else { return }
        resumeSessionId = sessionId
    }

    mutating func attemptFailed(token: Int, now: TimeInterval) -> [Effect] {
        guard isCurrent(token: token) else { return [] }
        phase = .waiting
        return [.abandonAttempt] + scheduleNext(now: now)
    }

    mutating func socketClosed(code: Int, now: TimeInterval) -> [Effect] {
        switch phase {
        case .off, .waiting:
            return []
        case .live, .probing:
            guard Self.isLostConnection(code: code) else { return finish(.closed(code: code)) }
            noteTrouble(now: now)
            return drop(now: now)
        case .attempting:
            // While reconnecting, an engine that could not start is worth another try: the old call may
            // still have been hanging up.
            if code == 1000 || code == DeskCloseCode.deviceRevoked || code == DeskCloseCode.localUnlockExpired {
                return finish(.closed(code: code))
            }
            return attemptFailed(token: token, now: now)
        }
    }

    func isCurrent(token: Int) -> Bool {
        phase == .attempting && token == self.token
    }

    /// The connection was lost, or the server asked for a new one. Not a hang-up, a takeover, a revoked
    /// device, locked private Spaces or a failed engine.
    static func isLostConnection(code: Int) -> Bool {
        [0, 1001, 1005, 1006, 1012, 1013, 1014, 1015, DeskCloseCode.sessionExpired].contains(code)
    }

    // MARK: - Private

    private mutating func noteTrouble(now: TimeInterval) {
        guard phase == .live, deadline == nil || now - liveSince >= timing.stableAfter else { return }
        attempts = 0
        deadline = now + timing.budget
    }

    private mutating func probe() -> Effect {
        let id = nextPingId()
        probeId = id
        return .sendProbe(id: id)
    }

    private mutating func drop(now: TimeInterval) -> [Effect] {
        phase = .waiting
        probeId = nil
        return [.dropLink] + scheduleNext(now: now)
    }

    private func isExpired(now: TimeInterval) -> Bool {
        remaining(now: now) <= 0
    }

    private func remaining(now: TimeInterval) -> TimeInterval {
        (deadline ?? now) - now
    }

    private mutating func scheduleNext(now: TimeInterval) -> [Effect] {
        if isExpired(now: now) { return finish(.timedOut) }
        guard isNetworkUsable else { return [.startTimer(remaining(now: now))] }
        let delay = timing.backoff.isEmpty ? 0 : timing.backoff[min(attempts, timing.backoff.count - 1)]
        return delay > 0
            ? [.startTimer(min(delay, remaining(now: now)))]
            : beginAttempt(now: now)
    }

    private mutating func beginAttempt(now: TimeInterval) -> [Effect] {
        if isExpired(now: now) { return finish(.timedOut) }
        phase = .attempting
        attempts += 1
        token += 1
        return [.attempt(token: token), .startTimer(min(timing.attemptTimeout, remaining(now: now)))]
    }

    private mutating func finish(_ end: End) -> [Effect] {
        reset()
        return [.stopTimer, .end(end)]
    }
}
