import Foundation
import Testing
@testable import DeskCore

/// The handoff rules on their own: every time is given, nothing waits (JND-168).
@Suite("Voice handoff rules")
struct VoiceHandoffRulesTests {
    private static let timing = VoiceHandoff.Timing()

    private func liveCall(at now: TimeInterval = 100) -> VoiceHandoff {
        var handoff = VoiceHandoff()
        #expect(handoff.sessionReady(sessionId: "s1", now: now) == [])
        #expect(handoff.phase == .live)
        return handoff
    }

    @Test("A path change is checked with a ping, and only the answer to the newest ping counts")
    func probeNeedsFreshPong() {
        var handoff = liveCall()
        let routinePing = handoff.nextPingId()
        #expect(handoff.pathChanged(isUsable: true, now: 200) == [
            .holdUplink, .sendProbe(id: 2), .startTimer(Self.timing.probeTimeout),
        ])
        #expect(handoff.pathChanged(isUsable: true, now: 201) == [.sendProbe(id: 3)], "the first deadline stands")
        #expect(handoff.pong(id: routinePing) == [])
        #expect(handoff.pong(id: 2) == [])
        #expect(handoff.phase == .probing)
        #expect(handoff.pong(id: 3) == [.stopTimer, .releaseUplink])
        #expect(handoff.phase == .live)
        #expect(handoff.pong(id: 3) == [])
    }

    @Test("A server that sends no id back is believed")
    func pongWithoutId() {
        var handoff = liveCall()
        _ = handoff.pathChanged(isUsable: true, now: 200)
        #expect(handoff.pong(id: nil) == [.stopTimer, .releaseUplink])
    }

    @Test("Without an answer the old socket is dropped and the first attempt starts at once")
    func probeTimesOut() {
        var handoff = liveCall()
        _ = handoff.pathChanged(isUsable: true, now: 200)
        #expect(handoff.timerFired(now: 202.5) == [
            .dropLink, .attempt(token: 1), .startTimer(Self.timing.attemptTimeout),
        ])
        #expect(handoff.isReconnecting)
        #expect(handoff.resumeSessionId == "s1")
        handoff.sessionIssued(token: 1, sessionId: "s2")
        #expect(handoff.resumeSessionId == "s2", "a second try must end this session, not the first one")
        #expect(handoff.sessionReady(sessionId: "s2", now: 204) == [.stopTimer, .resumed])
        #expect(handoff.phase == .live)
    }

    @Test("With no network at all it waits for one, and gives up when the time is over")
    func waitsForNetwork() {
        var handoff = liveCall()
        _ = handoff.pathChanged(isUsable: false, now: 200)
        #expect(handoff.timerFired(now: 202.5) == [.dropLink, .startTimer(17.5)])
        #expect(handoff.phase == .waiting)

        var lucky = handoff
        #expect(lucky.pathChanged(isUsable: true, now: 210) == [.attempt(token: 1), .startTimer(8)])

        #expect(handoff.timerFired(now: 220) == [.stopTimer, .end(.timedOut)])
        #expect(handoff.phase == .off)
    }

    @Test("Attempts back off, stay inside the budget, and never share a token")
    func backoffAndBudget() {
        var handoff = liveCall()
        var now: TimeInterval = 200
        var effects = handoff.socketClosed(code: 1006, now: now)
        var tokens: [Int] = []
        var waits: [TimeInterval] = []
        while !effects.contains(.end(.timedOut)) {
            if case .attempt(let token)? = effects.first(where: { if case .attempt = $0 { true } else { false } }) {
                tokens.append(token)
                now += 0.1
                effects = handoff.attemptFailed(token: token, now: now)
                #expect(effects.first == .abandonAttempt || effects.contains(.end(.timedOut)))
            } else if case .startTimer(let wait)? = effects.last {
                waits.append(wait)
                now += wait
                effects = handoff.timerFired(now: now)
            }
            #expect(now <= 200 + Self.timing.budget + 0.2)
            if tokens.count > 50 { break }
        }
        let expectedTokens: [Int] = Array(1...tokens.count)
        #expect(tokens == expectedTokens)
        #expect(waits.prefix(5) == [0.5, 1, 2, 4, 4])
        #expect(handoff.phase == .off)
    }

    @Test("Replies of an earlier attempt, or an earlier handoff, are ignored")
    func lateReplies() {
        var handoff = liveCall()
        _ = handoff.socketClosed(code: 0, now: 200)
        #expect(handoff.token == 1)
        _ = handoff.timerFired(now: 208)
        _ = handoff.timerFired(now: 208.5)
        #expect(handoff.token == 2)
        handoff.sessionIssued(token: 1, sessionId: "late")
        #expect(handoff.resumeSessionId == "s1")
        #expect(handoff.attemptFailed(token: 1, now: 209) == [])
        _ = handoff.sessionReady(sessionId: "s2", now: 210)

        _ = handoff.socketClosed(code: 0, now: 300)
        #expect(handoff.token == 3, "the count goes on, so token 1 never comes back")
        #expect(!handoff.isCurrent(token: 2))
    }

    @Test("Only a lost connection is answered with a new one", arguments: [
        (0, true), (1001, true), (1006, true), (1012, true), (1013, true), (4408, true),
        (1000, false), (1008, false), (1011, false), (4401, false), (4403, false),
    ])
    func closeCodes(code: Int, reconnects: Bool) {
        var handoff = liveCall()
        let effects = handoff.socketClosed(code: code, now: 200)
        if reconnects {
            #expect(effects.first == .dropLink)
        } else {
            #expect(effects == [.stopTimer, .end(.closed(code: code))])
            #expect(handoff.phase == .off)
        }
    }

    @Test("While reconnecting, a failed engine is tried again but a refused device is not")
    func closeCodesWhileReconnecting() {
        var handoff = liveCall()
        _ = handoff.socketClosed(code: 0, now: 200)
        var refused = handoff
        #expect(handoff.socketClosed(code: 1011, now: 201) == [.abandonAttempt, .startTimer(0.5)])
        #expect(refused.socketClosed(code: 4401, now: 201) == [.stopTimer, .end(.closed(code: 4401))])
    }

    @Test("A connection that fails right after it opened does not earn a new budget")
    func flappingEnds() {
        var handoff = liveCall()
        var now: TimeInterval = 200
        var ended = false
        for _ in 0..<200 where !ended {
            var effects = handoff.socketClosed(code: 1013, now: now)
            while case .startTimer(let wait)? = effects.last, handoff.phase == .waiting {
                now += wait
                effects = handoff.timerFired(now: now)
            }
            ended = effects.contains(.end(.timedOut))
            now += 0.2
            _ = handoff.sessionReady(sessionId: "s", now: now)
        }
        #expect(ended)
        #expect(now < 200 + Self.timing.budget + 1)
    }

    @Test("After any mix of events the timers alone always settle the call")
    func alwaysSettles() {
        var random = SeededGenerator(state: 0x5EED)
        for _ in 0..<3_000 {
            var handoff = liveCall(at: 0)
            var now: TimeInterval = 10
            var timer: TimeInterval?
            func note(_ effects: [VoiceHandoff.Effect]) {
                for effect in effects {
                    if case .startTimer(let wait) = effect { timer = now + wait }
                    if effect == .stopTimer { timer = nil }
                }
            }
            for _ in 0..<Int.random(in: 1...12, using: &random) {
                now += TimeInterval.random(in: 0...3, using: &random)
                switch Int.random(in: 0..<6, using: &random) {
                case 0: note(handoff.pathChanged(isUsable: .random(using: &random), now: now))
                case 1: note(handoff.pong(id: Int.random(in: 1...4, using: &random)))
                case 2: note(handoff.socketClosed(code: [0, 1006, 1011, 4408].randomElement(using: &random)!, now: now))
                case 3: note(handoff.attemptFailed(token: handoff.token, now: now))
                case 4: if handoff.phase == .attempting { note(handoff.sessionReady(sessionId: "n", now: now)) }
                default: if timer != nil { note(handoff.timerFired(now: now)) }
                }
                #expect((timer != nil) == (handoff.phase != .off && handoff.phase != .live), "\(handoff.phase)")
            }
            let quietSince = now
            var steps = 0
            while let due = timer, steps < 100 {
                now = max(now, due)
                timer = nil
                note(handoff.timerFired(now: now))
                steps += 1
            }
            #expect(handoff.phase == .live || handoff.phase == .off)
            #expect(now - quietSince <= Self.timing.budget + 0.001)
        }
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    /// SplitMix64.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
