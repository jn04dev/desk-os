import Foundation
import Testing
@testable import DeskCore

@Suite("Voice eligibility and friendly copy")
struct VoiceEligibilityTests {
    private func pane(_ agent: AgentKind, status: PaneStatus = .idle, local: Bool = false, focused: Bool = false) -> Pane {
        Pane(paneId: UUID().uuidString, workspaceId: "w", tabId: "t", title: agent.rawValue, agent: agent, status: status, role: .coordinator, local: local, focused: focused)
    }

    private func space(_ label: String, panes: [Pane], local: Bool = false, athena: Bool = false, focused: Bool = false) -> Space {
        Space(spaceKey: label.lowercased(), workspaceId: "w", number: 1, label: label, isAthena: athena, focused: focused, status: .idle, summary: "", checklist: [], checklistSource: .live, ctxPct: nil, activeOffload: nil, paneCount: panes.count, tabCount: 1, openDecisionCount: 0, blockedCount: 0, local: local, primaryPaneId: panes.first?.paneId, panes: panes, feed: [], artifacts: [], updatedAt: 0)
    }

    @Test func classifiesPrivateUnsupportedAndSupportedSpaces() {
        #expect(space("Claude", panes: [pane(.claude)]).voiceEligibility == .unsupportedAgent(agent: .claude, spaceLabel: "Claude"))
        #expect(space("Local", panes: [pane(.agy)], local: true).voiceEligibility == .privateLocal)
        #expect(space("Gemini", panes: [pane(.agy)]).voiceEligibility == .supported)
        #expect(space("Empty", panes: []).voiceEligibility == .noLiveAgyPane(spaceLabel: "Empty"))
    }

    @Test func picksAthenaThenFocusedFallback() {
        let athena = space("ATHENA", panes: [pane(.agy)], athena: true)
        let focused = space("Focused", panes: [pane(.agy)], focused: true)
        #expect(VoiceEligibilityResolver.bestFallbackSpace(from: [focused, athena])?.label == "ATHENA")
    }

    @Test func mapsRawErrorsWithoutLeakingServerJargon() {
        let result = friendlyVoiceError(from: "Native CLI Voice requires a live agy pane (found claude).")
        #expect(result.title == "Live Voice requires a Gemini session")
        #expect(!result.message.localizedCaseInsensitiveContains("native cli"))
        #expect(!result.message.localizedCaseInsensitiveContains("agy pane"))
        #expect(friendlyVoiceError(from: "timed out waiting for CoreAudio ready").title == "Audio could not start")
        #expect(friendlyVoiceError(from: "Native CLI voice busy").title == "Live Voice is already in use")
    }

    @Test func ignoresWhitespaceSelections() {
        #expect(VoiceSelectionSanitizer.text(" \n\t") == nil)
        #expect(VoiceSelectionSanitizer.text(" hello ") == " hello ")
    }
}
