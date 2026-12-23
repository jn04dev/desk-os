import Foundation
import Testing
@testable import DeskCore

private final class RoadmapMockHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var recordedRequests: [URLRequest] = []
    var handler: (@Sendable (URLRequest) throws -> (Data, Int, [String: String]))?

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let currentHandler: (@Sendable (URLRequest) throws -> (Data, Int, [String: String]))? = lock.withLock {
            recordedRequests.append(request)
            return handler
        }
        let (body, status, headers) = try currentHandler?(request)
            ?? (Data("{}".utf8), 200, ["Content-Type": "application/json"])
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        )!
        return (body, response)
    }
}

private final class RoadmapStubAudioEngine: AudioDuplexEngine, @unchecked Sendable {
    func start(
        inputSampleRate: Int,
        onMicPCM16: @escaping @Sendable (Data, Float) -> Void,
        onInterruptionChanged: @escaping @Sendable (Bool) -> Void
    ) async throws {}
    func setMuted(_ muted: Bool) {}
    func enqueuePlayback(pcm16: Data, sampleRate: Int) {}
    func flushPlaybackForBargeIn() {}
    func stop() {}
}

@Suite("LinearRoadmap")
struct LinearRoadmapTests {
    private static let sampleContractJSON = """
    {
      "version": 1,
      "available": true,
      "updatedAt": 1796190000000,
      "error": null,
      "viewer": { "id": "u-alex", "name": "Alex Rivera" },
      "defaultTeamKey": "PER",
      "teams": [
        { "id": "t-per", "key": "PER", "name": "Personal", "isPersonal": true },
        { "id": "t-ops", "key": "OPS", "name": "Operations", "isPersonal": false }
      ],
      "projects": [
        {
          "id": "p-desk",
          "name": "Desk Linear Gantt",
          "description": "Read-only roadmap view in Desk macOS and iOS.",
          "url": "https://linear.app/demo/project/desk-linear-gantt",
          "state": "started",
          "progress": 0.45,
          "color": "#5E6AD2",
          "startDate": "2026-12-01",
          "targetDate": "2026-12-18",
          "teamIds": ["t-per"],
          "teamKeys": ["PER"],
          "leadId": "u-alex",
          "leadName": "Alex Rivera",
          "isMine": true,
          "milestones": [
            {
              "id": "m-2",
              "name": "Phase 2 Release",
              "description": null,
              "targetDate": "2026-12-18",
              "sortOrder": 2
            },
            {
              "id": "m-1",
              "name": "Phase 1 Core",
              "description": "DeskCore models and tests",
              "targetDate": "2026-12-10",
              "sortOrder": 1
            }
          ],
          "issues": [
            {
              "id": "i-1",
              "identifier": "PER-12",
              "title": "Build DeskCore models",
              "url": "https://linear.app/demo/issue/PER-12",
              "teamKey": "PER",
              "stateName": "In Progress",
              "stateType": "started",
              "priority": 2,
              "priorityLabel": "High",
              "assigneeId": "u-alex",
              "assigneeName": "Alex Rivera",
              "isMine": true,
              "milestoneId": "m-1",
              "parentId": null,
              "createdAt": "2026-12-01T10:00:00.000Z",
              "startedAt": "2026-12-01T12:00:00.000Z",
              "completedAt": null,
              "dueDate": "2026-12-08",
              "cycleStartsAt": null,
              "cycleEndsAt": null,
              "blockedByIds": []
            },
            {
              "id": "i-2",
              "identifier": "PER-13",
              "title": "Unassigned milestone task",
              "url": "https://linear.app/demo/issue/PER-13",
              "teamKey": "PER",
              "stateName": "Todo",
              "stateType": "unstarted",
              "priority": 3,
              "priorityLabel": "Medium",
              "assigneeId": null,
              "assigneeName": null,
              "isMine": true,
              "milestoneId": null,
              "parentId": null,
              "createdAt": "2026-12-01T10:00:00.000Z",
              "startedAt": null,
              "completedAt": null,
              "dueDate": "2026-12-12",
              "cycleStartsAt": null,
              "cycleEndsAt": null,
              "blockedByIds": ["i-1"]
            }
          ]
        },
        {
          "id": "p-ops-inferred",
          "name": "Operations Portal Refresh",
          "description": null,
          "url": "https://linear.app/ops/project/booking",
          "state": "planned",
          "progress": 0.1,
          "color": "#38C172",
          "startDate": null,
          "targetDate": null,
          "teamIds": ["t-ops"],
          "teamKeys": ["OPS"],
          "leadId": "u-other",
          "leadName": "Someone Else",
          "isMine": false,
          "milestones": [
            {
              "id": "m-flo-1",
              "name": "Design Freeze",
              "description": null,
              "targetDate": "2026-12-22",
              "sortOrder": 1
            }
          ],
          "issues": [
            {
              "id": "i-flo-1",
              "identifier": "OPS-99",
              "title": "Review UX",
              "url": "https://linear.app/ops/issue/OPS-99",
              "teamKey": "OPS",
              "stateName": "Todo",
              "stateType": "unstarted",
              "priority": 1,
              "priorityLabel": "Urgent",
              "assigneeId": "u-alex",
              "assigneeName": "Alex Rivera",
              "isMine": true,
              "milestoneId": "m-flo-1",
              "parentId": null,
              "createdAt": "2026-12-01T08:00:00.000Z",
              "startedAt": null,
              "completedAt": null,
              "dueDate": "2026-12-15",
              "cycleStartsAt": null,
              "cycleEndsAt": null,
              "blockedByIds": []
            },
            {
              "id": "i-flo-2",
              "identifier": "OPS-100",
              "title": "Other teammate task",
              "url": "https://linear.app/ops/issue/OPS-100",
              "teamKey": "OPS",
              "stateName": "Todo",
              "stateType": "unstarted",
              "priority": 3,
              "priorityLabel": "Medium",
              "assigneeId": "u-other",
              "assigneeName": "Someone Else",
              "isMine": false,
              "milestoneId": "m-flo-1",
              "parentId": null,
              "createdAt": "2026-12-01T08:00:00.000Z",
              "startedAt": null,
              "completedAt": null,
              "dueDate": "2026-12-20",
              "cycleStartsAt": null,
              "cycleEndsAt": null,
              "blockedByIds": []
            }
          ]
        },
        {
          "id": "p-done",
          "name": "Completed Archive Project",
          "description": null,
          "url": "https://linear.app/demo/project/done",
          "state": "completed",
          "progress": 1.0,
          "color": null,
          "startDate": "2026-11-01",
          "targetDate": "2026-11-20",
          "teamIds": ["t-per"],
          "teamKeys": ["PER"],
          "leadId": "u-alex",
          "leadName": "Alex Rivera",
          "isMine": true,
          "milestones": [],
          "issues": []
        },
        {
          "id": "p-unscheduled",
          "name": "Undated Backlog Idea",
          "description": null,
          "url": null,
          "state": "backlog",
          "progress": 0.0,
          "color": null,
          "startDate": null,
          "targetDate": null,
          "teamIds": ["t-ops"],
          "teamKeys": ["OPS"],
          "leadId": null,
          "leadName": null,
          "isMine": false,
          "milestones": [],
          "issues": []
        }
      ]
    }
    """

