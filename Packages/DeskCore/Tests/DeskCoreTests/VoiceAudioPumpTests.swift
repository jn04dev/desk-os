import Foundation
import Observation
import Testing
@testable import DeskCore

private final class PumpTestFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

@Suite("Live Voice audio pump runs off the main actor (JND-113 C2-01, C2-03, C2-10)")
@MainActor
struct VoiceAudioPumpTests {
    private static let cloudReady = #"{"type":"ready","sessionId":"s-pump","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"gemini_live","label":"Gemini Live","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#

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

    private func startLiveCall() async throws -> (VoiceSessionController, MockWebSocketTask, MockAudioDuplexEngine) {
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
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s-pump","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )
        controller.deadMicWatchdogInterval = .seconds(30)
        // These tests speak and play at once, which Echo Guard would answer with silence.
        controller.setEchoGuardEnabled(false)
        await controller.start(space: makeSpace())
        ws.pushIncoming(.text(Self.cloudReady))
        for _ in 0..<80 {
            if controller.status == .listening { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.status == .listening)
        return (controller, ws, audio)
    }

    nonisolated private static func micFrame(_ index: Int) -> Data {
        var sample = Int16(1000 + index).littleEndian
        return Data(bytes: &sample, count: 2) + Data(repeating: 0x10, count: 638)
    }

