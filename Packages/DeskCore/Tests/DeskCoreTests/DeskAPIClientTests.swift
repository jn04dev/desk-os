import Foundation
import Testing
@testable import DeskCore

final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var recordedRequests: [URLRequest] = []
    var handler: (@Sendable (URLRequest) throws -> (Data, Int))?

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let currentHandler: (@Sendable (URLRequest) throws -> (Data, Int))? = lock.withLock {
            recordedRequests.append(request)
            return handler
        }

        let (body, status) = try currentHandler?(request) ?? (Data("{}".utf8), 200)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (body, response)
    }
}

private final class RedirectTestURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) static var requestedHosts: [String] = []

    static func reset() {
        lock.withLock {
            requestedHosts = []
        }
    }

    static func snapshotRequestedHosts() -> [String] {
        lock.withLock { requestedHosts }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let host = request.url?.host ?? ""
        Self.lock.withLock {
            Self.requestedHosts.append(host)
        }
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let redirectURL = URL(string: "https://evil.example/steal-token")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": redirectURL.absoluteString]
        )!
        var nextReq = URLRequest(url: redirectURL)
        nextReq.httpMethod = request.httpMethod
        client?.urlProtocol(self, wasRedirectedTo: nextReq, redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("DeskAPIClient")
struct DeskAPIClientTests {
    @Test("Attaches X-Desk-Local-Unlock to text/terminal only and NEVER to voice routes")
    func localUnlockHeaderAttachedToTextTerminalOnlyAndNeverToVoiceRoutes() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        let server = URL(string: "https://desk.example.ts.net/")!
        try await auth.savePairing(
            serverURL: server,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        await auth.setLocalUnlockSession(
            token: "ephemeral-unlock-token-abcdef123456",
            expiresAtEpochMs: (Date().timeIntervalSince1970 + 600) * 1000
        )

        let transport = MockHTTPTransport()
        let api = DeskAPIClient(auth: auth, transport: transport)

        let snapReq = try await api.makeRequest(method: "GET", path: "/api/snapshot")
        #expect(snapReq.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-secret-token-1234567890")
        #expect(snapReq.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == "ephemeral-unlock-token-abcdef123456")
        #expect(!snapReq.httpShouldHandleCookies)

        let termWsReq = try await api.makeWebSocketRequest(path: "/api/terminal/w1:p1/ws")
        #expect(termWsReq.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == "ephemeral-unlock-token-abcdef123456")

        // VOICE routes MUST NEVER carry X-Desk-Local-Unlock even when Face ID unlock is active
        let voicePostReq = try await api.makeRequest(method: "POST", path: "/api/voice", allowLocalUnlockHeader: true)
        #expect(voicePostReq.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-secret-token-1234567890")
        #expect(voicePostReq.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == nil)

        let voiceWsReq = try await api.makeWebSocketRequest(
            path: "/api/voicews",
            voiceTicket: "0123456789abcdef0123456789abcdef",
            allowLocalUnlockHeader: true
        )
        #expect(voiceWsReq.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == nil)
        #expect(
            voiceWsReq.value(forHTTPHeaderField: "Sec-WebSocket-Protocol")
                == "desk-voice-v1, desk-ticket-0123456789abcdef0123456789abcdef"
        )
    }

    @Test("409 conflict on closeSpace throws DeskAPIError.conflict")
    func closeSpace409ConflictThrowsConflictError() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (Data(#"{"ok":false,"refused":true,"error":"Has active working pane"}"#.utf8), 409)
        }
        let api = DeskAPIClient(auth: auth, transport: transport)

        await #expect(throws: DeskAPIError.conflict("Has active working pane")) {
            _ = try await api.closeSpace(spaceKey: "demo-web", force: false)
        }
    }

    @Test("respondPermission sends X-Desk-Local-Unlock when unlocked, omits when locked, and decodes key metadata")
    func respondPermissionSendsLocalUnlockHeaderAndDecodesMetadata() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"delivered":true,"paneId":"w9T:p1","sentKeys":["enter"],"mode":"tui_allow_once"}"#.utf8),
                200
            )
        }
        let api = DeskAPIClient(auth: auth, transport: transport)

        // 1) Locked: no X-Desk-Local-Unlock header
        let lockedRes = try await api.respondPermission(
            id: "perm-w3A:p1",
            paneId: "w3A:p1",
            responseText: "allow_once",
            requestId: "req-locked-1"
        )
        #expect(lockedRes.delivered)
        #expect(lockedRes.sentKeys == ["enter"])
        #expect(lockedRes.mode == "tui_allow_once")
        let req1 = try #require(transport.recordedRequests.first)
        #expect(req1.httpMethod == "POST")
        #expect(req1.url?.path == "/api/permissions/perm-w3A:p1/respond")
        #expect(req1.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-secret-token-1234567890")
        #expect(req1.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == nil)

        // 2) Unlocked: attaches X-Desk-Local-Unlock + confirmed:true payload
        await auth.setLocalUnlockSession(
            token: "ephemeral-unlock-token-abcdef123456",
            expiresAtEpochMs: (Date().timeIntervalSince1970 + 600) * 1000
        )
        let unlockedRes = try await api.respondPermission(
            id: "perm-w9T:p1",
            paneId: "w9T:p1",
            responseText: "allow_always",
            requestId: "req-unlocked-1"
        )
        #expect(unlockedRes.delivered)
        let req2 = try #require(transport.recordedRequests.last)
        #expect(req2.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == "ephemeral-unlock-token-abcdef123456")
        let bodyData = try #require(req2.httpBody)
        let bodyDict = try #require(
            try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
        )
        #expect(bodyDict["paneId"] as? String == "w9T:p1")
        #expect(bodyDict["responseText"] as? String == "allow_always")
        #expect(bodyDict["confirmed"] as? Bool == true)
        #expect(bodyDict["requestId"] as? String == "req-unlocked-1")
    }

    @Test("sendPrompt parses JSON error messages cleanly on 409 conflict and 500 server errors")
    func sendPromptParsesJSONErrorMessagesOn409And500() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        let api = DeskAPIClient(auth: auth, transport: transport)

        // 1) 409 permission-blocked prompt error surfaces exact server string
        let blockedMessage = "This Space is waiting on a permission approval. Approve or deny the prompt above first."
        transport.handler = { _ in
            (
                Data(#"{"delivered":false,"paneId":"w1:p1","blockedByPermission":true,"error":"\#(blockedMessage)"}"#.utf8),
                409
            )
        }
        do {
            _ = try await api.sendPrompt(paneId: "w1:p1", text: "status?")
            Issue.record("Expected 409 conflict error")
        } catch let err as DeskAPIError {
            #expect(err == .conflict(blockedMessage))
            #expect(err.localizedDescription == blockedMessage)
        }

        // 2) 500 JSON error string surfaces human-readable error directly (not raw "HTTP 500")
        transport.handler = { _ in
            (Data(#"{"delivered":false,"paneId":"w1:p1","error":"Herdr pane is currently busy"}"#.utf8), 500)
        }
        do {
            _ = try await api.sendPrompt(paneId: "w1:p1", text: "status?")
            Issue.record("Expected 500 httpError")
        } catch let err as DeskAPIError {
            #expect(err == .httpError(status: 500, message: "Herdr pane is currently busy"))
            #expect(err.localizedDescription == "Herdr pane is currently busy")
        }

        // 3) Non-string "error" field falls through safely to "message" instead of failing decode
        transport.handler = { _ in
            (Data(#"{"error":true,"message":"Pane timed out waiting for prompt"}"#.utf8), 504)
        }
        do {
            _ = try await api.sendPrompt(paneId: "w1:p1", text: "status?")
            Issue.record("Expected 504 httpError")
        } catch let err as DeskAPIError {
            #expect(err == .httpError(status: 504, message: "Pane timed out waiting for prompt"))
            #expect(err.localizedDescription == "Pane timed out waiting for prompt")
        }

        // 4) Empty 500 body falls back to status + localized description
        transport.handler = { _ in
            (Data(), 500)
        }
        do {
            _ = try await api.sendPrompt(paneId: "w1:p1", text: "status?")
            Issue.record("Expected empty-body 500 httpError")
        } catch let err as DeskAPIError {
            #expect(err.localizedDescription.contains("500"))
        }
    }

    @Test("Attaches X-Desk-Client, X-Desk-Version, and X-Desk-Build headers to HTTP and WebSocket voice requests")
    func attachesClientVersionAndBuildHeadersToHTTPAndWebSocketRequests() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        await auth.setLocalUnlockSession(
            token: "ephemeral-unlock-token-abcdef123456",
            expiresAtEpochMs: (Date().timeIntervalSince1970 + 600) * 1000
        )

        let transport = MockHTTPTransport()
        let iosClient = DeskAPIClient(
            auth: auth,
            transport: transport,
            clientMetadata: DeskClientMetadata(client: "ios", version: "1.0.6", build: "9")
        )

        let voiceHTTP = try await iosClient.makeRequest(method: "POST", path: "/api/voice", allowLocalUnlockHeader: false)
        #expect(voiceHTTP.value(forHTTPHeaderField: "X-Desk-Client") == "ios")
        #expect(voiceHTTP.value(forHTTPHeaderField: "X-Desk-Version") == "1.0.6")
        #expect(voiceHTTP.value(forHTTPHeaderField: "X-Desk-Build") == "9")
        #expect(voiceHTTP.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == nil)

        let voiceWS = try await iosClient.makeWebSocketRequest(
            path: "/api/voicews",
            voiceTicket: "0123456789abcdef0123456789abcdef",
            allowLocalUnlockHeader: false
        )
        #expect(voiceWS.value(forHTTPHeaderField: "X-Desk-Client") == "ios")
        #expect(voiceWS.value(forHTTPHeaderField: "X-Desk-Version") == "1.0.6")
        #expect(voiceWS.value(forHTTPHeaderField: "X-Desk-Build") == "9")
        #expect(voiceWS.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == nil)

        let macClient = DeskAPIClient(
            auth: auth,
            transport: transport,
            clientMetadata: DeskClientMetadata(client: "macos", version: "1.0.6\r\n", build: "  ")
        )
        let snapReq = try await macClient.makeRequest(method: "GET", path: "/api/snapshot")
        #expect(snapReq.value(forHTTPHeaderField: "X-Desk-Client") == "macos")
        #expect(snapReq.value(forHTTPHeaderField: "X-Desk-Version") == "1.0.6")
        #expect(snapReq.value(forHTTPHeaderField: "X-Desk-Build") == nil)
    }

    @Test("triggerRollover omits optional statePath, uses >= 90s timeout, and decodes replacement pane metadata")
    func triggerRolloverUsesLongTimeoutAndOptionalStatePath() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"dryRun":false,"workspaceId":"w-athena","newPaneId":"w-athena:p9","newTabId":"t9","oldTabAction":"closed"}"#.utf8),
                200
            )
        }
        let api = DeskAPIClient(auth: auth, transport: transport)

        let reqModel = RolloverRequest(
            workspaceId: "w-athena",
            paneId: "w-athena:p1",
            statePath: nil,
            label: nil,
            dryRun: false,
            requestId: "roll-req-1"
        )
        let res = try await api.triggerRollover(reqModel)
        #expect(res.ok)
        #expect(!res.dryRun)
        #expect(res.workspaceId == "w-athena")
        #expect(res.newPaneId == "w-athena:p9")
        #expect(res.newTabId == "t9")
        #expect(res.oldTabAction == "closed")

        let recorded = try #require(transport.recordedRequests.last)
        #expect(recorded.httpMethod == "POST")
        #expect(recorded.url?.path == "/api/rollover")
        #expect(recorded.timeoutInterval >= 90)
        let body = try #require(recorded.httpBody)
        let dict = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(dict["workspaceId"] as? String == "w-athena")
        #expect(dict["paneId"] as? String == "w-athena:p1")
        #expect(dict["confirmed"] as? Bool == true)
        #expect(dict["dryRun"] as? Bool == false)
        #expect(dict["requestId"] as? String == "roll-req-1")
        #expect(dict["statePath"] == nil)
    }

    @Test("resolveFilePreview decodes FilePreviewResponse, handles 403 locked:true cleanly, and builds authenticated view requests")
    func resolveFilePreviewAndLockedHandling() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        let transport = MockHTTPTransport()
        let api = DeskAPIClient(auth: auth, transport: transport)

        // 1) Locked remote response (403 with locked: true) returns structured response instead of throwing
        transport.handler = { _ in
            (
                Data(#"{"ok":false,"locked":true,"error":"Unlock private local access to view Mac Mini files remotely."}"#.utf8),
                403
            )
        }
        let lockedRes = try await api.resolveFilePreview(path: "/Users/demo/scratch/review.html")
        #expect(!lockedRes.ok)
        #expect(lockedRes.locked == true)
        #expect(lockedRes.error?.contains("Unlock") == true)

        // 2) Unlocked resolve returns token + viewUrl + kind
        await auth.setLocalUnlockSession(
            token: "ephemeral-unlock-token-abcdef123456",
            expiresAtEpochMs: (Date().timeIntervalSince1970 + 600) * 1000
        )
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"token":"tok99","kind":"html","title":"review.html","path":"/Users/demo/scratch/review.html","mimeType":"text/html","sizeBytes":2048,"viewUrl":"/api/files/view/tok99/review.html"}"#.utf8),
                200
            )
        }
        let okRes = try await api.resolveFilePreview(path: "/Users/demo/scratch/review.html")
        #expect(okRes.ok)
        #expect(okRes.kind == .html)
        #expect(okRes.token == "tok99")
        #expect(okRes.viewUrl == "/api/files/view/tok99/review.html")
        let lastReq = try #require(transport.recordedRequests.last)
        #expect(lastReq.httpMethod == "POST")
        #expect(lastReq.url?.path == "/api/files/resolve")
        #expect(lastReq.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == "ephemeral-unlock-token-abcdef123456")

        // 3) makeFileViewURLRequest validates path prefix and attaches auth + unlock headers
        let viewReq = try await api.makeFileViewURLRequest(viewUrl: "/api/files/view/tok99/review.html", fragment: "section-2")
        #expect(viewReq.url?.absoluteString == "https://desk.example.ts.net/api/files/view/tok99/review.html#section-2")
        #expect(viewReq.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-secret-token-1234567890")
        #expect(viewReq.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == "ephemeral-unlock-token-abcdef123456")

        // 4) Rejects off-path viewUrl injection
        do {
            _ = try await api.makeFileViewURLRequest(viewUrl: "/api/snapshot")
            Issue.record("Expected forbidden error for non-preview path")
        } catch let err as DeskAPIError {
            #expect(err == .forbidden("Invalid file preview path."))
        }
    }

    @Test("DeskStore Review Queue supports quick-add, optimistic toggle/delete rollback, locked-remote handling, and link preview")
    @MainActor
    func reviewQueueCRUDAndOptimisticRollback() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        let transport = MockHTTPTransport()
        let api = DeskAPIClient(auth: auth, transport: transport)
        let defaults = UserDefaults(suiteName: "desk.test.rq.\(UUID().uuidString)")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults
        )

        // 0) Bare GET /api/review-queue summary (matching desk-v2 wire shape without top-level "ok") decodes cleanly
        transport.handler = { req in
            if req.httpMethod == "GET" && req.url?.path == "/api/review-queue" {
                let body = """
                {
                  "openCount": 1,
                  "highPriorityCount": 1,
                  "items": [
                    {
                      "id": "rq-wire",
                      "title": "Check live server",
                      "kind": "review",
                      "source": "auto_artifact",
                      "status": "open",
                      "priority": "high",
                      "updatedAt": "2026-11-30T21:00:00Z",
                      "local": false
                    }
                  ]
                }
                """
                return (Data(body.utf8), 200)
            }
            return (Data(), 404)
        }
        let fetched = try await api.fetchReviewQueue()
        #expect(fetched.ok)
        #expect(fetched.resolvedSummary?.openCount == 1)
        #expect(fetched.resolvedSummary?.items.map(\.id) == ["rq-wire"])

        let initialSnapshotJSON = """
        {
          "schemaVersion": "desk-v2-1",
          "generatedAt": 1000,
          "port": 8766,
          "portKind": "remote",
          "herdrOnline": true,
          "herdrError": null,
          "spaces": [],
          "decisions": [],
          "permissions": [],
          "rolloverCandidates": [],
          "voice": {
            "engine": "standby",
            "label": "Standby",
            "ready": false,
            "isCloud": false,
            "audioOut": "none",
            "hint": ""
          },
          "telemetry": {
            "updatedAt": 1000,
            "machines": [],
            "gcpBurst": { "configured": false, "running": 0, "stopped": 0, "hourlyUsd": 0, "mtdUsd": 0, "capUsd": 0, "error": null, "ageS": null },
            "quotas": [],
            "licences": [],
            "tokenDays": [],
            "weeklyTotalTokens": 0,
            "ledgerReason": null
          },
          "reviewQueue": {
            "openCount": 1,
            "highPriorityCount": 1,
            "items": [
              {
                "id": "rq-1",
                "title": "Check 1.1.7 brief",
                "kind": "review",
                "source": "auto_artifact",
                "status": "open",
                "priority": "high",
                "spaceId": "desk-ios",
                "spaceLabel": "DESK IOS",
                "updatedAt": "2026-11-30T20:00:00Z",
                "local": false
              }
            ]
          }
        }
        """
        transport.handler = { req in
            if req.url?.path == "/api/snapshot" {
                return (Data(initialSnapshotJSON.utf8), 200)
            }
            return (Data(), 404)
        }
        await store.bootstrap()
        #expect(store.openReviewQueueItems.map(\.id) == ["rq-1"])

        // 1a) Non-locked 403 ("Device blocked") does NOT trigger reviewQueueNeedsUnlock
        transport.handler = { _ in
            (Data(#"{"ok":false,"error":"Device blocked by server policy"}"#.utf8), 403)
        }
        let blockedAdd = await store.createReviewTask(title: "Blocked task", priority: .normal)
        #expect(!blockedAdd)
        #expect(!store.reviewQueueNeedsUnlock)
        #expect(store.openReviewQueueItems.map(\.id) == ["rq-1"])

        // 1b) Locked 403 on quick-add rolls back optimistic item and sets reviewQueueNeedsUnlock
        transport.handler = { _ in
            (Data(#"{"ok":false,"locked":true,"error":"Unlock remote local access to edit Queue."}"#.utf8), 403)
        }
        let lockedAdd = await store.createReviewTask(title: "Buy coffee", priority: .normal)
        #expect(!lockedAdd)
        #expect(store.reviewQueueNeedsUnlock)
        #expect(store.openReviewQueueItems.map(\.id) == ["rq-1"])

        // 2) Successful quick-add (even without top-level "ok") reconciles server item & filters leaked linkPath items while locked
        transport.handler = { req in
            if req.httpMethod == "POST" && req.url?.path == "/api/review-queue" {
                let body = """
                {
                  "queue": {
                    "openCount": 3,
                    "highPriorityCount": 2,
                    "items": [
                      {
                        "id": "rq-1",
                        "title": "Check 1.1.7 brief",
                        "kind": "review",
                        "source": "auto_artifact",
                        "status": "open",
                        "priority": "high",
                        "spaceId": "desk-ios",
                        "spaceLabel": "DESK IOS",
                        "updatedAt": "2026-11-30T20:00:00Z",
                        "local": false
                      },
                      {
                        "id": "rq-2",
                        "title": "Review Q4 numbers",
                        "kind": "task",
                        "source": "manual",
                        "status": "open",
                        "priority": "high",
                        "updatedAt": "2026-11-30T21:00:00Z",
                        "local": false
                      },
                      {
                        "id": "rq-leaked-link",
                        "title": "Local file path item",
                        "kind": "review",
                        "source": "auto_artifact",
                        "status": "open",
                        "priority": "normal",
                        "linkPath": "/Users/demo/scratch/secret.html",
                        "updatedAt": "2026-11-30T21:01:00Z",
                        "local": false
                      }
                    ]
                  }
                }
                """
                return (Data(body.utf8), 201)
            }
            // Refresh snapshot call returns 500 so reconciled state stays observable
            return (Data(), 500)
        }
        let added = await store.createReviewTask(title: "Review Q4 numbers", priority: .high)
        #expect(added)
        #expect(!store.reviewQueueNeedsUnlock)
        #expect(store.openReviewQueueItems.map(\.id).contains("rq-2"))
        #expect(store.openReviewQueueItems.map(\.id).contains("rq-leaked-link"))
        #expect(store.reviewQueueOpenCount == 3)

        // 3) Toggle status failure rolls back cleanly to .open
        transport.handler = { _ in
            (Data(#"{"ok":false,"error":"Database busy"}"#.utf8), 500)
        }
        let failedToggle = await store.setReviewItemStatus(id: "rq-1", status: .done)
        #expect(!failedToggle)
        #expect(store.openReviewQueueItems.contains(where: { $0.id == "rq-1" && $0.status == .open }))

        // 4) Successful toggle moves rq-1 to completedReviewQueueItems
        transport.handler = { req in
            if req.httpMethod == "PATCH" && req.url?.path == "/api/review-queue/rq-1" {
                return (Data(#"{"ok":true}"#.utf8), 200)
            }
            return (Data(), 500)
        }
        let toggled = await store.setReviewItemStatus(id: "rq-1", status: .done)
        #expect(toggled)
        #expect(store.completedReviewQueueItems.map(\.id) == ["rq-1"])
        #expect(store.reviewQueueOpenCount == 2)

        // 5) Delete failure rolls back; delete success removes item
        transport.handler = { _ in (Data(), 500) }
        let failedDelete = await store.deleteReviewItem(id: "rq-2")
        #expect(!failedDelete)
        #expect(store.openReviewQueueItems.map(\.id) == ["rq-2", "rq-leaked-link"])

        transport.handler = { req in
            if req.httpMethod == "DELETE" && req.url?.path == "/api/review-queue/rq-2" {
                return (Data(#"{"ok":true,"deleted":true}"#.utf8), 200)
            }
            return (Data(), 500)
        }
        let deleted = await store.deleteReviewItem(id: "rq-2")
        #expect(deleted)
        #expect(store.openReviewQueueItems.map(\.id) == ["rq-leaked-link"])

        // 6) openReviewQueueLink opens in-app file preview sheet cleanly
        #expect(store.openReviewQueueLink("/Users/demo/scratch/review.html"))
        #expect(store.activeFilePreviewRequest?.path == "/Users/demo/scratch/review.html")
    }

    @Test("URLSessionHTTPTransport attaches redirect-refusal delegate and never follows 302 off-origin")
    func mainAPISessionRefusesHTTPRedirects() async throws {
        RedirectTestURLProtocol.reset()
        let transport = URLSessionHTTPTransport(
            timeoutInterval: 10,
            protocolClasses: [RedirectTestURLProtocol.self]
        )
        #expect(transport.session.delegate != nil)

        var req = URLRequest(url: URL(string: "https://desk.example.ts.net/api/snapshot")!)
        req.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")

        await #expect(throws: DeskAPIError.forbidden("HTTP redirects are not permitted.")) {
            _ = try await transport.data(for: req)
        }
        #expect(RedirectTestURLProtocol.snapshotRequestedHosts() == ["desk.example.ts.net"])
    }
}
