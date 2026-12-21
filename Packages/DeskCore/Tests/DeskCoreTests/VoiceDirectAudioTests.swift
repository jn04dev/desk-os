import Foundation
import Testing
@testable import DeskCore

@Suite("Direct local Mac audio (audioTransport)")
@MainActor
struct VoiceDirectAudioTests {
    private static let readyEvent = #"{"type":"ready","sessionId":"s1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":360,"engine":{"engine":"native_cli","label":"Engine C","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#

    private func space(_ key: String, _ label: String) -> Space {
        Space(
            spaceKey: key, workspaceId: "w-\(key)", number: key == "athena" ? 0 : 1, label: label,
            isAthena: key == "athena", focused: false, status: .waiting, summary: "", checklist: [],
            checklistSource: .live, ctxPct: 20, activeOffload: nil, paneCount: 1, tabCount: 1,
            openDecisionCount: 0, blockedCount: 0, local: false, primaryPaneId: "w-\(key):p1",
            panes: [Pane(paneId: "w-\(key):p1", workspaceId: "w-\(key)", tabId: "t1", title: label, agent: .agy, status: .waiting, local: false)],
            feed: [], artifacts: [], updatedAt: 0
        )
    }

    private func makeVoice(audioTransport: String?) async throws
        -> (VoiceSessionController, MockAudioDuplexEngine, MockWebSocketTask, MockHTTPTransport)
    {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        let transportField = audioTransport.map { #","audioTransport":"\#($0)""# } ?? ""
        let http = MockHTTPTransport()
        http.handler = { _ in
            let body = #"{"ok":true,"ticket":"0123456789abcdef0123456789abcdef","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w-athena:p1","isAthena":true}\#(transportField)}"#
            return (Data(body.utf8), 200)
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let voice = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: http),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )
        voice.deadMicWatchdogInterval = .milliseconds(40)
        return (voice, audio, ws, http)
    }

    @Test("Decodes audioTransport: direct, tunnel, omitted, and unknown values fall back to tunnel")
    func decodesAudioTransport() throws {
        func decode(_ extra: String) throws -> VoiceSessionResponse {
            try JSONDecoder().decode(VoiceSessionResponse.self, from: Data(#"{"ok":true\#(extra)}"#.utf8))
        }
        #expect(try decode(#","audioTransport":"direct""#).audioTransport == .direct)
        #expect(try decode(#","audioTransport":"tunnel""#).audioTransport == .tunnel)
        #expect(try decode(#","audioTransport":"quantum""#).audioTransport == .tunnel)
        #expect(try decode("").audioTransport == nil)
        #expect(String(decoding: try VoiceCommand.keepalive.encodeJSON(), as: UTF8.self) == #"{"type":"keepalive"}"#)
    }

    @Test("Direct: skips AVAudioEngine, watchdog and mute, keeps Space switching and hang-up on the control socket")
    func directSkipsLocalAudio() async throws {
        let (voice, audio, ws, http) = try await makeVoice(audioTransport: "direct")
        await voice.start(space: space("athena", "ATHENA"))

        let voiceReq = try #require(http.recordedRequests.last)
        #expect(voiceReq.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader)?
            .contains(DeskProtocolConstants.voiceDirectCapability) == true)
        #expect(voice.isOpen)
        #expect(voice.isDirectLocalAudio)
        #expect(!audio.started)

        ws.pushIncoming(.text(Self.readyEvent))
        #expect(await pollUntil { voice.status == .listening })
        // Dwell well past the 40ms dead-mic watchdog so the "never fired" checks below mean something.
        try await Task.sleep(for: .milliseconds(200))
        #expect(voice.status == .listening)
        #expect(voice.micSilenceWarning == nil)
        #expect(!voice.isAutoRecoveringMic)
        #expect(audio.forcedResumeCountSnapshot() == 0)

        voice.setMuted(true)
        voice.toggleMute()
        #expect(!voice.isMuted)

        await voice.switchTarget(to: space("desk", "DESK"))
        #expect(await pollUntil {
            ws.sentTextsSnapshot().contains { $0.contains("set_target") && $0.contains("desk") }
        })
        let sent = ws.sentTextsSnapshot()
        #expect(!sent.contains { $0.contains("set_mute") })
        #expect(ws.sentDataSnapshot().isEmpty)

        voice.hangUp()
        #expect(!voice.isOpen)
        #expect(!voice.isDirectLocalAudio)
        #expect(ws.closed)
    }

    @Test("Omitted audioTransport keeps the tunnel: AVAudioEngine starts and mute works")
    func omittedMeansTunnel() async throws {
        let (voice, audio, ws, _) = try await makeVoice(audioTransport: nil)
        await voice.start(space: space("athena", "ATHENA"))
        #expect(voice.isOpen)
        #expect(!voice.isDirectLocalAudio)
        #expect(audio.started)

        ws.pushIncoming(.text(Self.readyEvent))
        try await Task.sleep(for: .milliseconds(30))
        voice.setMuted(true)
        #expect(voice.isMuted)
        voice.hangUp()
    }
}