    @Test("Decodes frozen LinearRoadmapSnapshot JSON contract completely")
    func decodesFrozenJSONContract() throws {
        let data = Data(Self.sampleContractJSON.utf8)
        let snap = try JSONDecoder().decode(LinearRoadmapSnapshot.self, from: data)

        #expect(snap.version == 1)
        #expect(snap.available == true)
        #expect(snap.isUnsupportedServer == false)
        #expect(snap.viewer?.name == "Alex Rivera")
        #expect(snap.defaultTeamKey == "PER")
        #expect(snap.teams.count == 2)
        #expect(snap.teams[0].isPersonal == true)
        #expect(snap.projects.count == 4)

        let desk = snap.projects[0]
        #expect(desk.name == "Desk Linear Gantt")
        #expect(desk.stateCategory == .started)
        #expect(desk.progress == 0.45)
        #expect(desk.color == "#5E6AD2")
        #expect(desk.milestones.count == 2)
        #expect(desk.issues.count == 2)
        #expect(desk.issues[1].blockedByIds == ["i-1"])
    }

    @Test("Filters by My Work, All Linear, Team, and Status accurately")
    func filtersScopeAndStatus() throws {
        let snap = try JSONDecoder().decode(LinearRoadmapSnapshot.self, from: Data(Self.sampleContractJSON.utf8))
        let today = LinearRoadmapFormatter.parseDate("2026-12-02")!

        // Default: My Work + Active -> p-desk (owned) + p-ops-inferred (has assigned issue OPS-99); excludes p-done (completed) & p-unscheduled (not mine)
        let myActive = LinearRoadmapFormatter.filterProjects(from: snap, scope: .myWork, status: .active, today: today)
        #expect(myActive.map(\.id) == ["p-desk", "p-ops-inferred"])
        // Under My Work, p-ops-inferred is not owned by the viewer, so only OPS-99 (isMine) is kept
        #expect(myActive[1].visibleIssues.map(\.identifier) == ["OPS-99"])
        // Milestones are sorted by sortOrder ascending (Phase 1 Core before Phase 2 Release)
        let milestones = LinearRoadmapFormatter.sortMilestones(myActive[0].project.milestones)
        #expect(milestones.map(\.name) == ["Phase 1 Core", "Phase 2 Release"])

        // Completed + My Work -> p-done only
        let myCompleted = LinearRoadmapFormatter.filterProjects(from: snap, scope: .myWork, status: .completed, today: today)
        #expect(myCompleted.map(\.id) == ["p-done"])

        // All Linear + All -> all 4 projects, scheduled chronologically then unscheduled last
        let allProjects = LinearRoadmapFormatter.filterProjects(from: snap, scope: .allLinear, status: .all, today: today)
        #expect(allProjects.map(\.id) == ["p-done", "p-desk", "p-ops-inferred", "p-unscheduled"])

        // Team filter OPS + Active -> p-ops-inferred + p-unscheduled
        let floActive = LinearRoadmapFormatter.filterProjects(from: snap, scope: .team("OPS"), status: .active, today: today)
        #expect(floActive.map(\.id) == ["p-ops-inferred", "p-unscheduled"])
        #expect(floActive[0].visibleIssues.count == 2)
    }

