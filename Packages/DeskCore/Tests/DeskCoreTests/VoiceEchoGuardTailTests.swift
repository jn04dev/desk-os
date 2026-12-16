import Foundation
import Testing
@testable import DeskCore

/// The jitter cushion (C2-02) can hold the start of a reply for up to 120 ms after receipt. Echo
/// Guard's 0.45 s tail must still cover a full 0.45 s after that audio actually reaches the player.
@Suite("Echo Guard tail runs from playout, not receipt (JND-113 C2-02)")
@MainActor
struct VoiceEchoGuardTailTests {
    private final class FakeMonotonicClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: TimeInterval
        init(_ initial: TimeInterval) { self.value = initial }
        func now() -> TimeInterval { lock.withLock { value } }
        func advance(by delta: TimeInterval) { lock.withLock { value += delta } }
    }

    private static let nativeReady = #"{"type":"ready","sessionId":"s-tail","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#

    private static let speechPCM = Data(repeating: 0x44, count: 640)

    private func makeSpace() -> Space {
        Space(
            spaceKey: "athena", workspaceId: "w-athena", number: 0, label: "ATHENA",
            isAthena: true, focused: false, status: .waiting, summary: "", checklist: [],
            checklistSource: .live, ctxPct: 20, activeOffload: nil, paneCount: 1, tabCount: 1,
            openDecisionCount: 0, blockedCount: 0, local: false, primaryPaneId: "w1:p1",
            panes: [Pane(paneId: "w1:p1", workspaceId: "w-athena", tabId: "t1", title: "ATHENA", agent: .agy, status: .waiting, local: false)],
            feed: [], artifacts: [], updatedAt: 0
        )
    }

    private func startNativeCall(
        clock: FakeMonotonicClock
    ) async throws -> (VoiceSessionController, MockWebSocketTask, MockAudioDuplexEngine) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s-tail","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio,
            monotonicClock: { clock.now() }
        )
        controller.deadMicWatchdogInterval = .seconds(30)
        await controller.start(space: makeSpace())
        ws.pushIncoming(.text(Self.nativeReady))
        for _ in 0..<80 {
            if controller.status == .listening && controller.engineStatus.engine == .nativeCli { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.status == .listening)
        #expect(controller.engineStatus.engine == .nativeCli)
        #expect(controller.echoGuardTailInterval == 0.45)
        return (controller, ws, audio)
    }

    /// Pushes one downlink frame and waits until the engine has it.
    private func receivePlayback(_ ws: MockWebSocketTask, _ audio: MockAudioDuplexEngine) async throws {
        let before = audio.playedFramesCount()
        let frame = try AudioFrameCodec.pack(pcm16: Data(repeating: 0x30, count: 640), sampleRate: 24_000)
        ws.pushIncoming(.data(frame))
        for _ in 0..<80 {
            if audio.playedFramesCount() == before + 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(audio.playedFramesCount() == before + 1)
    }

    /// Sends one loud mic frame and returns the PCM the pump actually put on the wire: zeros while
    /// Echo Guard holds the mic, the speech itself once it is open.
    private func sendSpeech(_ ws: MockWebSocketTask, _ audio: MockAudioDuplexEngine) async throws -> Data {
        let before = ws.sentDataSnapshot().count
        audio.emitMicFrame(Self.speechPCM, rms: 0.25)
        for _ in 0..<80 {
            if ws.sentDataSnapshot().count > before { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let sent = ws.sentDataSnapshot()
        try #require(sent.count == before + 1)
        return try AudioFrameCodec.unpack(try #require(sent.last)).pcm16
    }

    @Test("The tail ends no earlier than 0.45 s after the cushion releases the last held frame")
    func tailRunsFromCushionRelease() async throws {
        let clock = FakeMonotonicClock(1_000.0)
        let (controller, ws, audio) = try await startNativeCall(clock: clock)

        // Last frame received at t = 1000.00; the cushion holds it to its 120 ms limit.
        try await receivePlayback(ws, audio)
        clock.advance(by: 0.12)
        audio.emitPlaybackReleased() // reaches the player at t = 1000.12

        // t = 1000.569: 0.569 s after receipt (a receipt-based tail is long over), but only 0.449 s
        // after release, so the mic is still guarded.
        clock.advance(by: 0.449)
        let guarded = try await sendSpeech(ws, audio)
        #expect(guarded == Data(count: 640))

        // t = 1000.571: 0.451 s after release, the tail is over and speech goes out as spoken.
        clock.advance(by: 0.002)
        let open = try await sendSpeech(ws, audio)
        #expect(open == Self.speechPCM)

        controller.hangUp()
    }

    @Test("The tail ends no earlier than 0.45 s after the player drains the turn")
    func tailRunsFromPlayoutDrained() async throws {
        let clock = FakeMonotonicClock(2_000.0)
        let (controller, ws, audio) = try await startNativeCall(clock: clock)

        // Received at t = 2000.00; the cushion's queue means it finishes playing at t = 2000.10.
        try await receivePlayback(ws, audio)
        clock.advance(by: 0.10)
        audio.emitPlayoutDrained()

        clock.advance(by: 0.449)
        let guarded = try await sendSpeech(ws, audio)
        #expect(guarded == Data(count: 640))

        clock.advance(by: 0.002)
        let open = try await sendSpeech(ws, audio)
        #expect(open == Self.speechPCM)

        controller.hangUp()
    }

    @Test("Barge-in still opens the mic at once, and a late release from the flushed turn cannot re-arm the guard")
    func bargeInIgnoresStaleRelease() async throws {
        let clock = FakeMonotonicClock(3_000.0)
        let (controller, ws, audio) = try await startNativeCall(clock: clock)

        try await receivePlayback(ws, audio)
        let guarded = try await sendSpeech(ws, audio)
        #expect(guarded == Data(count: 640))

        // The user interrupts while the reply plays: playback is flushed and the mic opens at once,
        // even though the engine still reports the release it was in the middle of.
        controller.triggerBargeIn()
        #expect(audio.bargeInFlushCountSnapshot() == 1)
        clock.advance(by: 0.05)
        audio.emitPlaybackReleased()
        let duringBypass = try await sendSpeech(ws, audio)
        #expect(duringBypass == Self.speechPCM)

        // After the 1.5 s barge-in bypass, late engine signals from the flushed turn still do not
        // put the guard back on.
        clock.advance(by: 1.6)
        audio.emitPlaybackReleased()
        audio.emitPlayoutDrained()
        let afterBypass = try await sendSpeech(ws, audio)
        #expect(afterBypass == Self.speechPCM)

        controller.hangUp()
    }
}