    @Test("A 350 ms main-thread stall mid-call drops no microphone frames and keeps playback flowing")
    func mainThreadStallDoesNotStallAudio() async throws {
        let (controller, ws, audio) = try await startLiveCall()
        let downFrame = try AudioFrameCodec.pack(pcm16: Data(repeating: 0x20, count: 960), sampleRate: 24_000)
        let frameCount = 15
        let feederDone = PumpTestFlag()

        // 15 mic buffers and 15 playback frames, 20 ms apart, delivered from off the main thread
        // exactly as the engine tap and the socket do.
        let feeder = Task.detached {
            for i in 0..<frameCount {
                audio.emitMicFrame(Self.micFrame(i), rms: 0.2)
                ws.pushIncoming(.data(downFrame))
                try? await Task.sleep(for: .milliseconds(20))
            }
            feederDone.set()
        }

        // Block the main thread for the whole call segment (at least 350 ms).
        let stallStart = Date()
        while !feederDone.isSet || Date().timeIntervalSince(stallStart) < 0.35 {
            if Date().timeIntervalSince(stallStart) > 5 { break }
            usleep(2_000)
        }
        let drainDeadline = Date().addingTimeInterval(2)
        while (ws.sentDataSnapshot().count < frameCount || audio.playedFramesCount() < frameCount),
              Date() < drainDeadline
        {
            usleep(2_000)
        }

        // Everything reached the socket and the speaker while the main actor was blocked.
        let sent = ws.sentDataSnapshot()
        #expect(sent.count == frameCount)
        #expect(audio.playedFramesCount() == frameCount)
        // The main actor did not take part: its mirror has not caught up yet.
        #expect(controller.micFramesCaptured == 0)

        // Frames went out in capture order.
        let firstSamples: [Int16] = try sent.map { packed in
            try AudioFrameCodec.unpack(packed).pcm16.withUnsafeBytes { Int16(littleEndian: $0.load(as: Int16.self)) }
        }
        #expect(firstSamples == (0..<frameCount).map { Int16(1000 + $0) })

        // Once the main actor is free it catches up with a coalesced sync.
        await feeder.value
        for _ in 0..<80 {
            if controller.micFramesCaptured == frameCount && controller.micFramesSent == frameCount { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.micFramesCaptured == frameCount)
        #expect(controller.micFramesSent == frameCount)
        #expect(controller.isMicLive)
        #expect(controller.lastPlaybackReceivedAt != nil)
        controller.hangUp()
        #expect(controller.micFramesCaptured == 0)
        #expect(controller.lastPlaybackReceivedAt == nil)
    }

    @Test("Per-buffer work never invalidates isMicLive or the unread pump counters")
    func perBufferWorkDoesNotNotifyObservers() async throws {
        let (controller, ws, audio) = try await startLiveCall()
        audio.emitMicFrame(Self.micFrame(0), rms: 0.2)
        for _ in 0..<80 {
            if controller.isMicLive && controller.micFramesSent == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.isMicLive)

        let changed = PumpTestFlag()
        withObservationTracking {
            _ = controller.isMicLive
            _ = controller.lastMicFrameAt
            _ = controller.lastPlaybackReceivedAt
            _ = controller.currentLevel
            _ = controller.isDTXPaused
            _ = controller.dtxPauseReason
            _ = controller.dtxElidedFrames
            _ = controller.dtxBytesSaved
            _ = controller.playoutDrainedSentCount
        } onChange: {
            changed.set()
        }

        let downFrame = try AudioFrameCodec.pack(pcm16: Data(repeating: 0x20, count: 960), sampleRate: 24_000)
        for i in 1...30 {
            audio.emitMicFrame(Self.micFrame(i), rms: 0.2)
            ws.pushIncoming(.data(downFrame))
            // Real buffers arrive ~20 ms apart; a short pause keeps the bounded send queue from dropping.
            if i % 5 == 0 {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        for _ in 0..<120 {
            if controller.micFramesCaptured == 31 && controller.micFramesSent == 31
                && audio.playedFramesCount() == 30 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.micFramesCaptured == 31)
        #expect(controller.micFramesSent == 31)
        #expect(audio.playedFramesCount() == 30)
        #expect(controller.lastMicFrameAt != nil)
        #expect(controller.currentLevel > 0)
        #expect(!changed.isSet)
        #expect(controller.isMicLive)
        controller.hangUp()
    }

    @Test("Turn acks run in the pump while the main thread is stalled: listening sends playout_drained, barge_in_ack flushes")
    func turnAcksDoNotWaitForMainActor() async throws {
        let (controller, ws, audio) = try await startLiveCall()
        controller.playoutDrainedDebounce = .seconds(5)
        let downFrame = try AudioFrameCodec.pack(pcm16: Data(repeating: 0x20, count: 960), sampleRate: 24_000)

        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        ws.pushIncoming(.data(downFrame))
        for _ in 0..<80 {
            if controller.status == .speaking && audio.playedFramesCount() == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.status == .speaking)
        // Player ran dry while the server still says speaking: the ack waits on its (5 s) debounce.
        audio.emitPlayoutDrained()
        #expect(!ws.sentTextsSnapshot().contains { $0.contains("playout_drained") })

        func blockMainUntil(_ timeout: TimeInterval, _ done: () -> Bool) {
            let start = Date()
            while !done() && Date().timeIntervalSince(start) < timeout {
                usleep(2_000)
            }
        }

        // Server moves to listening while the main thread is blocked: the pump acks at once.
        ws.pushIncoming(.text(#"{"type":"state","state":"listening"}"#))
        blockMainUntil(2) { ws.sentTextsSnapshot().contains { $0.contains("playout_drained") } }
        #expect(ws.sentTextsSnapshot().filter { $0.contains("playout_drained") }.count == 1)

        // Next turn, interrupted by the server: barge_in_ack flushes playback without the main actor.
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        ws.pushIncoming(.data(downFrame))
        ws.pushIncoming(.text(#"{"type":"barge_in_ack"}"#))
        blockMainUntil(2) { audio.bargeInFlushCountSnapshot() >= 1 }
        #expect(audio.bargeInFlushCountSnapshot() == 1)
        #expect(audio.playedFramesCount() == 2)

        // A drained callback after the ack is ignored: the turn was already forgotten.
        audio.emitPlayoutDrained()
        for _ in 0..<80 {
            if controller.status == .listening { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.status == .listening)
        try await Task.sleep(for: .milliseconds(30))
        #expect(ws.sentTextsSnapshot().filter { $0.contains("playout_drained") }.count == 1)
        controller.hangUp()
    }

    @Test("Server level and pong events stay in the pump; turn events still reach the main actor in order")
    func levelEventsFeedMeterWithoutMainHops() async throws {
        let (controller, ws, _) = try await startLiveCall()
        let before = controller.waveformBars
        ws.pushIncoming(.text(#"{"type":"pong"}"#))
        for _ in 0..<5 {
            ws.pushIncoming(.text(#"{"type":"level","level":0.9}"#))
        }
        ws.pushIncoming(.text(#"{"type":"state","state":"thinking"}"#))
        ws.pushIncoming(.text(#"{"type":"transcript","role":"user","text":"hello there","final":true}"#))
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        for _ in 0..<80 {
            if controller.status == .speaking && controller.waveformBars != before { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.status == .speaking)
        #expect(controller.transcriptLines.last?.text == "hello there")
        // Five level events inside one 33 ms window publish one held peak, not five bars.
        #expect(controller.waveformBars.last == 0.9)
        #expect(controller.waveformBars.filter { $0 == 0.9 }.count <= 2)
        controller.hangUp()
        #expect(controller.waveformBars == VoiceLevelMeter.idleBars)
    }
}