    @Test("Computes explicit, inferred, and unscheduled project & issue spans")
    func spanResolutionExplicitInferredAndUnscheduled() throws {
        let snap = try JSONDecoder().decode(LinearRoadmapSnapshot.self, from: Data(Self.sampleContractJSON.utf8))
        let today = LinearRoadmapFormatter.parseDate("2026-12-02")!

        // Explicit start + target
        let deskSpan = LinearRoadmapFormatter.projectSpan(for: snap.projects[0], today: today)
        #expect(deskSpan?.isInferred == false)
        #expect(deskSpan?.start == LinearRoadmapFormatter.parseDate("2026-12-01"))
        #expect(deskSpan?.end == LinearRoadmapFormatter.parseDate("2026-12-18"))

        // Inferred from milestone (Dec 22) + issue dueDate (Dec 15)
        let floSpan = LinearRoadmapFormatter.projectSpan(for: snap.projects[1], today: today)
        #expect(floSpan?.isInferred == true)
        #expect(floSpan?.start == LinearRoadmapFormatter.parseDate("2026-12-15"))
        #expect(floSpan?.end == LinearRoadmapFormatter.parseDate("2026-12-22"))

        // Unscheduled project -> nil
        let unscheduledSpan = LinearRoadmapFormatter.projectSpan(for: snap.projects[3], today: today)
        #expect(unscheduledSpan == nil)

        // Issue with startedAt + dueDate -> explicit range
        let startedIssueSpan = LinearRoadmapFormatter.issueSpan(for: snap.projects[0].issues[0], today: today)
        #expect(startedIssueSpan?.isInferred == false)
        #expect(startedIssueSpan?.isPoint == false)
        #expect(startedIssueSpan?.start == LinearRoadmapFormatter.parseDate("2026-12-01"))
        #expect(startedIssueSpan?.end == LinearRoadmapFormatter.parseDate("2026-12-08"))

        // Issue with dueDate only -> point pin
        let dueOnlySpan = LinearRoadmapFormatter.issueSpan(for: snap.projects[0].issues[1], today: today)
        #expect(dueOnlySpan?.isPoint == true)
        #expect(dueOnlySpan?.start == LinearRoadmapFormatter.parseDate("2026-12-12"))
    }

