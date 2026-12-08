import Foundation
import Testing
@testable import DeskCore

@Suite("DeskLoopbackMode")
struct DeskLoopbackModeTests {
    @Test("DeskURLPolicy.isLoopbackHTTP strictly permits 127.0.0.1 and localhost HTTP only")
    func isLoopbackHTTPStrictCheck() throws {
        let ip = try DeskURLPolicy.validateBaseURL("http://127.0.0.1:8765/", allowLoopbackHTTP: true)
        let localhost = try DeskURLPolicy.validateBaseURL("http://localhost:8765", allowLoopbackHTTP: true)
        let httpsRemote = try DeskURLPolicy.validateBaseURL("https://desk.example.ts.net/")
        let httpsLoopback = try DeskURLPolicy.validateBaseURL("https://127.0.0.1:8765/", allowLoopbackHTTP: true)

        #expect(DeskURLPolicy.isLoopbackHTTP(ip))
        #expect(DeskURLPolicy.isLoopbackHTTP(localhost))
        #expect(!DeskURLPolicy.isLoopbackHTTP(httpsRemote))
        #expect(!DeskURLPolicy.isLoopbackHTTP(httpsLoopback))

        #expect(DeskURLPolicy.originHeaderValue(for: ip) == "http://127.0.0.1:8765")
        #expect(DeskURLPolicy.originHeaderValue(for: localhost) == "http://localhost:8765")
        #expect(DeskURLPolicy.originHeaderValue(for: httpsRemote) == "https://desk.example.ts.net")

        // Non-loopback HTTP MUST ALWAYS fail even with allowLoopbackHTTP: true
        #expect(throws: URLPolicyError.insecureSchemeRequiredHTTPS) {
            try DeskURLPolicy.validateBaseURL("http://desk.example.ts.net/", allowLoopbackHTTP: true)
        }
        #expect(throws: URLPolicyError.insecureSchemeRequiredHTTPS) {
            try DeskURLPolicy.validateBaseURL("http://192.168.1.50:8765/", allowLoopbackHTTP: true)
        }
        #expect(throws: URLPolicyError.insecureSchemeRequiredHTTPS) {
            try DeskURLPolicy.validateBaseURL("http://127.0.0.1.evil.test:8765/", allowLoopbackHTTP: true)
        }
    }

    @Test("DeskAPIClient attaches Origin on loopback HTTP, omits Bearer for sentinel token, and refuses sentinel on remote HTTPS")
    func loopbackClientHeadersAndRemoteSentinelRefusal() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        let localURL = URL(string: "http://127.0.0.1:8765/")!
        try await auth.savePairing(
            serverURL: localURL,
            bearerToken: DeskProtocolConstants.localLoopbackToken,
            localUnlockSecret: nil,
            device: nil
        )
        let api = DeskAPIClient(auth: auth, transport: MockHTTPTransport())

        let httpReq = try await api.makeRequest(method: "POST", path: "/api/prompt")
        #expect(httpReq.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:8765")
        #expect(httpReq.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(httpReq.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == nil)

        let wsReq = try await api.makeWebSocketRequest(path: "/api/ws")
        #expect(wsReq.url?.absoluteString == "ws://127.0.0.1:8765/api/ws")
        #expect(wsReq.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:8765")
        #expect(wsReq.value(forHTTPHeaderField: "Authorization") == nil)

        // Defense-in-depth: loopback sentinel token MUST be refused on remote HTTPS hosts
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: DeskProtocolConstants.localLoopbackToken,
            localUnlockSecret: nil,
            device: nil
        )
        await #expect(throws: DeskAPIError.notPaired) {
            _ = try await api.makeRequest(method: "GET", path: "/api/snapshot")
        }
        await #expect(throws: DeskAPIError.notPaired) {
            _ = try await api.makeWebSocketRequest(path: "/api/ws")
        }
    }

    @Test("DeskStore.connectLocalLoopback verifies portKind == .local, unlocks local UI, and still blocks Live Voice on local Spaces")
    @MainActor
    func connectLocalLoopbackVerifiesLocalPortAndBlocksVoiceOnLocalSpace() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        let transport = MockHTTPTransport()

        let localSpace = Space(
            spaceKey: "tax",
            workspaceId: "w-tax",
            number: 2,
            label: "TAX",
            isAthena: false,
            focused: false,
            status: .waiting,
            summary: "Private local Space",
            checklist: [],
            checklistSource: .live,
            ctxPct: 10,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: true,
            primaryPaneId: "w2:p1",
            panes: [Pane(paneId: "w2:p1", workspaceId: "w-tax", tabId: "t1", title: "Tax", agent: .agy, status: .waiting, local: true)],
            feed: [FeedItem(id: "f1", paneId: "w2:p1", role: .assistant, text: "Local draft", at: "now", local: true)],
            artifacts: [],
            updatedAt: 0
        )
        let localSnap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1,
            port: 8765,
            portKind: .local,
            herdrOnline: true,
            herdrError: nil,
            spaces: [localSpace],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )

        transport.handler = { req in
            if req.url?.path == "/api/health" {
                return (Data(#"{"ok":true,"service":"desk-v2","portKind":"local","port":8765,"herdrOnline":true,"spaces":1}"#.utf8), 200)
            }
            if req.url?.path == "/api/snapshot" {
                return (try JSONEncoder().encode(localSnap), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let defaultsSuite = UserDefaults(suiteName: "DeskLoopbackTests-\(UUID().uuidString)")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaultsSuite
        )

        // Refuses remote URL
        await #expect(throws: URLPolicyError.insecureSchemeRequiredHTTPS) {
            try await store.connectLocalLoopback(serverURLText: "https://desk.example.ts.net/")
        }

        // Refuses loopback URL pointing at a remote port (e.g. 127.0.0.1:8766 returning portKind == remote)
        let savedHandler = transport.handler
        transport.handler = { _ in
            (Data(#"{"ok":true,"service":"desk-v2","portKind":"remote","port":8766,"herdrOnline":true,"spaces":1}"#.utf8), 200)
        }
        await #expect(throws: AuthStateError.self) {
            try await store.connectLocalLoopback(serverURLText: "http://127.0.0.1:8766")
        }
        transport.handler = savedHandler

        // Succeeds on verified local port
        try await store.connectLocalLoopback(serverURLText: "http://127.0.0.1:8765", deviceLabel: "M4 Mac mini")
        #expect(store.isPaired)
        #expect(store.isLocalLoopbackSession)
        #expect(store.canAccessLocalSpaces)
        #expect(store.snapshot.spaces.first?.feed.count == 1)

        // Hard privacy rule: Live Voice STILL blocked on local: true Space even in local loopback mode
        await store.voice.start(space: store.currentSpace)
        #expect(!store.voice.isOpen)
        #expect(store.voice.status == .error)

        await store.snapshotStream.stop()
    }
}
