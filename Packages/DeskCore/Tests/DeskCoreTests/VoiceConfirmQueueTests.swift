import Foundation
import Testing
@testable import DeskCore

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 1_000
    var now: TimeInterval { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
}

private func card(_ id: String, kind: String = "send", boundary: String = "voice_dispatch", decisionId: String? = nil) -> String {
    let decision = decisionId.map { "\"\($0)\"" } ?? "null"
    let event = kind == "send" ? "confirm_send" : "confirm_decision"
    return #"{"type":"\#(event)","confirm":{"confirmId":"\#(id)","kind":"\#(kind)","space":"CORE API","paneId":"w1:p1","decisionId":\#(decision),"question":null,"text":"task \#(id)","yes":false,"boundary":"\#(boundary)","expiresAt":0}}"#
}

/// A live call with a fake socket, playing the server.
@MainActor
private struct Call {
    let clock = TestClock()
    let ws = MockWebSocketTask()
    let controller: VoiceSessionController

    init() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1"}"#.utf8), 200)
        }
        let clock = self.clock
        controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: MockAudioDuplexEngine(),
            monotonicClock: { clock.now }
        )
        await controller.start(space: nil)
    }

    func receive(_ events: String..., until: () -> Bool) async -> Bool {
        for event in events { ws.pushIncoming(.text(event)) }
        return await pollUntil(until)
    }

    /// The answers sent to the server, as `confirmId:approved`.
    var answers: [String] {
        ws.sentTextsSnapshot().compactMap { text in
            guard let dict = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let id = dict["confirmId"] as? String, let approved = dict["approved"] as? Bool
            else { return nil }
            return "\(id):\(approved)"
        }
    }

    func answered(_ count: Int) async -> Bool { await pollUntil { answers.count >= count } }
}

@Suite("Voice confirmation cards")
@MainActor
struct VoiceConfirmQueueTests {
    @Test("A second card waits behind the first instead of replacing it")
    func cardsQueue() async throws {
        let call = try await Call()
        #expect(await call.receive(card("a"), card("b"), until: { call.controller.pendingConfirms.count == 2 }))
        #expect(call.controller.pendingConfirm?.confirmId == "a")

        await call.controller.resolvePendingConfirm(confirmId: "a", approved: true)
        #expect(await call.answered(1))
        #expect(call.answers == ["a:true"])
        #expect(call.controller.pendingConfirm?.confirmId == "b")
    }

    @Test("An answer only counts for the card that is shown")
    func answerIsBoundToTheShownCard() async throws {
        let call = try await Call()
        #expect(await call.receive(card("a"), card("b"), until: { call.controller.pendingConfirms.count == 2 }))
        await call.controller.resolvePendingConfirm(confirmId: "b", approved: true)
        #expect(call.answers.isEmpty)
        #expect(call.controller.pendingConfirms.map(\.confirmId) == ["a", "b"])
    }

    @Test("A double tap on Approve does not approve the card that moves up")
    func noDoubleTapApproval() async throws {
        let call = try await Call()
        #expect(await call.receive(card("a"), card("b"), until: { call.controller.pendingConfirms.count == 2 }))
        await call.controller.resolvePendingConfirm(confirmId: "a", approved: true)
        await call.controller.resolvePendingConfirm(confirmId: "b", approved: true)
        #expect(call.controller.pendingConfirm?.confirmId == "b")

        call.clock.advance(1)
        await call.controller.resolvePendingConfirm(confirmId: "b", approved: true)
        #expect(await call.answered(2))
        #expect(call.answers.sorted() == ["a:true", "b:true"])
        #expect(call.controller.pendingConfirm == nil)
    }

    @Test("Cancel works at once on a card that moved up")
    func cancelIsNeverHeldBack() async throws {
        let call = try await Call()
        #expect(await call.receive(card("a"), card("b"), until: { call.controller.pendingConfirms.count == 2 }))
        await call.controller.resolvePendingConfirm(confirmId: "a", approved: false)
        await call.controller.resolvePendingConfirm(confirmId: "b", approved: false)
        #expect(await call.answered(2))
        #expect(call.controller.pendingConfirm == nil)
    }