    @Test("Hex color parsing and safe Linear URL validation reject unsafe and non-Linear hosts")
    func colorAndURLSafety() {
        let parsed = LinearRoadmapFormatter.parseHexColor("#5E6AD2")
        #expect(parsed != nil)
        #expect(abs((parsed?.red ?? 0) - (94.0 / 255.0)) < 0.001)
        #expect(LinearRoadmapFormatter.parseHexColor("not-a-color") == nil)

        #expect(LinearRoadmapFormatter.safeExternalLinearURL("https://linear.app/demo/issue/PER-12") != nil)
        #expect(LinearRoadmapFormatter.safeExternalLinearURL("https://app.linear.app/demo/issue/PER-12") != nil)
        #expect(LinearRoadmapFormatter.safeExternalLinearURL("https://evil.example.com/demo/issue/PER-12") == nil)
        #expect(LinearRoadmapFormatter.safeExternalLinearURL("https://linear.app.evil.com/phish") == nil)
        #expect(LinearRoadmapFormatter.safeExternalLinearURL("javascript:alert(1)") == nil)
        #expect(LinearRoadmapFormatter.safeExternalLinearURL("file:///etc/passwd") == nil)
        #expect(LinearRoadmapFormatter.safeExternalLinearURL("http://linear.app/insecure") == nil)
    }

    @Test("Resolves issue blockers from snapshot and flags cycle-derived spans as inferred")
    func blockersAndCycleInference() throws {
        let snap = try JSONDecoder().decode(LinearRoadmapSnapshot.self, from: Data(Self.sampleContractJSON.utf8))
        let blockedIssue = snap.projects[0].issues[1]
        let blockers = LinearRoadmapFormatter.resolveBlockers(for: blockedIssue, in: snap)
        #expect(blockers.map(\.identifier) == ["PER-12"])

        let today = LinearRoadmapFormatter.parseDate("2026-12-02")!
        let cycleIssue = LinearIssue(
            id: "i-cyc",
            identifier: "PER-20",
            title: "Cycle-only issue",
            cycleStartsAt: "2026-12-01",
            cycleEndsAt: "2026-12-14"
        )
        let cycleSpan = LinearRoadmapFormatter.issueSpan(for: cycleIssue, today: today)
        #expect(cycleSpan?.isInferred == true)
        #expect(cycleSpan?.start == LinearRoadmapFormatter.parseDate("2026-12-01"))
        #expect(cycleSpan?.end == LinearRoadmapFormatter.parseDate("2026-12-14"))
    }

    @Test("DeskAPIClient handles 200 JSON, 404 older server, and HTML SPA fallback gracefully without X-Desk-Local-Unlock")
    func apiClientRoadmapHandling() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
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

        let transport = RoadmapMockHTTPTransport()
        let api = DeskAPIClient(auth: auth, transport: transport)

