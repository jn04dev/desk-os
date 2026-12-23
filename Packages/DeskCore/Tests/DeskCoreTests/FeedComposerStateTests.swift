import Foundation
import Testing
@testable import DeskCore

@Suite("Desk OS v1.4.2 Live Voice Text & Paste Composer")
struct FeedComposerStateTests {
    // MARK: - 1. FeedComposerPolicy Pure Rules

    @Test("Composer remains available on Feed whether Live Voice is idle or active")
    func composerAvailabilityAcrossTabsAndVoiceState() {
        #expect(FeedComposerPolicy.isComposerAvailable(selectedTab: .feed, isVoiceOpen: false))
        #expect(FeedComposerPolicy.isComposerAvailable(selectedTab: .feed, isVoiceOpen: true))
        #expect(!FeedComposerPolicy.isComposerAvailable(selectedTab: .terminal, isVoiceOpen: false))
        #expect(!FeedComposerPolicy.isComposerAvailable(selectedTab: .terminal, isVoiceOpen: true))
        #expect(!FeedComposerPolicy.isComposerAvailable(selectedTab: .files, isVoiceOpen: false))
        #expect(!FeedComposerPolicy.isComposerAvailable(selectedTab: .files, isVoiceOpen: true))
    }

    @Test("Primary composer action never exposes Voice hang-up and preserves idle mic and local lock rules")
    func primaryActionMatrix() {
        // Idle Live Voice, empty draft: exact v1.4.1 behavior
        let idlePublic = FeedComposerPolicy.primaryAction(
            draftText: "",
            isSending: false,
            isBusyTarget: false,
            isVoiceOpen: false,
            isTargetPrivateLocal: false
        )
        #expect(idlePublic == .startVoice)
        #expect(!idlePublic.isDisabled)
        #expect(!idlePublic.triggersVoiceHangUp)

        let idlePrivate = FeedComposerPolicy.primaryAction(
            draftText: "   \n  ",
            isSending: false,
            isBusyTarget: false,
            isVoiceOpen: false,
            isTargetPrivateLocal: true
        )
        #expect(idlePrivate == .voiceBlockedLocal)
        #expect(idlePrivate.isDisabled)
        #expect(!idlePrivate.triggersVoiceHangUp)

        // Active Live Voice, empty draft: disabled Send (never Hang Up, never duplicate Voice start)
        let activeEmptyPublic = FeedComposerPolicy.primaryAction(
            draftText: "",
            isSending: false,
            isBusyTarget: false,
            isVoiceOpen: true,
            isTargetPrivateLocal: false
        )
        #expect(activeEmptyPublic == .sendDisabledWhileVoiceActive)
        #expect(activeEmptyPublic.isDisabled)
        #expect(!activeEmptyPublic.triggersVoiceHangUp)

        let activeEmptyPrivate = FeedComposerPolicy.primaryAction(
            draftText: "  ",
            isSending: false,
            isBusyTarget: true,
            isVoiceOpen: true,
            isTargetPrivateLocal: true
        )
        #expect(activeEmptyPrivate == .sendDisabledWhileVoiceActive)
        #expect(activeEmptyPrivate.isDisabled)
        #expect(!activeEmptyPrivate.triggersVoiceHangUp)

        // Active Live Voice + typed/pasted text -> Send (idle) or Queue/Steer (busy), including on private local Space
        let activeSendPublic = FeedComposerPolicy.primaryAction(
            draftText: "Paste transcript: https://example.com",
            isSending: false,
            isBusyTarget: false,
            isVoiceOpen: true,
            isTargetPrivateLocal: false
        )
        #expect(activeSendPublic == .send)
        #expect(activeSendPublic.submitsText)
        #expect(!activeSendPublic.triggersVoiceHangUp)

        let activeQueuePrivate = FeedComposerPolicy.primaryAction(
            draftText: "Private follow-up note",
            isSending: false,
            isBusyTarget: true,
            isVoiceOpen: true,
            isTargetPrivateLocal: true
        )
        #expect(activeQueuePrivate == .queueOrSteer)
        #expect(activeQueuePrivate.submitsText)
        #expect(!activeQueuePrivate.triggersVoiceHangUp)

        // Sending takes precedence over draft/voice state
        let sending = FeedComposerPolicy.primaryAction(
            draftText: "In flight",
            isSending: true,
            isBusyTarget: true,
            isVoiceOpen: true,
            isTargetPrivateLocal: false
        )
        #expect(sending == .sending)
        #expect(sending.isDisabled)
        #expect(!sending.triggersVoiceHangUp)
    }

