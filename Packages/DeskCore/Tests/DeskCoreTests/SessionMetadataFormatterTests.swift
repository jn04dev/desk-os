import Foundation
import Testing
@testable import DeskCore

@Suite("SessionMetadataFormatter")
struct SessionMetadataFormatterTests {
    private func makeDefaults(_ name: String) -> UserDefaults {
        let suiteName = "dev.jn04.desk.tests.metadata.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeSpace(
        pane: Pane?,
        ctxPct: Double? = nil,
        gitBranch: String? = nil,
        activeOffload: String? = nil,
        local: Bool = false
    ) -> Space {
        Space(
            spaceKey: "desk-ios",
            workspaceId: "w3D",
            number: 3,
            label: "DESK IOS",
            isAthena: false,
            focused: true,
            status: .working,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: ctxPct,
            activeOffload: activeOffload,
            paneCount: pane == nil ? 0 : 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: local,
            primaryPaneId: pane?.paneId,
            panes: pane.map { [$0] } ?? [],
            feed: [],
            artifacts: [],
            updatedAt: 1_795_900_000_000,
            gitBranch: gitBranch
        )
    }

    @Test("Decodes Pane.effort backward-compatibly across present, null, and omitted JSON fields")
    func decodesPaneEffortBackwardCompatibly() throws {
        let withEffort = """
        {
          "paneId": "w3D:p5",
          "workspaceId": "w3D",
          "tabId": "t1",
          "title": "DESK IOS Lead",
          "agent": "agy",
          "status": "working",
          "role": "coordinator",
          "cwd": "/Users/demo/Code/desk-ios",
          "model": "Gemini 4 Neon (XHigh)",
          "effort": "xhigh",
          "ctxPct": 32,
          "quota5h": 5,
          "quotaWk": 94,
          "local": false,
          "focused": true,
          "updatedAt": 1795900000000
        }
        """
        let p1 = try JSONDecoder().decode(Pane.self, from: Data(withEffort.utf8))
        #expect(p1.model == "Gemini 4 Neon (XHigh)")
        #expect(p1.effort == "xhigh")
        #expect(p1.ctxPct == 32)
        #expect(p1.quota5h == 5)
        #expect(p1.quotaWk == 94)

        let withNullEffort = withEffort.replacingOccurrences(of: #""effort": "xhigh""#, with: #""effort": null"#)
        let p2 = try JSONDecoder().decode(Pane.self, from: Data(withNullEffort.utf8))
        #expect(p2.effort == nil)

        let legacyWithoutEffort = withEffort.replacingOccurrences(of: #""effort": "xhigh","#, with: "")
        let p3 = try JSONDecoder().decode(Pane.self, from: Data(legacyWithoutEffort.utf8))
        #expect(p3.effort == nil)
        #expect(p3.model == "Gemini 4 Neon (XHigh)")
    }

    @Test("Formats model + effort without duplicating effort already inside model")
    func formatsModelAndEffortWithoutDuplication() {
        // Real desk-v2 live payloads already include parenthesized effort in model
        #expect(
            SessionMetadataFormatter.formatModelAndEffort(
                model: "Gemini 4 Neon (XHigh)",
                effort: "xhigh",
                agent: .agy
            ) == "Gemini 4 Neon (XHigh)"
        )
        #expect(
            SessionMetadataFormatter.formatModelAndEffort(
                model: "Opus 5.5 (High)",
                effort: "high",
                agent: .claude
            ) == "Opus 5.5 (High)"
        )
        #expect(
            SessionMetadataFormatter.formatModelAndEffort(
                model: "GPT-6.2 Astra (XHigh)",
                effort: "xhigh",
                agent: .codex
            ) == "GPT-6.2 Astra (XHigh)"
        )

