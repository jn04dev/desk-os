import Foundation
import Testing
@testable import DeskCore

@Suite("Voice eligibility and friendly copy")
struct VoiceEligibilityTests {
    private func pane(
        _ agent: AgentKind,
        status: PaneStatus = .idle,
        local: Bool = false,
        focused: Bool = false,
        staleAgyBinary: Bool? = nil
    ) -> Pane {
        Pane(
            paneId: UUID().uuidString,
            workspaceId: "w",
            tabId: "t",
            title: agent.rawValue,
            agent: agent,
            status: status,
            role: .coordinator,
            local: local,
            focused: focused,
            staleAgyBinary: staleAgyBinary
        )
    }

    private func space(_ label: String, panes: [Pane], local: Bool = false, athena: Bool = false, focused: Bool = false, feed: [FeedItem] = []) -> Space {
        Space(spaceKey: label.lowercased(), workspaceId: "w", number: 1, label: label, isAthena: athena, focused: focused, status: .idle, summary: "", checklist: [], checklistSource: .live, ctxPct: nil, activeOffload: nil, paneCount: panes.count, tabCount: 1, openDecisionCount: 0, blockedCount: 0, local: local, primaryPaneId: panes.first?.paneId, panes: panes, feed: feed, artifacts: [], updatedAt: 0)
    }

    @Test func decodesPaneStaleAgyBinaryStates() throws {
        func decodePane(_ extra: String) throws -> Pane {
            let json = """
            {"paneId":"p1","workspaceId":"w1","tabId":"t1","title":"ATHENA","agent":"agy","status":"idle","local":false,"focused":true,"updatedAt":0\(extra)}
            """
            return try JSONDecoder().decode(Pane.self, from: Data(json.utf8))
        }

        #expect(try decodePane(#","staleAgyBinary":true"#).staleAgyBinary == true)
        #expect(try decodePane(#","staleAgyBinary":false"#).staleAgyBinary == false)
        #expect(try decodePane("").staleAgyBinary == nil)
    }

    @Test func decodesVoiceSessionResponseErrorMetadata() throws {
        let staleJSON = """
        {"ok":false,"error":"ATHENA is running an older Gemini session after an update.","errorCode":"stale_agy_binary","spaceLabel":"ATHENA","staleAgyBinary":true}
        """
        let stale = try JSONDecoder().decode(VoiceSessionResponse.self, from: Data(staleJSON.utf8))
        #expect(!stale.ok)
        #expect(stale.errorCode == "stale_agy_binary")
        #expect(stale.spaceLabel == "ATHENA")
        #expect(stale.staleAgyBinary == true)
        #expect(stale.foundAgent == nil)

        let unknownAgentJSON = """
        {"ok":false,"error":"Unsupported","errorCode":"unsupported_agent","foundAgent":"future_bot","spaceLabel":"LAB"}
        """
        let unknownAgent = try JSONDecoder().decode(VoiceSessionResponse.self, from: Data(unknownAgentJSON.utf8))
        #expect(unknownAgent.foundAgent == .unknown)
        #expect(unknownAgent.spaceLabel == "LAB")
        #expect(unknownAgent.staleAgyBinary == nil)
    }

    @Test func oldPrivateMessagesDoNotLockThePublicMicrophone() {
        let old = FeedItem(id: "old", paneId: "p", role: .assistant, text: "sealed", at: "2026-12-16T10:00:00.000Z", local: true)
        let mixed = space("Mixed", panes: [pane(.agy)], feed: [old])
        #expect(mixed.isPrivateLocal, "its private message is still hidden and not stored")
        #expect(!mixed.isVoiceSealed)
        #expect(mixed.voiceEligibility == .supported)

        // One private pane is enough to keep Live Voice out.
        let worker = space("Worker", panes: [pane(.agy), pane(.claude, local: true)])
        #expect(worker.isVoiceSealed)
        #expect(worker.voiceEligibility == .privateLocal)
        #expect(!worker.supportsNativeCliVoice)
        #expect(worker.voiceEligibility.headline == "Private local Space")
        #expect(worker.voiceEligibility.explanation.contains("stays on the Mac"))
    }

