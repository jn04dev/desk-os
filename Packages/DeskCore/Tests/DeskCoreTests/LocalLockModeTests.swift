import Foundation
import Testing
@testable import DeskCore

@Suite("Lean Security Policy & Live Voice Privacy Boundary")
struct LocalLockModeTests {
    private static func makeSpace(
        key: String,
        label: String,
        isAthena: Bool = false,
        local: Bool,
        feedText: String = "Visible line"
    ) -> Space {
        Space(
            spaceKey: key,
            workspaceId: "w-\(key)",
            number: isAthena ? 0 : 1,
            label: label,
            isAthena: isAthena,
            focused: isAthena,
            status: .waiting,
            summary: local ? "Local summary" : "Public summary",
            checklist: [],
            checklistSource: .live,
            ctxPct: 25,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: local,
            primaryPaneId: "w-\(key):p1",
            panes: [
                Pane(
                    paneId: "w-\(key):p1",
                    workspaceId: "w-\(key)",
                    tabId: "t1",
                    title: "\(label) Lead",
                    agent: .agy,
                    status: .waiting,
                    role: .coordinator,
                    local: local,
                    focused: true,
                    updatedAt: 100
                ),
            ],
            feed: [
                FeedItem(
                    id: "f-\(key)-1",
                    paneId: "w-\(key):p1",
                    role: .assistant,
                    text: feedText,
                    at: "2026-12-04T18:00:00Z",
                    local: local
                ),
            ],
            artifacts: [],
            updatedAt: 100
        )
    }

    private static func makeSnapshot(
        lockMode: LocalLockMode?,
        requireBiometricStepUp: Bool = false,
        portKind: PortKind = .remote
    ) -> DeskSnapshot {
        let spaces = [
            makeSpace(key: "athena", label: "ATHENA", isAthena: true, local: false, feedText: "Athena public feed"),
            makeSpace(key: "tax", label: "TAX", isAthena: false, local: true, feedText: "Local tax notes"),
        ]
        let security = lockMode.map {
            SnapshotSecurityPolicy(localLockMode: $0, requireBiometricStepUp: requireBiometricStepUp)
        }
        return DeskSnapshot(
            schemaVersion: "desk-v2-2",
            generatedAt: 1796400000000,
            port: portKind == .local ? 8765 : 8766,
            portKind: portKind,
            herdrOnline: true,
            herdrError: nil,
            spaces: spaces,
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: VoiceEngineStatus(
                engine: .nativeCli,
                label: "Antigravity Live Voice",
                ready: true,
                isCloud: false,
                audioOut: .pcm16,
                hint: "Ready"
            ),
            telemetry: .empty,
            reviewQueue: nil,
            security: security
        )
    }

    @Test("LocalLockMode and SnapshotSecurityPolicy decode all wire values cleanly and default to .off / false")
    func securityPolicyCleanDecodeAndDefaults() throws {
        let dec = JSONDecoder()
        #expect(try dec.decode(LocalLockMode.self, from: Data(#""off""#.utf8)) == .off)
        #expect(try dec.decode(LocalLockMode.self, from: Data(#""timeout_15m""#.utf8)) == .timeout15m)
        #expect(try dec.decode(LocalLockMode.self, from: Data(#""background""#.utf8)) == .background)
        #expect(try dec.decode(LocalLockMode.self, from: Data(#""unknown_future_mode""#.utf8)) == .off)

        let presentSnap = Self.makeSnapshot(lockMode: .off, requireBiometricStepUp: false)
        let decodedPresent = try dec.decode(DeskSnapshot.self, from: try JSONEncoder().encode(presentSnap))
        #expect(decodedPresent.security?.localLockMode == .off)
        #expect(decodedPresent.security?.requireBiometricStepUp == false)

        let legacySnap = Self.makeSnapshot(lockMode: nil)
        let decodedLegacy = try dec.decode(DeskSnapshot.self, from: try JSONEncoder().encode(legacySnap))
        #expect(decodedLegacy.security == nil)
        #expect(decodedLegacy.resolvedSecurity.localLockMode == .off)
        #expect(decodedLegacy.resolvedSecurity.requireBiometricStepUp == false)
    }

    @Test("DeskStore defaults smoothly unlocked when paired while keeping Live Voice hard-blocked on local:true Spaces")
    @MainActor
    func pairedAccessIsSmoothAndLiveVoiceStaysBlockedOnLocalSpaces() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "pairing-bearer-token-123456",
            localUnlockSecret: nil,
            device: PairedDeviceSummary(
                id: "dev-iphone-1",
                label: "My iPhone",
                pairedAt: 1000,
                lastUsedAt: 1000,
                expiresAt: 9_999_999_999_000
            )
        )

        let transport = MockHTTPTransport()
        transport.handler = { req in
            let path = req.url?.path ?? ""
            if path == "/api/snapshot" {
                let snap = Self.makeSnapshot(lockMode: .off, requireBiometricStepUp: false)
                return (try JSONEncoder().encode(snap), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "LeanSecurityTests-\(UUID().uuidString)")!
        )
        #expect(!store.canAccessLocalSpaces)

        await store.bootstrap()
        #expect(store.isPaired)
        #expect(store.canAccessLocalSpaces)
        #expect(store.snapshot.spaces.first(where: { $0.spaceKey == "tax" })?.feed.first?.text == "Local tax notes")

        // Live Voice hard privacy invariant: genuinely local: true Space MUST NEVER support native CLI voice.
        let taxSpace = try #require(store.snapshot.spaces.first(where: { $0.spaceKey == "tax" }))
        let athenaSpace = try #require(store.snapshot.spaces.first(where: { $0.spaceKey == "athena" }))
        #expect(taxSpace.isPrivateLocal)
        #expect(!taxSpace.supportsNativeCliVoice)
        #expect(athenaSpace.supportsNativeCliVoice)

        await store.voice.start(space: taxSpace)
        #expect(!store.voice.isOpen)
        #expect(store.voice.errorMessage?.localizedCaseInsensitiveContains("disabled") == true)

        await store.snapshotStream.stop()
    }
}
