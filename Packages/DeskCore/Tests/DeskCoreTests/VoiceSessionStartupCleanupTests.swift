import Foundation
import Testing
@testable import DeskCore

@Suite("Live Voice start failure cleanup and the Move Voice banner rule")
@MainActor
struct VoiceSessionStartupCleanupTests {
    private struct MicDenied: Error {}

    private func makeSpace(key: String, label: String) -> Space {
        Space(
            spaceKey: key, workspaceId: "w-\(key)", number: 0, label: label,
            isAthena: key == "athena", focused: false, status: .waiting, summary: "", checklist: [],
            checklistSource: .live, ctxPct: 20, activeOffload: nil, paneCount: 1, tabCount: 1,
            openDecisionCount: 0, blockedCount: 0, local: false, primaryPaneId: "w1:p1",
            panes: [Pane(paneId: "w1:p1", workspaceId: "w-\(key)", tabId: "t1", title: label, agent: .agy, status: .waiting, local: false)],
            feed: [], artifacts: [], updatedAt: 0
        )
    }

    private func makeController(
        voiceResponse: String
    ) async throws -> (VoiceSessionController, MockWebSocketTask, MockAudioDuplexEngine) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in (Data(voiceResponse.utf8), 200) }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )
        controller.deadMicWatchdogInterval = .seconds(30)
        return (controller, ws, audio)
    }

    private static let athenaResponse = #"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s-start","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#

    @Test("If the audio engine fails to start, the session tears down fully")
    func engineStartFailureTearsDownThePump() async throws {
        let (controller, ws, audio) = try await makeController(voiceResponse: Self.athenaResponse)
        audio.setStartError(MicDenied())

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA"))

        // The failure path goes through hangUp(): socket closed, engine stopped, every engine
        // handler cleared (so nothing can reach the closed pump), and the error is shown.
        #expect(controller.status == .error)
        #expect(!controller.isOpen)
        #expect(controller.errorMessage != nil)
        #expect(ws.closed)
        #expect(audio.stoppedCount >= 1)
        let handlers = audio.engineHandlersSnapshot()
        #expect(!handlers.drained)
        #expect(!handlers.released)
        #expect(!handlers.diagnostics)
        audio.emitPlayoutDrained()
        audio.emitPlaybackReleased()
        #expect(ws.sentTextsSnapshot().isEmpty)
    }

    @Test("Move Voice banner stays hidden while Live Voice has no target Space yet")
    func moveVoiceBannerNeedsATarget() async throws {
        // /api/voice returns no target and the call is not tied to a Space, so there is no target key.
        let (controller, _, _) = try await makeController(
            voiceResponse: #"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s-start"}"#
        )
        await controller.start(space: nil)
        #expect(controller.isOpen)
        #expect(controller.targetSpaceKey == nil)
        #expect(!controller.shouldShowMoveVoiceBanner(viewedSpace: makeSpace(key: "desk-ios", label: "DESK IOS")))
        controller.hangUp()

        // With a target, another non-local Space still gets the banner and the target itself does not.
        let (targeted, _, _) = try await makeController(voiceResponse: Self.athenaResponse)
        await targeted.start(space: makeSpace(key: "athena", label: "ATHENA"))
        #expect(targeted.targetSpaceKey == "athena")
        #expect(targeted.shouldShowMoveVoiceBanner(viewedSpace: makeSpace(key: "desk-ios", label: "DESK IOS")))
        #expect(!targeted.shouldShowMoveVoiceBanner(viewedSpace: makeSpace(key: "athena", label: "ATHENA")))
        targeted.hangUp()
    }
}
