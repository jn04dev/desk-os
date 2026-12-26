import Foundation
import Testing
@testable import DeskCore

/// The pump's part in Gemini Live turns: which audio it reports as played, when Echo Guard holds the
/// microphone, and what interrupts a reply (JND-168).
@Suite("Gemini Live turns: playout acks, Echo Guard and barge-in", .timeLimit(.minutes(1)))
struct VoiceTurnPlayoutTests {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time: TimeInterval = 100
        func now() -> TimeInterval { lock.withLock { time } }
        func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
    }

    private struct Rig {
        let pump: VoiceAudioPump
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let clock = Clock()

        init(echoGuard: Bool = true, engine: VoiceEngineKind = .geminiLive, debounce: Duration = .milliseconds(20)) {
            var link = VoiceAudioPump.Link()
            link.status = .listening
            link.engineKind = engine
            link.echoGuardEnabled = echoGuard
            link.sessionId = "s1"
            link.playoutDrainedDebounce = debounce
            let clock = clock
            pump = VoiceAudioPump(
                ws: ws, engine: audio, link: link, dtx: VoiceUplinkDTX(), sampleRate: 16_000, clock: { clock.now() }
            )
            pump.startSendLoop()
        }

        func speaking(_ turnId: Int, _ turnGen: Int) {
            pump.handleIncoming(.text(#"{"type":"state","state":"speaking","turnId":\#(turnId),"turnGen":\#(turnGen)}"#))
        }
        func listening() { pump.handleIncoming(.text(#"{"type":"state","state":"listening"}"#)) }
        func receive(seconds: Double) throws {
            let pcm = Data(repeating: 0x20, count: Int(24_000 * seconds) * 2)
            pump.handleIncoming(.data(try AudioFrameCodec.pack(pcm16: pcm, sampleRate: 24_000)))
        }
        /// Sends one microphone frame and says whether its sound, not silence, went out.
        func isHeard() async throws -> Bool {
            let before = ws.sentDataSnapshot().count
            pump.ingestMicFrame(pcm16: Data(repeating: 0x11, count: 640), rms: 0.2)
            #expect(await pollUntil { ws.sentDataSnapshot().count == before + 1 })
            let frame = try #require(ws.sentDataSnapshot().dropFirst(before).first)
            return try AudioFrameCodec.unpack(frame).pcm16.contains { $0 != 0 }
        }
        var acks: [[Int]] {
            ws.sentTextsSnapshot().compactMap {
                guard let object = try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any],
                      object["type"] as? String == "playout_drained"
                else { return nil }
                return [object["turnId"] as? Int, object["turnGen"] as? Int].compactMap(\.self)
            }
        }
    }

    @Test("A finished turn is reported at once, with its newest stamp")
    func finishedTurn() async throws {
        let rig = Rig(debounce: .seconds(60))
        rig.speaking(4, 9)
        try rig.receive(seconds: 1)
        rig.speaking(4, 10)
        #expect(rig.acks.isEmpty, "still playing")
        rig.pump.handlePlayoutDrained()
        #expect(await pollUntil { rig.acks == [[4, 10]] })
    }

    @Test("Audio that ran out before the turn was complete is reported again when it is")
    func ranDryFirst() async throws {
        let rig = Rig()
        rig.speaking(4, 9)
        try rig.receive(seconds: 0.1)
        rig.pump.handlePlayoutDrained()
        #expect(await pollUntil { rig.acks == [[4, 9]] })
        rig.speaking(4, 10)
        #expect(await pollUntil { rig.acks == [[4, 9], [4, 10]] })
        rig.speaking(4, 10)
        rig.speaking(5, 11) // the next turn starting is not this one ending
        try await Task.sleep(for: .milliseconds(60))
        #expect(rig.acks.count == 2)
    }

    @Test("A server without stamps gets the ack it always got")
    func withoutStamps() async throws {
        let rig = Rig()
        rig.pump.handleIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        try rig.receive(seconds: 0.1)
        rig.pump.handlePlayoutDrained()
        #expect(await pollUntil { rig.acks == [[]] })
    }

    @Test("Echo Guard holds the microphone while a reply plays, even if the server says listening too early")
    func guardsUnplayedAudio() async throws {
        let rig = Rig()
        rig.speaking(1, 1)
        try rig.receive(seconds: 10)
        rig.listening()
        #expect(try await rig.isHeard() == false)
        rig.clock.advance(9)
        #expect(try await rig.isHeard() == false)
        rig.pump.handlePlayoutDrained()
        rig.clock.advance(0.5)
        #expect(try await rig.isHeard(), "played, and the room has gone quiet")
    }

    @Test("Echo Guard never waits for a player that does not report")
    func guardIsBounded() async throws {
        let rig = Rig()
        try rig.receive(seconds: 2)
        rig.listening()
        rig.clock.advance(2 + VoiceAudioPump.playoutEstimateGrace)
        #expect(try await rig.isHeard())
    }

    @Test("With Echo Guard off, or an engine without one, the microphone is always heard", arguments: [
        (false, VoiceEngineKind.geminiLive), (true, VoiceEngineKind.lanWorker),
    ])
    func unguarded(echoGuard: Bool, engine: VoiceEngineKind) async throws {
        let rig = Rig(echoGuard: echoGuard, engine: engine)
        rig.speaking(1, 1)
        try rig.receive(seconds: 5)
        #expect(try await rig.isHeard())
    }

    @Test("Speaking over a reply interrupts it: loudly with Echo Guard on, normally with it off")
    func bargeIn() async throws {
        for (echoGuard, trigger) in [(true, VoiceAudioPump.BargeInTrigger.echoGuarded), (false, .unguarded)] {
            let rig = Rig(echoGuard: echoGuard)
            rig.speaking(1, 1)
            try rig.receive(seconds: 5)
            let frame = Data(repeating: 0x11, count: 640)
            for _ in 0..<30 { rig.pump.ingestMicFrame(pcm16: frame, rms: trigger.rmsThreshold - 0.02) }
            for _ in 0..<(trigger.consecutiveFrames - 1) { rig.pump.ingestMicFrame(pcm16: frame, rms: 0.9) }
            #expect(rig.audio.bargeInFlushCountSnapshot() == 0)
            rig.pump.ingestMicFrame(pcm16: frame, rms: 0.9)
            #expect(rig.audio.bargeInFlushCountSnapshot() == 1)
            #expect(await pollUntil { rig.ws.sentTextsSnapshot().contains { $0.contains("barge_in") } })

            // What is already on its way is not played, and the rest of the sentence is heard.
            let played = rig.audio.playedFramesCount()
            try rig.receive(seconds: 0.5)
            #expect(rig.audio.playedFramesCount() == played)
            #expect(!rig.pump.echoGuardActive(nowUptime: rig.clock.now()))
        }
    }

    @Test("A reply can be interrupted for as long as it plays, also after the server said listening")
    func bargeInAfterEarlyListening() throws {
        let rig = Rig()
        rig.speaking(1, 1)
        try rig.receive(seconds: 10)
        rig.listening()
        for _ in 0..<VoiceAudioPump.BargeInTrigger.echoGuarded.consecutiveFrames {
            rig.pump.ingestMicFrame(pcm16: Data(repeating: 0x11, count: 640), rms: 0.9)
        }
        #expect(rig.audio.bargeInFlushCountSnapshot() == 1)
        #expect(!rig.pump.echoGuardActive(nowUptime: rig.clock.now()))
    }

    @Test("A turn that played out sooner than estimated adds nothing to the next one")
    func earlyDrainForgetsEstimate() async throws {
        let rig = Rig()
        rig.speaking(1, 1)
        try rig.receive(seconds: 10)
        rig.speaking(1, 2)
        rig.pump.handlePlayoutDrained()
        rig.speaking(2, 3)
        try rig.receive(seconds: 1)
        rig.listening()
        rig.clock.advance(1 + VoiceAudioPump.playoutEstimateGrace)
        #expect(try await rig.isHeard())
    }

    @Test("Speaking on after the hold ends pushes none of the kept audio out of the queue")
    func releasedUplinkKeepsEverything() async throws {
        let rig = Rig()
        rig.pump.setUplinkHeld(true)
        let held = VoiceAudioPump.maxHeldAudioFrames - 5
        func frame(_ index: Int) -> Data { Data(repeating: UInt8(index + 1), count: 640) }
        for index in 0..<held { rig.pump.ingestMicFrame(pcm16: frame(index), rms: 0.2) }
        rig.pump.setUplinkHeld(false)
        for index in held..<(held + 4) { rig.pump.ingestMicFrame(pcm16: frame(index), rms: 0.2) }
        #expect(await pollUntil { rig.ws.sentDataSnapshot().count == held + 4 })
        let sent: [Int] = try rig.ws.sentDataSnapshot().map { Int(try AudioFrameCodec.unpack($0).pcm16.first ?? 0) }
        let expected: [Int] = Array(1...(held + 4))
        #expect(sent == expected)
    }

    @Test("Held microphone audio is bounded, oldest dropped first, and closing the pump discards it")
    func heldUplink() async throws {
        let rig = Rig()
        rig.pump.setUplinkHeld(true)
        let extra = 5
        for index in 0..<(VoiceAudioPump.maxHeldAudioFrames + extra) {
            rig.pump.ingestMicFrame(pcm16: Data(repeating: UInt8(index + 1), count: 640), rms: 0.2)
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.ws.sentDataSnapshot().isEmpty)
        rig.pump.setUplinkHeld(false)
        #expect(await pollUntil { rig.ws.sentDataSnapshot().count == VoiceAudioPump.maxHeldAudioFrames })
        #expect(try AudioFrameCodec.unpack(#require(rig.ws.sentDataSnapshot().first)).pcm16.first == UInt8(extra + 1))

        let dropped = Rig()
        dropped.pump.setUplinkHeld(true)
        dropped.pump.ingestMicFrame(pcm16: Data(repeating: 1, count: 640), rms: 0.2)
        dropped.pump.close()
        dropped.pump.setUplinkHeld(false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(dropped.ws.sentDataSnapshot().isEmpty)
    }
}