    @Test func classifiesPrivateUnsupportedStaleAndSupportedSpaces() {
        #expect(space("Claude", panes: [pane(.claude)]).voiceEligibility == .unsupportedAgent(agent: .claude, spaceLabel: "Claude"))
        #expect(space("Local", panes: [pane(.agy, staleAgyBinary: true)], local: true).voiceEligibility == .privateLocal)
        #expect(space("Gemini", panes: [pane(.agy)]).voiceEligibility == .supported)
        #expect(space("Empty", panes: []).voiceEligibility == .noLiveAgyPane(spaceLabel: "Empty"))

        let staleSpace = space("ATHENA", panes: [pane(.agy, staleAgyBinary: true)], athena: true)
        #expect(staleSpace.voiceEligibility == .staleAgyBinary(spaceLabel: "ATHENA"))
        #expect(!staleSpace.voiceEligibility.isSupported)
        #expect(!staleSpace.supportsNativeCliVoice)
        #expect(staleSpace.voiceEligibility.headline == "Quick refresh needed for Live Voice")
        #expect(staleSpace.voiceEligibility.explanation.contains("ATHENA"))
        #expect(staleSpace.voiceEligibility.explanation.contains("Refresh ATHENA"))

        // If another live public agy pane in the same Space is fresh, the Space is supported.
        let mixedSpace = space("Mixed", panes: [pane(.agy, staleAgyBinary: true), pane(.agy, staleAgyBinary: false)])
        #expect(mixedSpace.voiceEligibility == .supported)
        #expect(mixedSpace.supportsNativeCliVoice)

        // Composer routes stale Space mic tap to inline warning card without disabling the button.
        let action = FeedComposerPolicy.primaryAction(
            draftText: "",
            isSending: false,
            isBusyTarget: false,
            isVoiceOpen: false,
            isTargetPrivateLocal: false,
            voiceEligibility: staleSpace.voiceEligibility
        )
        #expect(action == .voiceBlockedUnsupported)
        #expect(!action.isDisabled)
        #expect(
            FeedComposerPolicy.accessibilityLabel(for: action, spaceLabel: "ATHENA", voiceEligibility: staleSpace.voiceEligibility)
                == "Refresh Space after Gemini update to use Live Voice"
        )
    }

    @Test func picksAthenaThenFocusedFallbackAndSkipsStaleSpaces() {
        let athena = space("ATHENA", panes: [pane(.agy)], athena: true)
        let focused = space("Focused", panes: [pane(.agy)], focused: true)
        #expect(VoiceEligibilityResolver.bestFallbackSpace(from: [focused, athena])?.label == "ATHENA")

        let staleAthena = space("ATHENA", panes: [pane(.agy, staleAgyBinary: true)], athena: true)
        #expect(VoiceEligibilityResolver.bestFallbackSpace(from: [staleAthena, focused])?.label == "Focused")
        #expect(VoiceEligibilityResolver.bestFallbackSpace(from: [staleAthena]) == nil)
    }

    @Test func mapsRawErrorsWithoutLeakingServerJargon() {
        let result = friendlyVoiceError(from: "Native CLI Voice requires a live agy pane (found claude).")
        #expect(result.title == "Live Voice requires a Gemini session")
        #expect(!result.message.localizedCaseInsensitiveContains("native cli"))
        #expect(!result.message.localizedCaseInsensitiveContains("agy pane"))
        #expect(!result.message.contains("using Gemini"))
        #expect(friendlyVoiceError(from: "timed out waiting for CoreAudio ready").title == "Audio could not start")
        #expect(friendlyVoiceError(from: "Native CLI voice busy").title == "Live Voice is already in use")
    }

    @Test func mapsAllDeskServerErrorCodesCalmlyAndNeverSaysUsingGemini() {
        let staleRaw = "ATHENA is running an older Gemini session after an update. Restart that Space (or roll it over) to use Live Voice."
        let staleByCode = friendlyVoiceError(from: staleRaw, errorCode: "stale_agy_binary", spaceLabel: "ATHENA")
        #expect(staleByCode.title == "Quick refresh needed for Live Voice")
        #expect(staleByCode.message.contains("ATHENA"))
        #expect(!staleByCode.message.contains("using Gemini"))
        #expect(!staleByCode.title.contains("requires a Gemini session"))

        let staleByRaw = friendlyVoiceError(from: staleRaw, spaceLabel: "ATHENA")
        #expect(staleByRaw.title == "Quick refresh needed for Live Voice")
        #expect(!staleByRaw.message.contains("using Gemini"))

        let router = friendlyVoiceError(from: "shared api router", errorCode: "router_agy_unsupported", spaceLabel: "WEBAPP")
        #expect(router.title == "Switch Space for Live Voice")
        #expect(router.message.contains("WEBAPP"))

        let claude = friendlyVoiceError(from: "Unsupported", errorCode: "unsupported_agent", foundAgent: .claude, spaceLabel: "WEBAPP")
        #expect(claude.title == "Live Voice requires a Gemini session")
        #expect(claude.message.contains("This Space in WEBAPP is using Claude."))

        let bogusAgyFound = friendlyVoiceError(from: "Unsupported", errorCode: "unsupported_agent", foundAgent: .agy, spaceLabel: "ATHENA")
        #expect(bogusAgyFound.title == "Live Voice requires a Gemini session")
        #expect(!bogusAgyFound.message.contains("using Gemini"))

        let noAgy = friendlyVoiceError(from: "No agy", errorCode: "no_agy_pane", foundAgent: .claude, spaceLabel: "LAB")
        #expect(noAgy.title == "Live Voice requires a Gemini session")
        #expect(noAgy.message.contains("LAB does not have a live Gemini session ready."))

        let priv = friendlyVoiceError(from: "private", errorCode: "private_space")
        #expect(priv.title == "Live Voice is unavailable here")

        let privMacBusy = friendlyVoiceError(from: "busy", errorCode: "private_mac_voice_active")
        #expect(privMacBusy.title == "Live Voice is already in use")
        #expect(privMacBusy.message.contains("private Space"))

        let macBusy = friendlyVoiceError(from: "busy", errorCode: "mac_voice_active", spaceLabel: "ATHENA")
        #expect(macBusy.title == "Live Voice is already in use")

        let stopped = friendlyVoiceError(from: "gone", errorCode: "pane_stopped")
        #expect(stopped.title == "Session is no longer running")

        let unavailable = friendlyVoiceError(from: "off", errorCode: "voice_unavailable")
        #expect(unavailable.title == "Live Voice is temporarily unavailable")

        let audioBridge = friendlyVoiceError(from: "Your Mac's audio bridge stopped unexpectedly")
        #expect(audioBridge.title == "Audio could not start")

        // Unknown raw text mentioning "gemini" must NOT trigger "requires a Gemini session".
        let unknownGemini = friendlyVoiceError(from: "Unexpected Gemini transport reset")
        #expect(unknownGemini.title == "Live Voice could not start")
    }

    @Test func ignoresWhitespaceSelections() {
        #expect(VoiceSelectionSanitizer.text(" \n\t") == nil)
        #expect(VoiceSelectionSanitizer.text(" hello ") == " hello ")
    }
}
