import Foundation
import Testing
@testable import DeskCore

private func grid(_ cols: Int, _ rows: Int) -> TerminalGridSize { TerminalGridSize(cols: cols, rows: rows)! }

private func state(
    _ role: TerminalControlState.Role, generation: Int = 1, reason: TerminalControlState.Reason? = nil
) -> TerminalControlState {
    TerminalControlState(paneId: "w1:p1", role: role, generation: generation, cols: 100, rows: 30, reason: reason)
}

@Suite("Who may change the size of a terminal (JND-216)")
struct TerminalSizeNegotiatorTests {
    /// Connected, with a view of 100 by 30, and nothing asked.
    private func watching() -> TerminalSizeNegotiator {
        var size = TerminalSizeNegotiator()
        #expect(size.connected() == nil)
        #expect(size.viewChanged(to: grid(100, 30)) == nil)
        return size
    }

    private func controlling() -> TerminalSizeNegotiator {
        var size = watching()
        #expect(size.activate() == .control(grid(100, 30), takeover: false))
        #expect(size.received(state(.controller)) == nil)
        #expect(size.status == .controlling)
        return size
    }

    @Test("A viewer that only looks never sends a word, however often its view changes")
    func looking() {
        var size = watching()
        for cols in 40..<60 { #expect(size.viewChanged(to: grid(cols, 20)) == nil) }
        #expect(size.status == .unknown)
        #expect(size.leave() == nil)
    }

    @Test("The first use asks once and without taking the size from anybody")
    func firstUse() {
        var size = watching()
        #expect(size.activate() == .control(grid(100, 30), takeover: false))
        #expect(size.activate() == nil)
        #expect(size.viewChanged(to: grid(90, 30)) == nil, "no resize before the server gave the size")
        #expect(size.received(state(.controller)) == .resize(grid(90, 30)), "then the size of now")
    }

    @Test("A use before the connection or before the first layout asks as soon as both are there")
    func early() {
        var size = TerminalSizeNegotiator()
        #expect(size.activate() == nil)
        #expect(size.connected() == nil)
        #expect(size.viewChanged(to: grid(80, 24)) == .control(grid(80, 24), takeover: false))
        #expect(size.viewChanged(to: grid(81, 24)) == nil)
    }

    @Test("Only the controller sends resizes, and none twice")
    func resizes() {
        var size = controlling()
        #expect(size.viewChanged(to: grid(120, 40)) == .resize(grid(120, 40)))
        #expect(size.viewChanged(to: grid(120, 40)) == nil)
        #expect(size.received(state(.waiting, generation: 2)) == nil)
        #expect(size.status == .waiting)
        #expect(size.viewChanged(to: grid(60, 20)) == nil)
    }

    @Test("The same message twice changes nothing", arguments: [
        state(.controller), state(.waiting), state(.observer), state(.observer, reason: .takenOver),
        state(.observer, reason: .heldElsewhere), state(.observer, reason: .notAllowed), state(.observer, reason: .invalid),
    ])
    func duplicates(message: TerminalControlState) {
        var size = controlling()
        _ = size.received(message)
        let after = size.status
        for _ in 0..<3 { #expect(size.received(message) == nil) }
        #expect(size.status == after)
    }

    @Test("A late message from before a change of hands is ignored")
    func late() {
        var size = controlling()
        _ = size.received(state(.observer, generation: 5, reason: .takenOver))
        #expect(size.received(state(.controller, generation: 4)) == nil)
        #expect(size.status == .takenOver)
    }

    @Test("After a refusal typing never asks again, only the button does", arguments: [
        (TerminalControlState.Reason.takenOver, TerminalSizeStatus.takenOver),
        (.heldElsewhere, .heldElsewhere), (.notAllowed, .notAllowed),
    ])
    func refusals(reason: TerminalControlState.Reason, status: TerminalSizeStatus) {
        var size = controlling()
        #expect(size.received(state(.observer, generation: 2, reason: reason)) == nil)
        #expect(size.status == status)
        #expect(size.activate() == nil)
        #expect(size.viewChanged(to: grid(70, 20)) == nil)
        // A plain observer message about something else does not take the refusal back.
        #expect(size.received(state(.observer, generation: 2)) == nil)
        #expect(size.status == status && size.activate() == nil)
        #expect(size.switchOn(takeover: true) == .control(grid(70, 20), takeover: true))
    }

    @Test("A new connection asks again for who had the size, but never takes it over")
    func reconnect() {
        var size = controlling()
        size.disconnected()
        #expect(size.status == .watching)
        #expect(size.viewChanged(to: grid(110, 30)) == nil, "nothing to send to")
        #expect(size.connected() == .control(grid(110, 30), takeover: false))
        // A server that started again counts from the beginning.
        #expect(size.received(state(.controller, generation: 0)) == nil)
        #expect(size.status == .controlling)
    }

    @Test("A new connection stays quiet for a viewer that was refused")
    func reconnectAfterRefusal() {
        var size = controlling()
        _ = size.received(state(.observer, generation: 2, reason: .takenOver))
        size.disconnected()
        #expect(size.status == .takenOver)
        #expect(size.connected() == nil)
    }

    @Test("A connection with a biometric proof asks again after a refusal for want of one, and after no other (JND-218)", arguments: [
        (TerminalControlState.Reason.notAllowed, true), (.takenOver, false), (.heldElsewhere, false),
    ])
    func unlocked(reason: TerminalControlState.Reason, asks: Bool) {
        var size = controlling()
        _ = size.received(state(.observer, generation: 2, reason: reason))
        size.disconnected()
        size.unlocked()
        #expect(size.connected() == (asks ? .control(grid(100, 30), takeover: false) : nil))
    }

    @Test("Switched off, the size is given back, and typing does not take it again")
    func switchedOff() {
        var size = controlling()
        #expect(size.switchOff() == .release)
        #expect(size.status == .watching)
        // The answer to an earlier message may still come.
        #expect(size.received(state(.controller, generation: 1)) == nil)
        #expect(size.status == .watching && size.activate() == nil)
        size.disconnected()
        #expect(size.connected() == nil)
        #expect(size.switchOn(takeover: false) == .control(grid(100, 30), takeover: false))
    }

    @Test("Leaving gives back only what was asked for on this connection")
    func leaving() {
        var asked = watching()
        _ = asked.activate()
        #expect(asked.leave() == .release, "the server may have given it already")
        // The next pane starts from the beginning.
        #expect(asked.status == .unknown && asked.connected() == nil)

        var gone = controlling()
        gone.disconnected()
        #expect(gone.leave() == nil)
    }

    @Test("A server from before these messages says nothing, and Desk shows nothing")
    func olderServer() {
        var size = watching()
        _ = size.activate()
        #expect(size.viewChanged(to: grid(90, 25)) == nil)
        #expect(size.status == .unknown)
    }

    @Test("Sizes stay inside the limits of the server")
    func limits() {
        #expect(TerminalGridSize(cols: 0, rows: 24) == nil && TerminalGridSize(cols: 80, rows: -1) == nil)
        #expect(TerminalGridSize(cols: 3, rows: 1) == grid(20, 5))
        #expect(TerminalGridSize(cols: 9_999, rows: 9_999) == grid(500, 200))
    }

    @Test("The messages are what the server reads")
    func json() throws {
        func object(_ command: TerminalSizeNegotiator.Command) throws -> NSDictionary {
            try #require(try JSONSerialization.jsonObject(with: Data(command.json.utf8)) as? NSDictionary)
        }
        #expect(try object(.control(grid(80, 24), takeover: true)) == ["type": "control", "cols": 80, "rows": 24, "takeover": true])
        #expect(try object(.resize(grid(81, 25))) == ["type": "resize", "cols": 81, "rows": 25])
        #expect(try object(.release) == ["type": "release_control"])
    }

    @Test("A control_state with a hint or a reason from a later server still says the role")
    func decoding() throws {
        func decode(_ json: String) throws -> TerminalWsServerMessage {
            try JSONDecoder().decode(TerminalWsServerMessage.self, from: Data(json.utf8))
        }
        #expect(
            try decode(#"{"type":"control_state","paneId":"w1:p1","role":"observer","generation":4,"cols":90,"rows":20,"streaming":true,"reason":"held_elsewhere"}"#)
                == .controlState(TerminalControlState(paneId: "w1:p1", role: .observer, generation: 4, cols: 90, rows: 20, streaming: true, reason: .heldElsewhere))
        )
        #expect(
            try decode(#"{"type":"control_state","paneId":"w1:p1","role":"waiting","generation":4,"streaming":"soon","reason":"moon_phase"}"#)
                == .controlState(TerminalControlState(paneId: "w1:p1", role: .waiting, generation: 4))
        )
    }
}

@Suite("The size of a terminal as its view shows it (JND-216)")
@MainActor
struct TerminalSizeModelTests {
    private actor Log {
        private(set) var requests: [TerminalSizeRequest] = []
        func add(_ request: TerminalSizeRequest) { requests.append(request) }
    }

    /// Everything the model sent, once it sent `count` requests.
    private func requests(_ log: Log, _ count: Int) async throws -> [TerminalSizeRequest] {
        for _ in 0..<1000 where await log.requests.count < count { try await Task.sleep(for: .milliseconds(2)) }
        return await log.requests
    }

    @Test("A size from before the start is not lost, and requests keep their order")
    func order() async throws {
        let model = TerminalSizeModel(), log = Log()
        model.viewChanged(cols: 80, rows: 24)
        model.start { await log.add($0) }
        model.activate()
        for cols in 81...100 { model.viewChanged(cols: cols, rows: 24) }
        model.viewChanged(cols: 100, rows: 24)
        let sent = try await requests(log, 22)
        #expect(sent == [.viewChanged(grid(80, 24)), .activate] + (81...100).map { .viewChanged(grid($0, 24)) })
        model.stop()
    }

    @Test("The button takes the size from another viewer only when another one has it", arguments: [
        (TerminalSizeStatus.watching, TerminalSizeRequest.switchOn(takeover: false)),
        (.notAllowed, .switchOn(takeover: false)), (.waiting, .switchOn(takeover: true)),
        (.takenOver, .switchOn(takeover: true)), (.heldElsewhere, .switchOn(takeover: true)), (.controlling, .switchOff),
    ])
    func button(status: TerminalSizeStatus, request: TerminalSizeRequest) async throws {
        let model = TerminalSizeModel(), log = Log()
        model.start { await log.add($0) }
        model.received(status)
        model.toggle()
        #expect(try await requests(log, 1) == [request])
        model.stop()
    }

    @Test("After the view left its pane nothing counts any more")
    func stopped() async throws {
        let model = TerminalSizeModel(), log = Log()
        model.start { await log.add($0) }
        model.received(.controlling)
        model.stop()
        #expect(model.status == .unknown)
        model.received(.controlling)
        model.activate()
        model.toggle()
        try await Task.sleep(for: .milliseconds(30))
        #expect(model.status == .unknown)
        #expect(await log.requests.isEmpty)
    }
}
