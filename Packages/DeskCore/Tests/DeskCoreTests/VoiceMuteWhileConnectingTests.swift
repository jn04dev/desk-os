import Foundation
import Testing
@testable import DeskCore

/// OS-1: a mute chosen while Live Voice is still connecting must survive the server's `ready`.
@Suite("Mute while Live Voice is connecting", .timeLimit(.minutes(1)))
@MainActor
struct VoiceMuteWhileConnectingTests {
    /// Holds `/api/voice` until released, so a test can act before the socket exists.
    private final class HeldVoiceTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, Never>?
        private var body: String
        private var holds: Bool

        init(body: String, holds: Bool) {
            self.body = body
            self.holds = holds
        }

        var isHolding: Bool { lock.withLock { waiting != nil } }

        func release() {
            let next = lock.withLock {
                holds = false
                let held = waiting
                waiting = nil
                return held
            }
            next?.resume()
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if request.url?.path == "/api/voice" {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let held = lock.withLock {
                        if holds { waiting = continuation }
                        return holds
                    }
                    if !held { continuation.resume() }
                }
            }
            let data = Data(lock.withLock { body }.utf8)
            return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private static func response(_ extra: String = "") -> String {
        #"{"ok":true,"ticket":"0123456789abcdef0123456789abcdef","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}\#(extra)}"#
    }

    private static func ready(muted: Bool) -> WebSocketIncomingMessage {
        .text(#"{"type":"ready","sessionId":"s1","mode":"live","muted":\#(muted),"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI Voice","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
    }

    private func makeVoice(
        body: String = response(),
        holds: Bool = false
    ) async throws -> (VoiceSessionController, MockAudioDuplexEngine, MockWebSocketTask, HeldVoiceTransport) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = HeldVoiceTransport(body: body, holds: holds)
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let voice = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )
        voice.deadMicWatchdogInterval = .seconds(30)
        return (voice, audio, ws, transport)
    }

    private func muteCommands(_ ws: MockWebSocketTask) -> [String] {
        ws.sentTextsSnapshot().filter { $0.contains("set_mute") }
    }

    /// Lets queued sends run, so "nothing was sent" checks mean something.
    private func dwell() async throws {
        try await Task.sleep(for: .milliseconds(100))
    }

    @Test("Muted before the socket exists: ready(muted: false) keeps the mic muted and sends the mute")
    func muteBeforeSocketSurvivesReady() async throws {
        let (voice, audio, ws, transport) = try await makeVoice(holds: true)
        let start = Task { await voice.start(space: nil) }
        #expect(await pollUntil { transport.isHolding })

        voice.toggleMute()
        #expect(voice.isMuted)
        #expect(voice.status == .connecting)
        transport.release()
        await start.value
        #expect(voice.isMuted)
        #expect(audio.isMuted)
        try await dwell()
        #expect(muteCommands(ws).isEmpty, "the command waits for ready")

        ws.pushIncoming(Self.ready(muted: false))
        #expect(await pollUntil { muteCommands(ws).count == 1 })
        #expect(muteCommands(ws).first?.contains("true") == true)
        #expect(voice.isMuted)
        #expect(voice.status == .muted)
        #expect(audio.isMuted)

        audio.emitMicFrame(Data(repeating: 1, count: 640))
        try await dwell()
        #expect(ws.sentDataSnapshot().isEmpty, "no microphone audio leaves while muted")

        // Unmuting afterwards works as usual.
        voice.toggleMute()
        #expect(voice.status == .listening)
        #expect(!audio.isMuted)
        #expect(await pollUntil { muteCommands(ws).count == 2 })
        audio.emitMicFrame(Data(repeating: 1, count: 640))
        #expect(await pollUntil { !ws.sentDataSnapshot().isEmpty })
        voice.hangUp()
    }

    @Test("The audio pump stays muted from the moment it receives ready, before the main actor applies it")
    func pumpHonoursPendingMuteInWireOrder() async throws {
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        var link = VoiceAudioPump.Link()
        link.isMuted = true
        link.pendingMute = true
        let pump = VoiceAudioPump(
            ws: ws, engine: audio, link: link, dtx: VoiceUplinkDTX(), sampleRate: 16_000,
            clock: { ProcessInfo.processInfo.systemUptime }
        )
        pump.startSendLoop()
        pump.handleIncoming(Self.ready(muted: false))
        pump.ingestMicFrame(pcm16: Data(repeating: 1, count: 640), rms: 0.2)
        try await dwell()
        #expect(ws.sentDataSnapshot().isEmpty)
        pump.close()
    }

    @Test("Muted and unmuted again while connecting: the call goes live and no command is needed")
    func unmuteBeforeReadyGoesLive() async throws {
        let (voice, audio, ws, _) = try await makeVoice()
        await voice.start(space: nil)
        voice.toggleMute()
        voice.toggleMute()
        #expect(voice.status == .connecting)

        ws.pushIncoming(Self.ready(muted: false))
        #expect(await pollUntil { voice.status == .listening })
        #expect(!voice.isMuted)
        #expect(!audio.isMuted)
        try await dwell()
        #expect(muteCommands(ws).isEmpty)
        voice.hangUp()
    }

    @Test("A pending mute does not carry over to the next call")
    func pendingMuteResetsOnHangUp() async throws {
        let (voice, audio, ws, _) = try await makeVoice()
        await voice.start(space: nil)
        voice.toggleMute()
        voice.hangUp()
        #expect(!voice.isMuted)

        // The mock socket is closed after a hang-up; a fresh one stands in for the next call.
        ws.closed = false
        await voice.start(space: nil)
        ws.pushIncoming(Self.ready(muted: false))
        #expect(await pollUntil { voice.status == .listening })
        #expect(!voice.isMuted)
        #expect(!audio.isMuted)
        try await dwell()
        #expect(muteCommands(ws).isEmpty)
        voice.hangUp()
    }

    @Test("A refused or busy start clears the pending mute", arguments: [
        #"{"ok":false,"error":"engine offline"}"#,
        #"{"ok":false,"busy":true,"error":"Voice already active on Mac"}"#,
    ])
    func failedStartClearsPendingMute(body: String) async throws {
        let (voice, _, _, transport) = try await makeVoice(body: body, holds: true)
        let start = Task { await voice.start(space: nil) }
        #expect(await pollUntil { transport.isHolding })
        voice.toggleMute()
        transport.release()
        await start.value
        #expect(!voice.isOpen)
        #expect(!voice.isMuted)
    }

    @Test("A direct call, which Desk cannot mute, does not go live after the user muted")
    func directCallMutedWhileConnectingStops() async throws {
        let (voice, audio, ws, transport) = try await makeVoice(
            body: Self.response(#","audioTransport":"direct""#),
            holds: true
        )
        let start = Task { await voice.start(space: nil) }
        #expect(await pollUntil { transport.isHolding })
        voice.toggleMute()
        transport.release()
        await start.value
        #expect(!voice.isOpen)
        #expect(voice.status == .error)
        #expect(voice.errorMessage?.contains("cannot mute") == true)
        #expect(!audio.started)
        #expect(ws.sentTextsSnapshot().isEmpty)
    }
}
