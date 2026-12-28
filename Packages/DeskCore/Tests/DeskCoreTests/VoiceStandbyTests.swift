import Foundation
import Testing
@testable import DeskCore

/// Quiet Standby: silence and chatter further away stay on the device, the person's own words do not (JND-146).
/// Only what needs the main actor runs on it: the made-up sound takes a while, and other suites time things there.
@Suite("Quiet Standby (JND-146)")
struct VoiceStandbyTests {
    // MARK: - Sounds, in frames of 20 ms at 16 kHz

    /// The same noise on every run.
    struct Dice: RandomNumberGenerator {
        var state: UInt64 = 7
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 31)
        }
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time: TimeInterval = 100
        func now() -> TimeInterval { lock.withLock { time } }
        func tick() { lock.withLock { time += 0.02 } }
    }

    struct Mic {
        var dtx: VoiceUplinkDTX
        var uptime: TimeInterval = 100
        /// One loop of each sound at full scale, by pitch and frame size. To compute every frame anew would keep a
        /// small machine busy for so long that timing tests elsewhere fail.
        private var loops: [String: [[Float]]] = [:]
        private var frameIndex = 0

        init(standby: Bool = true) {
            dtx = VoiceUplinkDTX()
            dtx.standbyGate = standby ? VoiceStandbyGate() : nil
        }

        /// Ten frames that follow each other without a jump, also from the last to the first: every pitch used
        /// here is a multiple of 5 Hz. The loudness is 1.
        private static func loop(pitch: Float?, samples: Int) -> [[Float]] {
            var random = Dice()
            let wave = (0..<(samples * 10)).map { index -> Float in
                guard let pitch else { return Float.random(in: -1...1, using: &random) }
                let t = Float(index) / 16_000
                return sin(2 * .pi * pitch * t) + 0.5 * sin(4 * .pi * pitch * t) + 0.3 * sin(6 * .pi * pitch * t)
            }
            return stride(from: 0, to: wave.count, by: samples).map { start in
                let frame = wave[start..<(start + samples)]
                let rms = (frame.reduce(0) { $0 + $1 * $1 } / Float(samples)).squareRoot()
                return frame.map { $0 / max(rms, 0.000_1) }
            }
        }

        /// `level` is in the units of `AudioFrameCodec.normalizedRMS`.
        mutating func pcm(_ level: Float, pitch: Float?, samples: Int = 320) -> Data {
            let key = "\(pitch ?? 0) \(samples)"
            let loop = loops[key] ?? Self.loop(pitch: pitch, samples: samples)
            loops[key] = loop
            frameIndex += 1
            let gain = level / 3.2 * 32_767
            return loop[frameIndex % loop.count].map { Int16(max(-32_767, min(32_767, $0 * gain))).littleEndian }
                .withUnsafeBytes { Data($0) }
        }

        /// Runs `seconds` of a sound and returns how many frames went out, and the pauses that were announced.
        @discardableResult
        mutating func play(_ level: Float, pitch: Float? = nil, seconds: TimeInterval, frame length: TimeInterval = 0.02, echoGuard: Bool = false) -> (sent: Int, pauses: [VoiceDTXReason]) {
            var sent = 0
            var pauses: [VoiceDTXReason] = []
            for _ in 0..<Int((seconds / length).rounded()) {
                uptime += length
                let frame = pcm(level, pitch: pitch, samples: Int((length * 16_000).rounded()))
                let decision = dtx.processFrame(
                    pcm16: frame, rms: AudioFrameCodec.normalizedRMS(pcm16: frame), sampleRate: 16_000,
                    nowUptime: uptime, echoGuardActive: echoGuard
                )
                sent += decision.framesToSend.count
                if case .dtxPause(let reason, _)? = decision.controlCommand { pauses.append(reason) }
            }
            return (sent, pauses)
        }
    }

    @Test("A steady fan goes to standby, and without the switch it is sent as before")
    func fan() {
        var plain = Mic(standby: false)
        #expect(plain.play(0.02, seconds: 5).sent == 250)
        var mic = Mic()
        // The fan starts louder than the room was: it may pass at first, but not for long.
        mic.play(0.02, seconds: 12)
        #expect(mic.dtx.pauseReason == .silence)
        #expect(mic.play(0.02, seconds: 5).sent == 0)
    }

    @Test("Quiet chatter behind the person stays out once the person has spoken, and the person gets through")
    func chatter() {
        var mic = Mic()
        mic.play(0.002, seconds: 1)
        #expect(mic.play(0.25, pitch: 130, seconds: 1).sent >= 50)
        mic.play(0.002, seconds: 1)
        #expect(mic.dtx.pauseReason == .silence)
        #expect(mic.play(0.03, pitch: 190, seconds: 5).sent == 0)
        #expect(mic.play(0.25, pitch: 130, seconds: 0.2).sent >= 10)
    }

    @Test("The half second before the first word is sent with it, in order")
    func preRoll() {
        var mic = Mic()
        mic.play(0.002, seconds: 3)
        #expect(mic.dtx.isPaused)
        // Voiced sound counts from its second frame, which brings the 25 frames before it.
        #expect(mic.play(0.2, pitch: 120, seconds: 0.04).sent == 26)
        #expect(!mic.dtx.isPaused)
    }

    @Test("A key click does not end the standby; ordinary speech, a high voice and a whisper do")
    func onset() {
        for (level, pitch, seconds, opens) in [
            (0.3, nil, 0.02, false), (0.05, 110, 0.06, true), (0.02, 85, 0.1, true), (0.02, 330, 0.1, true),
            (0.02, nil, 0.1, false), (0.02, nil, 0.5, true), (0.06, nil, 0.1, true),
        ] as [(Float, Float?, TimeInterval, Bool)] {
            var mic = Mic()
            mic.play(0.002, seconds: 3)
            #expect((mic.play(level, pitch: pitch, seconds: seconds).sent > 0) == opens, "\(level) \(pitch ?? 0) Hz \(seconds) s")
        }
    }

    @Test("In any noise and after any voice, speech at the usual level always gets through")
    func neverDeaf() {
        for (noise, voice) in [(0.04, 0.9), (0.3, 0.9), (0.0, 1.0)] as [(Float, Float)] {
            var mic = Mic()
            mic.play(voice, pitch: 140, seconds: 3, frame: 0.1)
            mic.play(noise, seconds: 30, frame: 0.1)
            #expect(mic.dtx.standbyGate!.threshold <= VoiceStandbyGate.surelySpeech)
            #expect(mic.play(0.06, pitch: 120, seconds: 0.2).sent > 0)
        }
    }

    @Test("Short pauses between words stay in")
    func pauses() {
        var mic = Mic()
        mic.play(0.2, pitch: 130, seconds: 1)
        let gap = mic.play(0.002, seconds: 0.5)
        #expect(gap.sent == 25 && gap.pauses.isEmpty)
        #expect(mic.play(0.002, seconds: 0.5).pauses == [.silence])
    }

    @Test("Echo Guard still comes first: nothing of a reply is sent, kept or learned from")
    func echoGuard() {
        var mic = Mic()
        mic.play(0.002, seconds: 3)
        let before = mic.dtx.standbyGate
        let reply = mic.play(0.5, pitch: 200, seconds: 2, echoGuard: true)
        #expect(reply.sent == 0 && reply.pauses == [.echoGuard])
        #expect(mic.dtx.standbyGate?.voiceLevel == before?.voiceLevel && mic.dtx.standbyGate?.noiseFloor == before?.noiseFloor)
        // Two frames of the person's voice, and no frame from the reply before them.
        #expect(mic.play(0.2, pitch: 130, seconds: 0.04).sent == 2)
    }

    @Test("Large frames, as an iPhone may deliver them, work the same")
    func largeFrames() {
        var mic = Mic()
        mic.play(0.002, seconds: 3)
        let frame = mic.pcm(0.2, pitch: 120, samples: 1_600)
        let decision = mic.dtx.processFrame(pcm16: frame, rms: 0.2, sampleRate: 16_000, nowUptime: mic.uptime + 0.1, echoGuardActive: false)
        #expect(decision.framesToSend.count == 26 && decision.framesToSend.last == frame)
    }

    @Test("Sound that starts at an odd place in memory, or has half a sample too much, is read all the same")
    func oddBytes() {
        var mic = Mic()
        mic.play(0.002, seconds: 3)
        let padded = Data([0]) + mic.pcm(0.2, pitch: 120, samples: 1_600) + Data([0])
        #expect(!mic.dtx.processFrame(
            pcm16: padded.dropFirst(), rms: 0.2, sampleRate: 16_000, nowUptime: mic.uptime + 0.1, echoGuardActive: false
        ).framesToSend.isEmpty)
    }

    // MARK: - The call

    /// A call with a server that takes pauses.
    @MainActor
    static func call(_ clock: Clock) async throws -> (VoiceSessionController, MockWebSocketTask, MockAudioDuplexEngine) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!, bearerToken: "bearer-secret-token-1234567890", localUnlockSecret: nil, device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true},"capabilities":["voice-dtx-v1"]}"#.utf8), 200)
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let voice = VoiceSessionController(api: DeskAPIClient(auth: auth, transport: transport), wsFactory: MockWebSocketFactory(task: ws), audioEngine: audio, monotonicClock: { clock.now() })
        voice.deadMicWatchdogInterval = .seconds(30)
        voice.setQuietStandby(true)
        await voice.start(space: Space(
            spaceKey: "athena", workspaceId: "w-athena", number: 0, label: "ATHENA", isAthena: true, focused: false, status: .waiting,
            summary: "", checklist: [], checklistSource: .live, ctxPct: 20, activeOffload: nil, paneCount: 1, tabCount: 1,
            openDecisionCount: 0, blockedCount: 0, local: false, primaryPaneId: "w1:p1",
            panes: [Pane(paneId: "w1:p1", workspaceId: "w-athena", tabId: "t1", title: "ATHENA", agent: .agy, status: .waiting, local: false)],
            feed: [], artifacts: [], updatedAt: 0
        ))
        ws.pushIncoming(.text(#"{"type":"ready","sessionId":"s","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"capabilities":["voice-dtx-v1"],"engine":{"engine":"gemini_live","label":"Gemini Live","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#))
        try await wait { voice.status == .listening }
        return (voice, ws, audio)
    }

    @MainActor
    static func wait(until done: @MainActor () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }

    @Test("In a call the standby shows, the words before it opens all arrive, and switching it off ends it")
    @MainActor
    func inACall() async throws {
        let clock = Clock()
        let (voice, ws, audio) = try await Self.call(clock)
        defer { voice.hangUp() }
        var mic = Mic()
        func speak(_ level: Float, pitch: Float? = nil, frames: Int) {
            for _ in 0..<frames {
                clock.tick()
                audio.emitMicFrame(mic.pcm(level, pitch: pitch), rms: level)
            }
        }
        speak(0.002, frames: 60)
        try await Self.wait { voice.isInStandby }
        try await Task.sleep(for: .milliseconds(50))
        let before = ws.sentDatas.count
        // Everything arrives in one go, faster than the queue is emptied: 25 kept frames and the live one.
        speak(0.2, pitch: 120, frames: 2)
        try await Self.wait { ws.sentDatas.count == before + 26 }
        try await Self.wait { !voice.isInStandby }

        speak(0.002, frames: 60)
        try await Self.wait { voice.isInStandby }
        voice.setQuietStandby(false)
        #expect(!voice.isInStandby)
    }

    @Test("The switch is off at first and is remembered on this device")
    @MainActor
    func remembered() async throws {
        let defaults = UserDefaults(suiteName: "desk.test.standby.\(UUID().uuidString)")!
        let store = try await SpaceInboxTests.store(.empty, defaults: defaults)
        #expect(!store.voice.quietStandbyEnabled)
        store.setQuietStandby(true)
        #expect(try await SpaceInboxTests.store(.empty, defaults: defaults).voice.quietStandbyEnabled)
    }
}