        // 1. Valid JSON response, and X-Desk-Local-Unlock is NEVER attached
        transport.handler = { _ in
            (Data(Self.sampleContractJSON.utf8), 200, ["Content-Type": "application/json"])
        }
        let fetched = try await api.fetchLinearRoadmap()
        #expect(fetched.available == true)
        #expect(fetched.projects.count == 4)
        #expect(transport.recordedRequests.last?.httpMethod == "GET")
        #expect(transport.recordedRequests.last?.value(forHTTPHeaderField: "X-Desk-Local-Unlock") == nil)

        // 2. HTTP 404 -> graceful unsupportedServer snapshot
        transport.handler = { _ in
            (Data(#"{"error":"Not found"}"#.utf8), 404, ["Content-Type": "application/json"])
        }
        let notFoundSnap = try await api.fetchLinearRoadmap()
        #expect(notFoundSnap.isUnsupportedServer == true)
        #expect(notFoundSnap.available == false)

        // 3. Older desk-v2 SPA HTML fallback (HTTP 200 text/html) -> graceful unsupportedServer snapshot
        transport.handler = { _ in
            (Data("<!doctype html><html><body>Desk v2</body></html>".utf8), 200, ["Content-Type": "text/html; charset=utf-8"])
        }
        let htmlFallbackSnap = try await api.refreshLinearRoadmap()
        #expect(htmlFallbackSnap.isUnsupportedServer == true)
        #expect(transport.recordedRequests.last?.httpMethod == "POST")
        #expect(transport.recordedRequests.last?.url?.path == "/api/linear/refresh")

        // 4. HTTP 502 HTML gateway error -> throws real httpError (NOT misreported as unsupportedServer)
        transport.handler = { _ in
            (Data("<!doctype html><html><body>502 Bad Gateway</body></html>".utf8), 502, ["Content-Type": "text/html"])
        }
        await #expect(throws: DeskAPIError.httpError(status: 502, message: "bad gateway")) {
            _ = try await api.fetchLinearRoadmap()
        }
    }

    @Test("DeskStore caches roadmap on load, refreshes via POST, and clears on unpair")
    @MainActor
    func storeRoadmapLifecycle() async throws {
        let suiteName = "desk.test.roadmap.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        let transport = RoadmapMockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/health" {
                return (
                    Data(#"{"ok":true,"service":"desk-v2","portKind":"local","port":8765,"herdrOnline":true,"spaces":0}"#.utf8),
                    200,
                    ["Content-Type": "application/json"]
                )
            }
            if req.url?.path == "/api/snapshot" {
                return (try JSONEncoder().encode(DeskSnapshot.empty), 200, ["Content-Type": "application/json"])
            }
            return (Data(Self.sampleContractJSON.utf8), 200, ["Content-Type": "application/json"])
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: RoadmapStubAudioEngine(),
            defaults: defaults
        )
        try await store.connectLocalLoopback()

        // First load fetches GET /api/linear/roadmap
        await store.loadLinearRoadmap()
        #expect(store.linearRoadmap?.available == true)
        #expect(store.linearRoadmap?.projects.count == 4)
        let countAfterFirstLoad = transport.recordedRequests.filter { $0.url?.path == "/api/linear/roadmap" }.count
        #expect(countAfterFirstLoad == 1)

        // Second non-forced load uses cache
        await store.loadLinearRoadmap()
        let countAfterCachedLoad = transport.recordedRequests.filter { $0.url?.path == "/api/linear/roadmap" }.count
        #expect(countAfterCachedLoad == 1)

        // Refresh triggers POST /api/linear/refresh
        await store.refreshLinearRoadmap()
        let refreshCount = transport.recordedRequests.filter { $0.url?.path == "/api/linear/refresh" }.count
        #expect(refreshCount == 1)

        // Unpair clears roadmap state
        await store.unpair()
        #expect(store.linearRoadmap == nil)
    }
}
