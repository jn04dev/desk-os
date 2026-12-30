import Foundation
import Testing
@testable import DeskCore

/// JND-213: a Space whose Gemini CLI was updated under it asks for a refresh, in words that say why.
@Suite("Rollover banner")
@MainActor
struct RolloverBannerTests {
    private static func pane(
        _ agent: AgentKind = .agy,
        id: String = "w-athena:p1",
        status: PaneStatus = .idle,
        role: PaneRole? = .coordinator,
        local: Bool = false,
        stale: Bool? = nil
    ) -> Pane {
        Pane(
            paneId: id,
            workspaceId: "w-athena",
            tabId: "t",
            title: "lead",
            agent: agent,
            status: status,
            role: role,
            local: local,
            staleAgyBinary: stale
        )
    }

    private static func space(label: String = "ATHENA", panes: [Pane], local: Bool = false) -> Space {
        Space(
            spaceKey: "athena", workspaceId: "w-athena", number: 1, label: label, isAthena: false, focused: false,
            status: .idle, summary: "", checklist: [], checklistSource: .live, ctxPct: nil, activeOffload: nil,
            paneCount: panes.count, tabCount: 1, openDecisionCount: 0, blockedCount: 0, local: local,
            primaryPaneId: panes.first?.paneId, panes: panes, feed: [], artifacts: [], updatedAt: 0
        )
    }

    private static func candidate(_ reason: String) -> RolloverCandidate {
        RolloverCandidate(
            spaceKey: "athena", workspaceId: "w-athena", label: "ATHENA", paneId: "w-athena:p1", ctxPct: 72,
            staleMinutes: 0, reason: reason, handoverPath: "/tmp/HANDOVER.md", hasHandoverFile: false,
            suggestedLabel: ""
        )
    }

    private static func store() -> DeskStore {
        DeskChromeStateTests.makeStore()
    }

    private static func apply(_ space: Space, candidates: [RolloverCandidate] = [], to store: DeskStore) {
        store.handleSnapshotEvent(.snapshot(DeskChromeStateTests.snapshot([space], rolloverCandidates: candidates)))
    }

    private static func banner(
        _ space: Space,
        candidates: [RolloverCandidate] = [],
        refused: String? = nil
    ) throws -> RolloverBannerContent? {
        let store = store()
        apply(space, candidates: candidates, to: store)
        let summary = try #require(store.chrome.summary(for: "athena"))
        return summary.rolloverBanner(staleAgySpaceKey: refused)
    }

    @Test func staleAgyPaneAsksForARefreshWithTheExactTitle() throws {
        let space = Self.space(panes: [Self.pane(stale: true)])
        let shown = try #require(try Self.banner(space, candidates: [Self.candidate("any server wording")]))
        #expect(shown.title == "Refresh this session to enable Live Voice")
        #expect(shown.subtitle == "An update replaced the local Gemini CLI. Refresh to reconnect Live Voice.")
        #expect(shown.restoresLiveVoice)
        // The pane flag alone is enough, before the server lists a candidate.
        #expect(try Self.banner(space) == .staleAgy)
    }

    @Test func aLiveVoiceRefusalAsksForARefreshBeforeThePaneIsFlagged() throws {
        let space = Self.space(panes: [Self.pane()])
        #expect(try Self.banner(space, refused: "athena") == .staleAgy)
        #expect(try Self.banner(space, refused: "another") == nil)
    }

    @Test func otherCandidatesKeepTheirOwnReason() throws {
        let space = Self.space(panes: [Self.pane()])
        let shown = try #require(try Self.banner(space, candidates: [Self.candidate("Context at 72% (above 50% threshold)")]))
        #expect(shown.title == "Lead ready for refresh")
        #expect(shown.subtitle == "Context at 72% (above 50% threshold)")
        #expect(!shown.restoresLiveVoice)
    }

    /// One current Gemini pane keeps Live Voice working, so the banner must not claim it is blocked.
    @Test func oneCurrentGeminiPaneMeansLiveVoiceIsNotBlocked() throws {
        let space = Self.space(panes: [Self.pane(), Self.pane(id: "w-athena:p2", role: nil, stale: true)])
        #expect(try Self.banner(space) == nil)
        #expect(try Self.banner(space, candidates: [Self.candidate("server reason")]) == .leadReady(reason: "server reason"))
        // Unless the server has just refused to start it.
        #expect(try Self.banner(space, refused: "athena") == .staleAgy)
    }

    @Test func nothingToShowWhereARefreshCannotHelp() throws {
        // A stopped or retired pane is not one Live Voice would use.
        #expect(try Self.banner(Self.space(panes: [Self.pane(), Self.pane(id: "w-athena:p2", status: .stopped, stale: true)])) == nil)
        #expect(try Self.banner(Self.space(panes: [Self.pane(), Self.pane(id: "w-athena:p2", role: .retired, stale: true)])) == nil)
        // A private Space has no Live Voice.
        #expect(try Self.banner(Self.space(panes: [Self.pane(stale: true)], local: true)) == nil)
        // The Desk server's own Space cannot be rolled over.
        #expect(try Self.banner(Self.space(label: "DESK", panes: [Self.pane(stale: true)])) == nil)
    }

    @Test func aSuccessfulRefreshEndsAnEarlierLiveVoiceRefusal() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let space = Self.space(panes: [Self.pane()])
        let snapshot = DeskChromeStateTests.snapshot([space])
        let transport = MockHTTPTransport()
        transport.handler = { request in
            switch request.url?.path {
            case "/api/snapshot":
                return (try JSONEncoder().encode(snapshot), 200)
            case "/api/rollover":
                return (Data(#"{"ok":true,"dryRun":false,"workspaceId":"w-athena","oldTabAction":"closed"}"#.utf8), 200)
            case let path? where path.contains("voice"):
                return (Data(#"{"ok":false,"errorCode":"stale_agy_binary","staleAgyBinary":true,"spaceLabel":"ATHENA","error":"old"}"#.utf8), 200)
            default:
                return (Data(#"{"ok":true}"#.utf8), 200)
            }
        }
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "RolloverBannerTests-\(UUID().uuidString)")!
        )
        await store.bootstrap()
        store.selectSpace(space)

        await store.voice.start(space: space)
        #expect(store.voice.staleAgySpaceKey == "athena")
        let summary = try #require(store.chrome.summary(for: "athena"))
        #expect(summary.rolloverBanner(staleAgySpaceKey: store.voice.staleAgySpaceKey) == .staleAgy)

        #expect(await store.triggerRollover(space: space))
        #expect(store.voice.staleAgySpaceKey == nil)
        #expect(summary.rolloverBanner(staleAgySpaceKey: store.voice.staleAgySpaceKey) == nil)

        await store.snapshotStream.stop()
    }

    /// The server only flips the pane flag when the CLI is updated, so that change alone must reach the screen.
    @Test func aPaneTurningStaleAndBackUpdatesTheSummary() throws {
        let store = Self.store()
        Self.apply(Self.space(panes: [Self.pane()]), to: store)
        let summary = try #require(store.chrome.summary(for: "athena"))
        #expect(!summary.isStaleAgyBlocked)

        Self.apply(Self.space(panes: [Self.pane(stale: true)]), to: store)
        #expect(summary.isStaleAgyBlocked)
        #expect(summary.voiceEligibility == .staleAgyBinary(spaceLabel: "ATHENA"))

        Self.apply(Self.space(panes: [Self.pane()]), to: store)
        #expect(!summary.isStaleAgyBlocked)
        #expect(summary.voiceEligibility == .supported)
    }
}