        // When model omits effort, append cleanly formatted effort
        #expect(
            SessionMetadataFormatter.formatModelAndEffort(
                model: "Gemini 4 Neon",
                effort: "xhigh",
                agent: .agy
            ) == "Gemini 4 Neon (XHigh)"
        )
        #expect(
            SessionMetadataFormatter.formatModelAndEffort(
                model: "Claude Opus 5.5",
                effort: "medium",
                agent: .claude
            ) == "Claude Opus 5.5 (Medium)"
        )

        // Avoids false-positive substring match ("low" inside "workflow")
        #expect(
            SessionMetadataFormatter.formatModelAndEffort(
                model: "Workflow Model",
                effort: "low",
                agent: .claude
            ) == "Workflow Model (Low)"
        )

        // Avoids duplicating when model already has a parenthesized effort even if raw effort differs
        #expect(
            SessionMetadataFormatter.formatModelAndEffort(
                model: "Opus 5.5 (XHigh)",
                effort: "high",
                agent: .claude
            ) == "Opus 5.5 (XHigh)"
        )

        // Missing model falls back to agent + effort cleanly
        #expect(
            SessionMetadataFormatter.formatModelAndEffort(
                model: nil,
                effort: "high",
                agent: .claude
            ) == "Claude (High)"
        )
        #expect(
            SessionMetadataFormatter.formatModelAndEffort(
                model: nil,
                effort: nil,
                agent: .codex
            ) == nil
        )
    }

    @Test("Classifies context percentage into normal (<65%), warning (>=65%), and critical (>=75%) severity buckets")
    func contextSeverityBucketsAndBounds() {
        #expect(SessionMetadataFormatter.contextSeverity(for: 0) == .normal)
        #expect(SessionMetadataFormatter.contextSeverity(for: 64.9) == .normal)
        #expect(SessionMetadataFormatter.contextSeverity(for: 65.0) == .warning)
        #expect(SessionMetadataFormatter.contextSeverity(for: 74.9) == .warning)
        #expect(SessionMetadataFormatter.contextSeverity(for: 75.0) == .critical)
        #expect(SessionMetadataFormatter.contextSeverity(for: 98.0) == .critical)
        #expect(SessionMetadataFormatter.contextSeverity(for: .nan) == .normal)

        // Displayed rounded percentage matches severity color (64.6 -> 65% amber, 74.5 -> 75% red)
        let warnPane = Pane(paneId: "p1", workspaceId: "w1", tabId: "t1", title: "P", agent: .agy, status: .idle, ctxPct: 64.6)
        let warnSummary = SessionMetadataFormatter.format(space: makeSpace(pane: warnPane), pane: warnPane)
        #expect(warnSummary.contextLabel == "65% ctx")
        #expect(warnSummary.contextSeverity == .warning)

        let critPane = Pane(paneId: "p2", workspaceId: "w1", tabId: "t1", title: "P", agent: .agy, status: .idle, ctxPct: 74.5)
        let critSummary = SessionMetadataFormatter.format(space: makeSpace(pane: critPane), pane: critPane)
        #expect(critSummary.contextLabel == "75% ctx")
        #expect(critSummary.contextSeverity == .critical)
    }

    @Test("Formats quota pills, cwd folder basenames, and cleanly omits nil or blank fields")
    func formatsQuotaFolderAndOmitsNilFields() {
        #expect(SessionMetadataFormatter.formatQuota(quota5h: 5, quotaWk: 94) == "5h 5% · wk 94%")
        #expect(SessionMetadataFormatter.formatQuota(quota5h: nil, quotaWk: 1) == "wk 1%")
        #expect(SessionMetadataFormatter.formatQuota(quota5h: 18, quotaWk: nil) == "5h 18%")
        #expect(SessionMetadataFormatter.formatQuota(quota5h: nil, quotaWk: nil) == nil)
        #expect(SessionMetadataFormatter.formatQuota(quota5h: .nan, quotaWk: .infinity) == nil)

        #expect(SessionMetadataFormatter.folderBasename(from: "/Users/demo/Code/desk-ios") == "desk-ios")
        #expect(SessionMetadataFormatter.folderBasename(from: "/Users/demo/Code/desk-ios/") == "desk-ios")
        #expect(SessionMetadataFormatter.folderBasename(from: "/Users/demo") == "demo")
        #expect(SessionMetadataFormatter.folderBasename(from: "/") == "/")
        #expect(SessionMetadataFormatter.folderBasename(from: "   ") == nil)
        #expect(SessionMetadataFormatter.folderBasename(from: nil) == nil)

        // Full agy pane matching live desk-v2 snapshot
        let agyPane = Pane(
            paneId: "w3D:p5",
            workspaceId: "w3D",
            tabId: "t1",
            title: "DESK IOS Lead",
            agent: .agy,
            status: .working,
            role: .coordinator,
            cwd: "/Users/demo/Code/desk-ios",
            model: "Gemini 4 Neon (XHigh)",
            effort: "xhigh",
            ctxPct: 68,
            quota5h: 5,
            quotaWk: 94
        )
        let agySpace = makeSpace(pane: agyPane, ctxPct: 32, gitBranch: "main", activeOffload: "Opus review")
        let agySummary = SessionMetadataFormatter.format(space: agySpace, pane: agyPane, isLocked: false)
        #expect(agySummary.agentLabel == "AGY")
        #expect(agySummary.modelLabel == "Gemini 4 Neon (XHigh)")
        #expect(agySummary.showsDistinctAgentBadge == true)
        #expect(agySummary.contextPercent == 68)
        #expect(agySummary.contextLabel == "68% ctx")
        #expect(agySummary.contextCompactLabel == "68%")
        #expect(agySummary.contextSeverity == .warning)
        #expect(agySummary.quotaLabel == "5h 5% · wk 94%")
        #expect(agySummary.gitBranch == "main")
        #expect(agySummary.folderName == "desk-ios")
        #expect(agySummary.activeOffload == "Opus review")
        #expect(!agySummary.isEmpty)

        // Minimal codex pane with nil quotas, branch, offload
        let codexPane = Pane(
            paneId: "w3K:p1",
            workspaceId: "w3K",
            tabId: "t1",
            title: "Codex",
            agent: .codex,
            status: .idle,
            cwd: nil,
            model: "GPT-6.2 Astra",
            effort: "xhigh",
            ctxPct: 76,
            quota5h: nil,
            quotaWk: nil
        )
        let codexSpace = makeSpace(pane: codexPane, ctxPct: nil, gitBranch: "  ", activeOffload: nil)
        let codexSummary = SessionMetadataFormatter.format(space: codexSpace, pane: codexPane, isLocked: false)
        #expect(codexSummary.agentLabel == "Codex")
        #expect(codexSummary.modelLabel == "GPT-6.2 Astra (XHigh)")
        #expect(codexSummary.contextSeverity == .critical)
        #expect(codexSummary.quotaLabel == nil)
        #expect(codexSummary.gitBranch == nil)
        #expect(codexSummary.folderName == nil)
        #expect(codexSummary.activeOffload == nil)
    }

    @Test("Locked private Space returns empty metadata summary and redaction scrubs effort and activeOffload")
    @MainActor
    func lockedPrivateSpaceScrubsMetadataFailClosed() {
        let privatePane = Pane(
            paneId: "w9:p1",
            workspaceId: "w9",
            tabId: "t1",
            title: "Health Lead",
            agent: .claude,
            status: .idle,
            cwd: "/Users/demo/Private/Notes",
            model: "Opus 5.5 (High)",
            effort: "high",
            ctxPct: 45,
            quota5h: 10,
            quotaWk: 20,
            local: true
        )
        let privateSpace = makeSpace(
            pane: privatePane,
            ctxPct: 45,
            gitBranch: "private-branch",
            activeOffload: "Opus review",
            local: true
        )

        let lockedSummary = SessionMetadataFormatter.format(space: privateSpace, pane: privatePane, isLocked: true)
        #expect(lockedSummary == .empty)
        #expect(lockedSummary.isEmpty)

        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1_795_900_000_000,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [privateSpace],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
        let redacted = DeskStore.redactedSnapshotForLockedState(snap)
        let redactedSpace = redacted.spaces[0]
        #expect(redactedSpace.activeOffload == nil)
        #expect(redactedSpace.gitBranch == nil)
        #expect(redactedSpace.panes[0].model == nil)
        #expect(redactedSpace.panes[0].effort == nil)
        #expect(redactedSpace.panes[0].cwd == nil)
    }

    @Test("showSessionMetadataStrip defaults ON, persists in DeskFeatureSettings, and updates on DeskStore")
    @MainActor
    func showSessionMetadataStripSettingPersists() throws {
        let defaults = makeDefaults("strip-setting")
        #expect(DeskFeatureSettings.load(from: defaults).showSessionMetadataStrip == true)

        let store = DeskStore(
            auth: DeskAuthManager(secretStore: InMemorySecretStore()),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults
        )
        #expect(store.showSessionMetadataStrip == true)

        store.setShowSessionMetadataStrip(false)
        #expect(store.showSessionMetadataStrip == false)
        #expect(DeskFeatureSettings.load(from: defaults).showSessionMetadataStrip == false)

        // Backwards-compatible Codable decode defaults to true when absent
        let legacyJSON = #"{"showSpacePreviewAndBranch":true,"showTurnReceipts":true,"showAgentOptionButtons":true,"decisionKeyHintsExpanded":false}"#
        let decoded = try JSONDecoder().decode(DeskFeatureSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.showSessionMetadataStrip == true)
    }
}