    @Test("A newer answer to the same decision replaces the older card")
    func newerDecisionReplaces() async throws {
        let call = try await Call()
        #expect(await call.receive(
            card("a", kind: "decision", decisionId: "d1"),
            card("b", kind: "decision", decisionId: "d1"),
            until: { call.controller.pendingConfirm?.confirmId == "b" }
        ))
        #expect(call.controller.pendingConfirms.map(\.confirmId) == ["b"])
    }

    @Test("A decision card with no decision id replaces nothing")
    func unnamedDecisionKeepsOtherCards() async throws {
        let call = try await Call()
        #expect(await call.receive(
            card("a"),
            card("b", kind: "decision"),
            until: { call.controller.pendingConfirms.contains { $0.confirmId == "b" } }
        ))
        #expect(call.controller.pendingConfirms.map(\.confirmId) == ["a", "b"])
    }

    @Test("A card the server has let expire no longer blocks the next one")
    func expiredCardsLeave() async throws {
        let call = try await Call()
        #expect(await call.receive(card("a"), until: { call.controller.pendingConfirm != nil }))
        call.clock.advance(59)
        #expect(await call.receive(card("b"), until: { call.controller.pendingConfirms.count == 2 }))
        call.clock.advance(1)
        call.controller.dropExpiredConfirms()
        #expect(call.controller.pendingConfirms.map(\.confirmId) == ["b"])
    }

    @Test("A card put back after its call ended, or after it expired, is not shown again")
    func staleCardsAreNotPutBack() throws {
        let confirm = VoicePendingConfirm(
            confirmId: "a", kind: .send, space: "S", paneId: nil, decisionId: nil, question: nil,
            text: "t", yes: false, boundary: "voice_dispatch", expiresAt: 0
        )
        var queue = VoiceConfirmQueue()
        queue.add(confirm, now: 0)
        let firstTap = queue.take(confirmId: "a", approved: true, now: 1)
        let earlier = try #require(firstTap)
        queue.clear()
        _ = queue.putBack(earlier, now: 2)
        #expect(queue.cards.isEmpty)

        queue.add(confirm, now: 10)
        let secondTap = queue.take(confirmId: "a", approved: true, now: 11)
        let late = try #require(secondTap)
        _ = queue.putBack(late, now: 70)
        #expect(queue.cards.isEmpty)
    }

    @Test("Hanging up drops every card")
    func hangUpClears() async throws {
        let call = try await Call()
        #expect(await call.receive(card("a"), card("b"), until: { call.controller.pendingConfirms.count == 2 }))
        call.controller.hangUp()
        #expect(call.controller.pendingConfirms.isEmpty)
    }

    @Test("A dispatched task is titled as a task, not as a message")
    func titles() {
        func title(_ kind: VoiceConfirmKind, _ boundary: String?) -> String {
            VoicePendingConfirm(
                confirmId: "a", kind: kind, space: "S", paneId: nil, decisionId: nil, question: nil,
                text: "t", yes: false, boundary: boundary, expiresAt: 0
            ).cardTitle
        }
        #expect(title(.send, "voice_dispatch") == "CONFIRM TASK")
        #expect(title(.send, "voice_send") == "CONFIRM VOICE SEND")
        #expect(title(.decision, nil) == "CONFIRM DECISION")
    }

    @Test("Results of a dispatched task are reported as a task")
    func dispatchResults() async throws {
        let call = try await Call()
        #expect(await call.receive(
            #"{"type":"action_result","action":"dispatch_work","delivered":false,"cancelled":true}"#,
            until: { call.controller.transcriptLines.last?.text == "Task cancelled." }
        ))
        #expect(await call.receive(
            #"{"type":"action_result","action":"dispatch_work","delivered":false,"error":"internal detail"}"#,
            until: { call.controller.errorMessage == "The task may not have started. Check the Space before asking again." }
        ))
    }
}
