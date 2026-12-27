import Foundation
import Testing
@testable import DeskCore

private final class DTXFakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval

    init(_ start: TimeInterval = 100.0) {
        self.current = start
    }

    func now() -> TimeInterval {
        lock.withLock { current }
    }

    func advance(by delta: TimeInterval) {
        lock.withLock { current += delta }
    }
}

private final class DTXRequestCapture: @unchecked Sendable {
    private let lock = NSLock()
    var lastPostRequest: URLRequest?

    func record(_ req: URLRequest) {
        lock.withLock { lastPostRequest = req }
    }

    func snapshot() -> URLRequest? {
        lock.withLock { lastPostRequest }
    }
}

@Suite("Voice Uplink DTX & Echo Guard Zero-Frame Elision (voice-dtx-v1)")
@MainActor
struct VoiceDTXTests {
    private func makeSpace(key: String = "athena", label: String = "ATHENA", local: Bool = false) -> Space {
        Space(
            spaceKey: key,
            workspaceId: "w-\(key)",
            number: key == "athena" ? 0 : 1,
            label: label,
            isAthena: key == "athena",
            focused: false,
            status: .waiting,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: 20,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: local,
            primaryPaneId: "w1:p1",
            panes: [
                Pane(
                    paneId: "w1:p1",
                    workspaceId: "w-\(key)",
                    tabId: "w1:t1",
                    title: label,
                    agent: .agy,
                    status: .idle,
                    cwd: "/tmp/demo",
                    model: nil,
                    ctxPct: nil,
                    quota5h: nil,
                    quotaWk: nil,
                    local: local,
                    focused: false,
                    updatedAt: 0
                ),
            ],
            feed: [],
            artifacts: [],
            updatedAt: 0
        )
    }