    @Test("Placeholder copy adapts cleanly to active Live Voice, cross-Space peek, and compact width")
    func placeholderVariants() {
        #expect(
            FeedComposerPolicy.placeholder(
                spaceLabel: "ATHENA",
                isBusyTarget: false,
                isVoiceOpen: false,
                voiceTargetSpaceKey: nil,
                viewedSpaceKey: "ws-athena",
                compact: false
            ) == "Message ATHENA..."
        )
        #expect(
            FeedComposerPolicy.placeholder(
                spaceLabel: "ATHENA",
                isBusyTarget: false,
                isVoiceOpen: true,
                voiceTargetSpaceKey: "ws-athena",
                viewedSpaceKey: "ws-athena",
                compact: false
            ) == "Type or paste for ATHENA..."
        )
        #expect(
            FeedComposerPolicy.placeholder(
                spaceLabel: "WEBAPP",
                isBusyTarget: false,
                isVoiceOpen: true,
                voiceTargetSpaceKey: "ws-athena",
                viewedSpaceKey: "ws-webapp",
                compact: false,
                showDesktopHints: true
            ) == "Message WEBAPP... (↩ Send · Voice stays active)"
        )
        #expect(
            FeedComposerPolicy.placeholder(
                spaceLabel: "WEBAPP",
                isBusyTarget: true,
                isVoiceOpen: true,
                voiceTargetSpaceKey: "ws-athena",
                viewedSpaceKey: "ws-webapp",
                compact: true,
                showDesktopHints: true
            ) == "Queue or paste for WEBAPP..."
        )
    }

    @Test("Line limits and macOS composer height tighten smoothly while Live Voice is open")
    func composerSizingDuringLiveVoice() {
        #expect(FeedComposerPolicy.maxVisibleLines(isVoiceOpen: false) == 5)
        #expect(FeedComposerPolicy.maxVisibleLines(isVoiceOpen: true) == 4)

        let macHeightIdle = FeedComposerPolicy.macMaxComposerHeight(containerHeight: 600, isVoiceOpen: false)
        let macHeightVoice = FeedComposerPolicy.macMaxComposerHeight(containerHeight: 600, isVoiceOpen: true)
        #expect(macHeightVoice < macHeightIdle)
        #expect(macHeightVoice >= 108 && macHeightVoice <= 260)

        let shortWindowVoice = FeedComposerPolicy.macMaxComposerHeight(containerHeight: 320, isVoiceOpen: true)
        #expect(shortWindowVoice == 108.8 || shortWindowVoice >= 108)
        #expect(shortWindowVoice <= 120)
    }

    @Test("Submit route resolves Send vs Queue vs Steer accurately")
    func submitRouteMapping() {
        #expect(FeedComposerPolicy.submitRoute(isBusyTarget: false, steerRequested: false) == .sendPrompt)
        #expect(FeedComposerPolicy.submitRoute(isBusyTarget: false, steerRequested: true) == .sendPrompt)
        #expect(FeedComposerPolicy.submitRoute(isBusyTarget: true, steerRequested: false) == .queuePrompt)
        #expect(FeedComposerPolicy.submitRoute(isBusyTarget: true, steerRequested: true) == .steerPrompt)
    }

    // MARK: - 2. FeedDraftStore Per-Space Draft Isolation & Failure Recovery

    @Test("FeedDraftStore preserves independent per-Space drafts, handles large pastes, and restores failures safely")
    func draftStoreIsolationAndRestore() {
        var drafts = FeedDraftStore()
        let longTranscript = String(repeating: "Chat line 12:34 - Alex: check vendor invoice #4021\n", count: 100)
        #expect(longTranscript.utf8.count > 5_000)

        drafts.setDraft(longTranscript, for: "ws-athena")
        drafts.setDraft("Private tax note", for: "ws-local")

        #expect(drafts.hasNonEmptyDraft(for: "ws-athena"))
        #expect(drafts.hasNonEmptyDraft(for: "ws-local"))
        #expect(!drafts.hasNonEmptyDraft(for: "ws-other"))

        // Taking a blank draft returns nil without corrupting state
        drafts.setDraft("   \n  ", for: "ws-other")
        #expect(drafts.takeDraftForSend(spaceKey: "ws-other") == nil)

        // Taking ATHENA draft clears only ATHENA
        let taken = drafts.takeDraftForSend(spaceKey: "ws-athena")
        #expect(taken == longTranscript)
        #expect(drafts.draft(for: "ws-athena").isEmpty)
        #expect(drafts.draft(for: "ws-local") == "Private tax note")

        // If user starts typing a follow-up before failed send restores, both are preserved
        drafts.setDraft("Second thought", for: "ws-athena")
        drafts.restoreFailedDraft("First failed send", for: "ws-athena")
        #expect(drafts.draft(for: "ws-athena") == "First failed send\nSecond thought")

        // Selective scrub removes only private local keys
        drafts.clearDrafts(for: ["ws-local"])
        #expect(drafts.draft(for: "ws-local").isEmpty)
        #expect(!drafts.draft(for: "ws-athena").isEmpty)

        // Clear all wipes everything cleanly
        drafts.clearAll()
        #expect(drafts.activeSpaceKeys.isEmpty)
    }

    // MARK: - 3. DeskStore Integration: Text/Paste Send During Live Voice Without Interruption

    @Test("Sending 5 KB pasted text and queueing prompts during active Live Voice keeps voice uninterrupted across Spaces and preserves drafts")
    @MainActor
    func sendAndQueueDuringActiveLiveVoicePreservesCallAndDrafts() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        _ = try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net")!,
            bearerToken: "tok-voice-composer",
            localUnlockSecret: nil,
            device: PairedDeviceSummary(id: "dev-1", label: "iPhone", pairedAt: 1, lastUsedAt: 1, expiresAt: 9_999_999_999)
        )

        final class MockServerRecorder: @unchecked Sendable {
            let lock = NSLock()
            var promptCalls: [(paneId: String, text: String)] = []
            var queueCalls: [(spaceKey: String, paneId: String, text: String, mode: String)] = []
            var voiceStartSpaceKeys: [String] = []
            var voiceStopCount = 0
            var voiceStartBusyOnce = false
        }
        let recorder = MockServerRecorder()

        func makeSpace(
            key: String,
            workspaceId: String,
            number: Int,
            label: String,
            isAthena: Bool = false,
            focused: Bool = false,
            status: PaneStatus,
            paneId: String,
            local: Bool
        ) -> Space {
            Space(
                spaceKey: key,
                workspaceId: workspaceId,
                number: number,
                label: label,
                isAthena: isAthena,
                focused: focused,
                status: status,
                summary: "",
                checklist: [],
                checklistSource: .live,
                ctxPct: nil,
                activeOffload: nil,
                paneCount: 1,
                tabCount: 1,
                openDecisionCount: 0,
                blockedCount: 0,
                local: local,
                primaryPaneId: paneId,
                panes: [
                    Pane(
                        paneId: paneId,
                        workspaceId: workspaceId,
                        tabId: "\(workspaceId):t1",
                        title: label,
                        agent: .agy,
                        status: status,
                        local: local,
                        focused: focused
                    ),
                ],
                feed: [],
                artifacts: [],
                updatedAt: 1_796_500_000_000
            )
        }

        let athenaSpace = makeSpace(
            key: "ws-athena",
            workspaceId: "w1",
            number: 1,
            label: "ATHENA",
            isAthena: true,
            focused: true,
            status: .idle,
            paneId: "w1:p1",
            local: false
        )
        let webappBusySpace = makeSpace(
            key: "ws-webapp",
            workspaceId: "w2",
            number: 2,
            label: "WEBAPP",
            status: .working,
            paneId: "w2:p1",
            local: false
        )
        let privateLocalSpace = makeSpace(
            key: "ws-private",
            workspaceId: "w3",
            number: 3,
            label: "PERSONAL",
            status: .idle,
            paneId: "w3:p1",
            local: true
        )
        let snapshot = DeskSnapshot(
            schemaVersion: "desk-v2-2",
            generatedAt: 1_796_500_000_000,
            port: 8765,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [athenaSpace, webappBusySpace, privateLocalSpace],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )

        let transport = MockHTTPTransport()
        transport.handler = { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"

            if path == "/api/snapshot" {
                return (try JSONEncoder().encode(snapshot), 200)
            }
            if path == "/api/voice" && method == "POST" {
                let bodyObj = (req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
                let requestedKey = bodyObj["spaceKey"] as? String ?? "ws-athena"
                let isTakeover = bodyObj["takeover"] as? Bool ?? false
                let shouldRejectBusy = recorder.lock.withLock { () -> Bool in
                    recorder.voiceStartSpaceKeys.append(requestedKey)
                    if recorder.voiceStartBusyOnce && !isTakeover {
                        recorder.voiceStartBusyOnce = false
                        return true
                    }
                    return false
                }
                if shouldRejectBusy {
                    return (Data(#"{"ok":false,"busy":true,"error":"Voice active on Mac"}"#.utf8), 200)
                }
                let payload = """
                {
                  "ok": true,
                  "ticket": "ticket-v142-live",
                  "target": {"spaceKey": "\(requestedKey)", "label": "ATHENA", "paneId": "w1:p1", "isAthena": true},
                  "engine": {
                    "engine": "native_cli",
                    "label": "Antigravity Voice",
                    "ready": true,
                    "isCloud": false,
                    "audioOut": "pcm16",
                    "hint": "Ready"
                  }
                }
                """
                return (Data(payload.utf8), 200)
            }
            if path == "/api/voice" && method == "DELETE" {
                recorder.lock.withLock { recorder.voiceStopCount += 1 }
                return (Data(#"{"ok":true}"#.utf8), 200)
            }
            if path == "/api/prompt" && method == "POST" {
                let bodyObj = (req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
                let paneId = bodyObj["paneId"] as? String ?? ""
                let text = bodyObj["text"] as? String ?? ""
                recorder.lock.withLock { recorder.promptCalls.append((paneId, text)) }
                return (Data(#"{"delivered":true,"paneId":"\#(paneId)"}"#.utf8), 200)
            }
            if path.hasPrefix("/api/spaces/") && path.hasSuffix("/queue") && method == "POST" {
                let spaceKey = path
                    .replacingOccurrences(of: "/api/spaces/", with: "")
                    .replacingOccurrences(of: "/queue", with: "")
                let bodyObj = (req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
                let paneId = bodyObj["paneId"] as? String ?? ""
                let text = bodyObj["text"] as? String ?? ""
                let mode = bodyObj["mode"] as? String ?? "queue"
                recorder.lock.withLock { recorder.queueCalls.append((spaceKey, paneId, text, mode)) }
                return (Data(#"{"ok":true,"queued":true,"delivered":false}"#.utf8), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let wsTask = MockWebSocketTask()
        let wsFactory = MockWebSocketFactory(task: wsTask)
        let audio = MockAudioDuplexEngine()
        let defaults = UserDefaults(suiteName: "desk.test.v142.\(UUID().uuidString)")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: wsFactory,
            audioEngine: audio,
            defaults: defaults
        )

        await store.bootstrap()
        await store.refreshNow()
        store.selectSpace(athenaSpace)

        // Pre-populate drafts on two Spaces before starting Live Voice
        let pasted5KB = String(repeating: "Line from WhatsApp export: confirm supplier delivery date 2026-12-10.\n", count: 80)
        #expect(pasted5KB.utf8.count > 5_000)
        store.setComposerDraft(pasted5KB, for: athenaSpace.spaceKey)
        store.setComposerDraft("Queued follow-up for WebApp", for: webappBusySpace.spaceKey)

        // 1. Busy takeover rejection preserves all drafts
        recorder.lock.withLock { recorder.voiceStartBusyOnce = true }
        await store.voice.start(space: athenaSpace)
        #expect(store.voice.busyTakeoverPending)
        #expect(!store.voice.isOpen)
        #expect(store.composerDraft(for: athenaSpace.spaceKey) == pasted5KB)
        #expect(store.composerDraft(for: webappBusySpace.spaceKey) == "Queued follow-up for WebApp")

        // 2. Takeover succeeds; Live Voice is open and drafts remain intact
        await store.voice.start(space: athenaSpace, takeover: true)
        #expect(store.voice.isOpen)
        #expect(store.voice.targetSpaceKey == athenaSpace.spaceKey)
        #expect(audio.started)
        #expect(audio.stoppedCount == 0)
        #expect(store.composerDraft(for: athenaSpace.spaceKey) == pasted5KB)

        // 3. Send 5 KB pasted draft to ATHENA while Live Voice is active on ATHENA
        let takenAthena = try #require(store.takeComposerDraftForSend(spaceKey: athenaSpace.spaceKey))
        let sentAthena = await store.sendPrompt(text: takenAthena.text)
        #expect(sentAthena)
        #expect(store.voice.isOpen)
        #expect(!store.voice.isMuted)
        #expect(audio.started)
        #expect(audio.stoppedCount == 0)
        #expect(recorder.lock.withLock { recorder.voiceStopCount } == 0)
        #expect(store.composerDraft(for: athenaSpace.spaceKey).isEmpty)

        // 4. Switch to busy WEBAPP Space and queue a prompt while Live Voice stays active on ATHENA
        store.selectSpace(webappBusySpace)
        #expect(store.voice.shouldShowMoveVoiceBanner(viewedSpace: store.currentSpace))
        let takenWebApp = try #require(store.takeComposerDraftForSend(spaceKey: webappBusySpace.spaceKey))
        let queuedWebApp = await store.queueOrSteerPrompt(text: takenWebApp.text, mode: .queue)
        #expect(queuedWebApp)
        #expect(store.voice.isOpen)
        #expect(store.voice.targetSpaceKey == athenaSpace.spaceKey)
        #expect(audio.stoppedCount == 0)

        // 5. Switch to private local Space (even with autoFollowSpace enabled):
        // Live Voice stays on ATHENA (never switches to `local: true`), move banner stays hidden,
        // and typing/sending text to the local Space succeeds cleanly while voice continues on ATHENA.
        store.setAutoFollowVoice(true)
        store.selectSpace(privateLocalSpace)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(store.voice.isOpen)
        #expect(store.voice.targetSpaceKey == athenaSpace.spaceKey)
        #expect(!store.voice.shouldShowMoveVoiceBanner(viewedSpace: store.currentSpace))

        store.setComposerDraft("Private local text prompt", for: privateLocalSpace.spaceKey)
        let localAction = FeedComposerPolicy.primaryAction(
            draftText: store.composerDraft(for: privateLocalSpace.spaceKey),
            isSending: false,
            isBusyTarget: false,
            isVoiceOpen: store.voice.isOpen,
            isTargetPrivateLocal: privateLocalSpace.isPrivateLocal
        )
        #expect(localAction == .send)
        let takenPrivate = try #require(store.takeComposerDraftForSend(spaceKey: privateLocalSpace.spaceKey))
        let sentPrivate = await store.sendPrompt(text: takenPrivate.text)
        #expect(sentPrivate)
        #expect(store.voice.isOpen)
        #expect(store.voice.targetSpaceKey == athenaSpace.spaceKey)
        #expect(audio.stoppedCount == 0)

        // Verify exact recorded prompt & queue payloads
        let prompts = recorder.lock.withLock { recorder.promptCalls }
        let queues = recorder.lock.withLock { recorder.queueCalls }
        #expect(prompts.count == 2)
        #expect(prompts[0].paneId == "w1:p1")
        #expect(prompts[0].text == pasted5KB.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(prompts[1].paneId == "w3:p1")
        #expect(prompts[1].text == "Private local text prompt")
        #expect(queues.count == 1)
        #expect(queues[0].spaceKey == "ws-webapp")
        #expect(queues[0].text == "Queued follow-up for WebApp")
        #expect(queues[0].mode == "queue")

        // 6. Hanging up Live Voice preserves any remaining unsent drafts; unpair wipes them.
        store.setComposerDraft("Keep after hangup", for: athenaSpace.spaceKey)
        store.voice.hangUp()
        #expect(!store.voice.isOpen)
        #expect(store.composerDraft(for: athenaSpace.spaceKey) == "Keep after hangup")

        await store.unpair()
        #expect(store.composerDraft(for: athenaSpace.spaceKey).isEmpty)
    }
}