    private func makeHarness(
        clock: DTXFakeClock = DTXFakeClock(100.0),
        postCapabilities: [String]? = [DeskProtocolConstants.voiceDTXCapability]
    ) async throws -> (
        controller: VoiceSessionController,
        ws: MockWebSocketTask,
        wsFactory: MockWebSocketFactory,
        audio: MockAudioDuplexEngine,
        postCapture: DTXRequestCapture
    ) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let postCapture = DTXRequestCapture()
        let transport = MockHTTPTransport()
        let capsJSON: String
        if let postCapabilities {
            let quoted = postCapabilities.map { "\"\($0)\"" }.joined(separator: ",")
            capsJSON = ",\"capabilities\":[\(quoted)]"
        } else {
            capsJSON = ""
        }
        transport.handler = { req in
            postCapture.record(req)
            let body = """
            {"ok":true,"ticket":"0123456789abcdef0123456789abcdef","sessionId":"s-dtx-1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}\(capsJSON)}
            """
            return (Data(body.utf8), 200)
        }
        let ws = MockWebSocketTask()
        let wsFactory = MockWebSocketFactory(task: ws)
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: wsFactory,
            audioEngine: audio,
            monotonicClock: { clock.now() }
        )
        return (controller, ws, wsFactory, audio, postCapture)
    }

    private func decodeJSON(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func makePCMFrame(tag: UInt8, byteCount: Int = 640) -> Data {
        var data = Data(repeating: tag, count: byteCount)
        if byteCount >= 2 {
            data[0] = tag
            data[1] = 0x11
        }
        return data
    }

    @Test("Advertises voice-dtx-v1 on POST /api/voice and WS /api/voicews without ever attaching X-Desk-Local-Unlock")
    func advertisesVoiceDTXCapabilityCleanly() async throws {
        let clock = DTXFakeClock(100.0)
        let (controller, ws, wsFactory, _, postCapture) = try await makeHarness(clock: clock)

        await controller.start(space: makeSpace())
        let postReq = try #require(postCapture.snapshot())
        #expect(postReq.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader) == "voice-dtx-v1,voice-direct-v1,voice-completions-v1")
        #expect(postReq.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == nil)

        let wsReq = try #require(wsFactory.lastRequest)
        #expect(wsReq.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader) == "voice-dtx-v1")
        #expect(wsReq.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == nil)
        let query = wsReq.url?.query ?? ""
        #expect(query.contains("caps=voice-dtx-v1"))

        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s-dtx-1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"capabilities":["voice-dtx-v1"],"engine":{"engine":"native_cli","label":"Live CLI","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#)
        )
        for _ in 0..<40 {
            if controller.status == .listening && controller.serverSupportsVoiceDTX { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.serverSupportsVoiceDTX)
        controller.hangUp()
        #expect(!controller.serverSupportsVoiceDTX)
    }

    @Test("Echo Guard with voice-dtx-v1 elides 100% of zero-filled PCM frames (>95% wire byte savings), keeps watchdog healthy, and resumes immediately on Interrupt & tail expiry")
    func echoGuardElidesAllZeroFramesAndResumesImmediately() async throws {
        let clock = DTXFakeClock(200.0)
        let (controller, ws, _, audio, _) = try await makeHarness(clock: clock)
        controller.echoGuardTailInterval = 0.40
        controller.deadMicWatchdogInterval = .milliseconds(300)

        await controller.start(space: makeSpace())
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s-dtx-1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"capabilities":["voice-dtx-v1"],"engine":{"engine":"native_cli","label":"Live CLI","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#)
        )
        for _ in 0..<40 {
            if controller.status == .listening && controller.serverSupportsVoiceDTX { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.serverSupportsVoiceDTX)

        // Agent starts speaking and sends playback audio
        let playbackFrame = try AudioFrameCodec.pack(pcm16: Data(repeating: 0x20, count: 640), sampleRate: 24_000)
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        ws.pushIncoming(.data(playbackFrame))
        for _ in 0..<40 {
            if controller.status == .speaking && controller.isEchoGuardActive { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        // Capture 100 mic frames (2.0 seconds @ 50 Hz = 64,400 legacy wire bytes) during Echo Guard
        let echoMicPCM = makePCMFrame(tag: 0x55, byteCount: 640)
        for _ in 0..<100 {
            clock.advance(by: 0.02)
            audio.emitMicFrame(echoMicPCM, rms: 0.45)
        }
        for _ in 0..<60 {
            if controller.micFramesCaptured == 100,
               ws.sentTextsSnapshot().contains(where: { decodeJSON($0)?["type"] as? String == "dtx_pause" })
            {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }

        // Verify ZERO PCM16 binary frames uploaded during Echo Guard!
        #expect(controller.isEchoGuardActive)
        #expect(controller.isDTXPaused)
        #expect(controller.dtxPauseReason == .echoGuard)
        #expect(controller.micFramesCaptured == 100)
        #expect(controller.micFramesSent == 0)
        #expect(controller.dtxElidedFrames == 100)
        #expect(ws.sentDataSnapshot().isEmpty)

        // Exactly ONE dtx_pause(reason: "echo_guard") emitted
        let dtxPauses = ws.sentTextsSnapshot().compactMap { decodeJSON($0) }.filter {
            ($0["type"] as? String) == "dtx_pause"
        }
        #expect(dtxPauses.count == 1)
        #expect(dtxPauses.first?["reason"] as? String == "echo_guard")

        // Measure exact wire byte savings (> 95% savings!)
        let legacyWireBytes = 100 * (4 + echoMicPCM.count) // 64,400 bytes
        let actualWireBytes = ws.sentDataSnapshot().reduce(0) { $0 + $1.count }
            + ws.sentTextsSnapshot().filter { (decodeJSON($0)?["type"] as? String) == "dtx_pause" }.reduce(0) { $0 + $1.utf8.count }
        let savingsRatio = 1.0 - (Double(actualWireBytes) / Double(legacyWireBytes))
        #expect(savingsRatio > 0.95)
        #expect(controller.dtxBytesSaved == legacyWireBytes)

        // Dead-mic watchdog & isMicLive stay 100% healthy during DTX elision
        #expect(controller.isMicLive)
        #expect(controller.micSilenceWarning == nil)

        // 1) Explicit Interrupt (triggerBargeIn) resumes live PCM16 immediately!
        controller.triggerBargeIn()
        #expect(!controller.isEchoGuardActive)
        #expect(!controller.isDTXPaused)
        let interruptSpeech = makePCMFrame(tag: 0x7A, byteCount: 640)
        clock.advance(by: 0.02)
        audio.emitMicFrame(interruptSpeech, rms: 0.35)
        for _ in 0..<40 {
            if controller.micFramesSent == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.micFramesSent == 1)
        let unpackedInterrupt = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(unpackedInterrupt.pcm16 == interruptSpeech)

        // 2) Second playback turn -> wait past echo tail -> live speech resumes immediately!
        clock.advance(by: 2.0) // past 1.5s barge-in bypass
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        ws.pushIncoming(.data(playbackFrame))
        for _ in 0..<40 {
            if controller.status == .speaking && controller.isEchoGuardActive { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        clock.advance(by: 0.02)
        audio.emitMicFrame(echoMicPCM, rms: 0.40)
        for _ in 0..<40 {
            if controller.micFramesCaptured == 102 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.micFramesSent == 1) // still 0 zero frames uploaded!

        // Transition to listening and advance past 400ms echo tail
        ws.pushIncoming(.text(#"{"type":"state","state":"listening"}"#))
        for _ in 0..<40 {
            if controller.status == .listening { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        clock.advance(by: 0.45)
        let postTailSpeech = makePCMFrame(tag: 0x8B, byteCount: 640)
        audio.emitMicFrame(postTailSpeech, rms: 0.30)
        for _ in 0..<40 {
            if controller.micFramesSent == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!controller.isEchoGuardActive)
        #expect(!controller.isDTXPaused)
        let unpackedPostTail = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(unpackedPostTail.pcm16 == postTailSpeech)

        controller.hangUp()
    }

    @Test("Silence DTX transmits 400ms hangover, elides >= 75% wire bytes on 2s pause, keeps watchdog healthy, and flushes 3-frame pre-roll + speech in FIFO order")
    func silenceDTXHangoverElisionAndPreRollFlush() async throws {
        let clock = DTXFakeClock(300.0)
        let (controller, ws, _, audio, _) = try await makeHarness(clock: clock)
        controller.dtxSilenceThreshold = 0.008
        controller.dtxSilenceHangoverInterval = 0.40
        controller.dtxPreRollFrameCount = 3
        controller.deadMicWatchdogInterval = .milliseconds(250)

        await controller.start(space: makeSpace())
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s-dtx-1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"capabilities":["voice-dtx-v1"],"engine":{"engine":"native_cli","label":"Live CLI","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#)
        )
        for _ in 0..<40 {
            if controller.status == .listening && controller.serverSupportsVoiceDTX { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        // Start with 1 voiced speech frame
        let initialSpeech = makePCMFrame(tag: 0x01, byteCount: 640)
        audio.emitMicFrame(initialSpeech, rms: 0.20)
        for _ in 0..<40 {
            if controller.micFramesSent == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        // Now simulate a 2.0-second silent pause = 100 frames @ 20ms (rms = 0.002 < 0.008)
        // Tag each frame uniquely (0x10..0x73) so we can verify exact pre-roll FIFO order!
        for idx in 0..<100 {
            clock.advance(by: 0.02)
            let quietFrame = makePCMFrame(tag: UInt8(0x10 + idx), byteCount: 640)
            audio.emitMicFrame(quietFrame, rms: 0.002)
            // Keep processing responsive so the send queue never overflows in this tight loop
            if idx % 10 == 9 {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        // Wait for all 20 hangover frames + 1 dtx_pause control message to drain
        for _ in 0..<80 {
            if controller.micFramesCaptured == 101,
               controller.micFramesSent == 21,
               ws.sentTextsSnapshot().contains(where: {
                   let obj = decodeJSON($0)
                   return (obj?["type"] as? String) == "dtx_pause" && (obj?["reason"] as? String) == "silence"
               })
            {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }

        // Exact hangover verification: 1 initial speech + 20 hangover frames (0.00s..0.38s) = 21 sent, 80 elided!
        #expect(controller.isDTXPaused)
        #expect(controller.dtxPauseReason == .silence)
        #expect(controller.micFramesCaptured == 101)
        #expect(controller.micFramesSent == 21)
        #expect(controller.dtxElidedFrames == 80)
        #expect(controller.micFramesSent + controller.dtxElidedFrames == controller.micFramesCaptured)
        #expect(controller.isMicLive)
        #expect(controller.micSilenceWarning == nil)

        // Verify >= 75% wire byte savings across the 2.0s silent pause (100 frames = 64,400 legacy bytes)
        let silentSentFrames = ws.sentDataSnapshot().dropFirst(1) // exclude initialSpeech
        let silentWireBytes = silentSentFrames.reduce(0) { $0 + $1.count }
            + ws.sentTextsSnapshot().filter { (decodeJSON($0)?["type"] as? String) == "dtx_pause" }.reduce(0) { $0 + $1.utf8.count }
        let legacySilentWireBytes = 100 * 644
        let savings = 1.0 - (Double(silentWireBytes) / Double(legacySilentWireBytes))
        #expect(savings >= 0.75)

        // Now user starts speaking ("p" plosive onset)!
        // Must flush the last 3 silent frames (idx 97, 98, 99 -> tags 0x71, 0x72, 0x73) + speech frame (0xEE) in exact FIFO order!
        clock.advance(by: 0.02)
        let onsetSpeech = makePCMFrame(tag: 0xEE, byteCount: 640)
        audio.emitMicFrame(onsetSpeech, rms: 0.12)
        for _ in 0..<60 {
            if controller.micFramesSent == 25 { break } // 21 + 3 pre-roll + 1 speech = 25
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(!controller.isDTXPaused)
        #expect(controller.dtxPauseReason == nil)
        #expect(controller.micFramesSent == 25)
        #expect(controller.dtxElidedFrames == 77)
        #expect(controller.micFramesSent + controller.dtxElidedFrames == controller.micFramesCaptured)

        let lastFour = Array(ws.sentDataSnapshot().suffix(4))
        #expect(lastFour.count == 4)
        let unpackedTags = try lastFour.map { try AudioFrameCodec.unpack($0).pcm16[0] }
        #expect(unpackedTags == [UInt8(0x10 + 97), UInt8(0x10 + 98), UInt8(0x10 + 99), 0xEE])

        controller.hangUp()
    }

    @Test("Fallback to 100% legacy behavior when Desk Server does NOT advertise voice-dtx-v1")
    func fallbackWhenServerDoesNotSupportVoiceDTX() async throws {
        let clock = DTXFakeClock(400.0)
        let (controller, ws, _, audio, _) = try await makeHarness(clock: clock, postCapabilities: nil)

        await controller.start(space: makeSpace())
        // Legacy Desk Server 1.4.3 ready event WITHOUT capabilities field
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s-legacy","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#)
        )
        for _ in 0..<40 {
            if controller.status == .listening { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!controller.serverSupportsVoiceDTX)

        // 1) Echo Guard active on legacy server -> uploads standard zero-filled PCM16 frames, 0 dtx_pause commands
        let playbackFrame = try AudioFrameCodec.pack(pcm16: Data(repeating: 0x10, count: 640), sampleRate: 24_000)
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        ws.pushIncoming(.data(playbackFrame))
        for _ in 0..<40 {
            if controller.status == .speaking && controller.isEchoGuardActive { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let micPCM = makePCMFrame(tag: 0x33, byteCount: 640)
        clock.advance(by: 0.02)
        audio.emitMicFrame(micPCM, rms: 0.40)
        for _ in 0..<40 {
            if controller.micFramesSent == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let sentEcho = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(sentEcho.pcm16 == Data(count: 640))
        #expect(!controller.isDTXPaused)
        #expect(controller.dtxElidedFrames == 0)

        // 2) Prolonged silence on legacy server -> continues uploading standard frames, 0 dtx_pause commands
        ws.pushIncoming(.text(#"{"type":"state","state":"listening"}"#))
        for _ in 0..<40 {
            if controller.status == .listening { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        clock.advance(by: 1.0) // past echo tail
        for i in 0..<30 {
            clock.advance(by: 0.02)
            audio.emitMicFrame(makePCMFrame(tag: UInt8(i + 1), byteCount: 640), rms: 0.001)
            if i % 6 == 5 {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        for _ in 0..<60 {
            if controller.micFramesSent == 31 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.micFramesSent == 31)
        #expect(controller.dtxElidedFrames == 0)
        let dtxCmds = ws.sentTextsSnapshot().filter { (decodeJSON($0)?["type"] as? String)?.hasPrefix("dtx_") == true }
        #expect(dtxCmds.isEmpty)

        controller.hangUp()
    }

    @Test("Pure VoiceUplinkDTX state machine handles echo-guard to silence handoff, ring wrap-around, and resets")
    func pureStateMachineEdgeCases() {
        var dtx = VoiceUplinkDTX(silenceThreshold: 0.01, silenceHangoverInterval: 0.40, preRollFrameCount: 2)
        var t: TimeInterval = 10.0

        // Echo Guard -> pauses immediately with 1 control command
        let e1 = dtx.processFrame(pcm16: makePCMFrame(tag: 1), rms: 0.5, sampleRate: 16000, nowUptime: t, echoGuardActive: true)
        #expect(e1.elided)
        #expect(e1.framesToSend.isEmpty)
        #expect(e1.controlCommand == .dtxPause(reason: .echoGuard, sampleRate: 16000))

        t += 0.02
        let e2 = dtx.processFrame(pcm16: makePCMFrame(tag: 2), rms: 0.5, sampleRate: 16000, nowUptime: t, echoGuardActive: true)
        #expect(e2.elided)
        #expect(e2.controlCommand == nil)

        // Echo Guard ends into quiet room -> transitions cleanly to `.silence` and buffers pre-roll
        t += 0.02
        let q1 = dtx.processFrame(pcm16: makePCMFrame(tag: 10), rms: 0.002, sampleRate: 16000, nowUptime: t, echoGuardActive: false)
        #expect(q1.elided)
        #expect(q1.controlCommand == .dtxPause(reason: .silence, sampleRate: 16000))

        t += 0.02
        let q2 = dtx.processFrame(pcm16: makePCMFrame(tag: 11), rms: 0.002, sampleRate: 16000, nowUptime: t, echoGuardActive: false)
        #expect(q2.elided)
        #expect(q2.controlCommand == nil)

        t += 0.02
        let q3 = dtx.processFrame(pcm16: makePCMFrame(tag: 12), rms: 0.002, sampleRate: 16000, nowUptime: t, echoGuardActive: false)
        #expect(q3.elided)

        // Speech resumes -> flushes bounded 2-frame pre-roll (tags 11, 12) + speech (tag 99) in FIFO order
        t += 0.02
        let s1 = dtx.processFrame(pcm16: makePCMFrame(tag: 99), rms: 0.25, sampleRate: 16000, nowUptime: t, echoGuardActive: false)
        #expect(!s1.elided)
        #expect(s1.controlCommand == nil)
        #expect(s1.framesToSend.map { $0[0] } == [11, 12, 99])
        #expect(!dtx.isPaused)

        // Reset pause state preserves cumulative metrics; resetAll zeroes everything
        #expect(dtx.elidedFrames == 3) // 5 elided - 2 flushed pre-roll
        dtx.resetPauseState()
        #expect(dtx.elidedFrames == 3)
        dtx.resetAll()
        #expect(dtx.elidedFrames == 0)
        #expect(dtx.bytesSaved == 0)
    }
}
