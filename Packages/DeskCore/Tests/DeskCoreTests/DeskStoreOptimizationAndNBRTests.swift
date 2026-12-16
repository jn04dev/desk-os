import Foundation
import Observation
import os
import Testing
@testable import DeskCore

@Suite("DeskStore Per-Space Feed Diffing & Wire-Byte Cleanup (NBR)")
@MainActor
struct DeskStoreOptimizationAndNBRTests {
    private func makePane(id: String, workspaceId: String, status: PaneStatus = .idle, updatedAt: Double = 100) -> Pane {
        Pane(
            paneId: id,
            workspaceId: workspaceId,
            tabId: "t1",
            title: "Lead",
            agent: .agy,
            status: status,
            role: .coordinator,
            cwd: "/tmp/work",
            model: "gemini-4",
            effort: "high",
            ctxPct: 24,
            local: false,
            focused: true,
            updatedAt: updatedAt
        )
    }

    private func makeSpace(
        key: String,
        number: Int,
        label: String,
        status: PaneStatus = .idle,
        feed: [FeedItem] = [],
        updatedAt: Double = 100,
        paneUpdatedAt: Double = 100
    ) -> Space {
        let paneId = "w\(number):p1"
        return Space(
            spaceKey: key,
            workspaceId: "w\(number)",
            number: number,
            label: label,
            isAthena: key == "athena",
            focused: number == 0,
            status: status,
            summary: "Summary for \(label)",
            checklist: [],
            checklistSource: .live,
            ctxPct: 24,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: false,
            primaryPaneId: paneId,
            panes: [makePane(id: paneId, workspaceId: "w\(number)", status: status, updatedAt: paneUpdatedAt)],
            feed: feed,
            artifacts: [],
            updatedAt: updatedAt
        )
    }

    private func makeSnapshot(
        generatedAt: Double,
        spaces: [Space],
        decisions: [DecisionCard] = [],
        reviewQueue: ReviewQueueSummary? = nil,
        uptimeS: Double = 100,
        rssMb: Double = 128,
        refreshMs: Double = 12,
        machineAgeS: Double = 5
    ) -> DeskSnapshot {
        let telemetry = FleetTelemetry(
            updatedAt: generatedAt,
            machines: [
                MachineTelemetry(
                    label: "host-a",
                    isLocal: true,
                    reachable: true,
                    health: .ok,
                    mode: .day,
                    memFreeGb: 10,
                    diskFreeGb: 150,
                    floorGb: 4,
                    load1m: 1.2,
                    cpus: 10,
                    jobs: 0,
                    suites: 0,
                    containers: 0,
                    agents: nil,
                    runningWork: [],
                    error: nil,
                    ageS: machineAgeS
                ),
            ],
            gcpBurst: GcpBurstTelemetry(
                configured: false,
                running: 0,
                stopped: 0,
                hourlyUsd: 0,
                mtdUsd: 0,
                capUsd: 0,
                error: nil,
                ageS: machineAgeS
            ),
            quotas: [],
            licences: [],
            tokenDays: [],
            weeklyTotalTokens: 0,
            ledgerReason: nil,
            techStats: TechStatsTelemetry(
                serverUptimeS: uptimeS,
                serverGitSha: "abc1234",
                nodeVersion: "v22.0.0",
                serverRssMb: rssMb,
                localWsClients: 1,
                remoteWsClients: 0,
                pairedDeviceCount: 1,
                snapshotRefreshMs: refreshMs,
                spacesTotal: spaces.count,
                panesByAgent: ["agy": spaces.count],
                panesByStatus: ["idle": spaces.count],
                herdrOnline: true,
                voiceEngine: "native_cli",
                activeVoiceSessions: 0
            )
        )
        return DeskSnapshot(
            schemaVersion: "desk-v2-2",
            generatedAt: generatedAt,
            port: 8765,
            portKind: .local,
            herdrOnline: true,
            herdrError: nil,
            spaces: spaces,
            decisions: decisions,
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: telemetry,
            reviewQueue: reviewQueue
        )
    }

    private func encodeWsSnapshot(_ snap: DeskSnapshot) throws -> WebSocketIncomingMessage {
        struct Envelope: Encodable {
            let type = "snapshot"
            let snapshot: DeskSnapshot
        }
        let data = try JSONEncoder().encode(Envelope(snapshot: snap))
        return .text(String(decoding: data, as: UTF8.self))
    }

    private func makePairedAuth() async throws -> DeskAuthManager {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-nbr-test",
            localUnlockSecret: nil,
            device: PairedDeviceSummary(
                id: "dev-1",
                label: "Test Mac",
                pairedAt: 1000,
                lastUsedAt: 1000,
                expiresAt: 9_999_999_999_000
            )
        )
        return auth
    }

    // MARK: - 1. Per-Space Feed Slice Diffing & Idle Heartbeat Invariance

    @Test("Idle 2.5s snapshot ticks with advancing timestamps and techStats do NOT invalidate SpaceFeedSlice or DeskStore.snapshot")
    func idleHeartbeatTicksCauseZeroFeedOrSnapshotInvalidations() async throws {
        let auth = try await makePairedAuth()
        let wsTask = MockWebSocketTask()
        let transport = MockHTTPTransport()
        transport.handler = { _ in (Data(#"{"ok":true}"#.utf8), 200) }

        let initialFeed = [
            FeedItem(id: "m-1", paneId: "w0:p1", role: .assistant, text: "Ready.", at: "2026-12-10T10:00:00Z", local: false),
        ]
        let snap1 = makeSnapshot(
            generatedAt: 1_000,
            spaces: [
                makeSpace(key: "athena", number: 0, label: "ATHENA", feed: initialFeed, updatedAt: 1_000, paneUpdatedAt: 1_000),
                makeSpace(key: "desk", number: 1, label: "DESK-OS", feed: [], updatedAt: 1_000, paneUpdatedAt: 1_000),
            ],
            uptimeS: 100,
            rssMb: 120,
            refreshMs: 11,
            machineAgeS: 4
        )
        wsTask.pushIncoming(try encodeWsSnapshot(snap1))

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "NBRIdleTests-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.5
        )
        await store.bootstrap()

        let athenaSlice = try #require(store.currentFeedSlice)
        #expect(athenaSlice.spaceKey == "athena")
        #expect(athenaSlice.items.count == 1)
        #expect(athenaSlice.groupedEntries.count == 1)
        let initialFeedRev = athenaSlice.feedRevision
        let initialMetaRev = athenaSlice.metadataRevision

        let sliceInvalidated = OSAllocatedUnfairLock(initialState: false)
        let snapshotInvalidated = OSAllocatedUnfairLock(initialState: false)
        let telemetryInvalidated = OSAllocatedUnfairLock(initialState: false)

        withObservationTracking {
            _ = athenaSlice.items
            _ = athenaSlice.groupedEntries
            _ = athenaSlice.tailSignature
            _ = athenaSlice.space
            _ = athenaSlice.isActivelyWorking
        } onChange: {
            sliceInvalidated.withLock { $0 = true }
        }

        withObservationTracking {
            _ = store.snapshot
        } onChange: {
            snapshotInvalidated.withLock { $0 = true }
        }

        withObservationTracking {
            _ = store.telemetrySnapshot
        } onChange: {
            telemetryInvalidated.withLock { $0 = true }
        }

        // Push an idle 2.5s heartbeat where ONLY generatedAt, space.updatedAt, pane.updatedAt,
        // techStats (uptime/RSS/refreshMs), and machine ageS changed.
        let snap2 = makeSnapshot(
            generatedAt: 3_500,
            spaces: [
                makeSpace(key: "athena", number: 0, label: "ATHENA", feed: initialFeed, updatedAt: 3_500, paneUpdatedAt: 3_500),
                makeSpace(key: "desk", number: 1, label: "DESK-OS", feed: [], updatedAt: 3_500, paneUpdatedAt: 3_500),
            ],
            uptimeS: 102.5,
            rssMb: 124.2,
            refreshMs: 14.8,
            machineAgeS: 6.5
        )
        wsTask.pushIncoming(try encodeWsSnapshot(snap2))
        try await Task.sleep(for: .milliseconds(50))

        #expect(!sliceInvalidated.withLock { $0 })
        #expect(!snapshotInvalidated.withLock { $0 })
        #expect(telemetryInvalidated.withLock { $0 })
        #expect(athenaSlice.feedRevision == initialFeedRev)
        #expect(athenaSlice.metadataRevision == initialMetaRev)
        #expect(store.lastSnapshotGeneratedAt == 3_500)
        #expect(store.telemetrySnapshot.techStats?.serverUptimeS == 102.5)

        await store.snapshotStream.stop()
    }

    @Test("Activity in another Space updates that Space's slice while leaving the viewed SpaceFeedSlice untouched")
    func crossSpaceUpdateIsolation() async throws {
        let auth = try await makePairedAuth()
        let wsTask = MockWebSocketTask()
        let transport = MockHTTPTransport()
        transport.handler = { _ in (Data(#"{"ok":true}"#.utf8), 200) }

        let athenaFeed = [
            FeedItem(id: "a-1", paneId: "w0:p1", role: .assistant, text: "Athena steady", at: "2026-12-10T10:00:00Z", local: false),
        ]
        let snap1 = makeSnapshot(
            generatedAt: 1_000,
            spaces: [
                makeSpace(key: "athena", number: 0, label: "ATHENA", feed: athenaFeed, updatedAt: 1_000),
                makeSpace(key: "worker", number: 1, label: "WORKER", feed: [], updatedAt: 1_000),
            ]
        )
        wsTask.pushIncoming(try encodeWsSnapshot(snap1))

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "NBRCrossSpaceTests-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.5
        )
        await store.bootstrap()

        let athenaSlice = store.feedSlice(for: "athena")
        let workerSlice = store.feedSlice(for: "worker")
        let athenaFeedRev = athenaSlice.feedRevision
        let workerFeedRev = workerSlice.feedRevision

        let athenaInvalidated = OSAllocatedUnfairLock(initialState: false)
        let workerInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = athenaSlice.items
            _ = athenaSlice.groupedEntries
            _ = athenaSlice.tailSignature
            _ = athenaSlice.space
        } onChange: {
            athenaInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = workerSlice.items
            _ = workerSlice.groupedEntries
        } onChange: {
            workerInvalidated.withLock { $0 = true }
        }

        // Only `worker` gets a new message and flips to `.working`.
        let snap2 = makeSnapshot(
            generatedAt: 3_500,
            spaces: [
                makeSpace(key: "athena", number: 0, label: "ATHENA", feed: athenaFeed, updatedAt: 3_500, paneUpdatedAt: 3_500),
                makeSpace(
                    key: "worker",
                    number: 1,
                    label: "WORKER",
                    status: .working,
                    feed: [FeedItem(id: "w-1", paneId: "w1:p1", role: .assistant, text: "Building PR", at: "2026-12-10T10:00:02Z", local: false)],
                    updatedAt: 3_500
                ),
            ]
        )
        wsTask.pushIncoming(try encodeWsSnapshot(snap2))
        try await Task.sleep(for: .milliseconds(50))
        // JND-113 A-05: a slice for a Space nobody views catches up when it is next requested.
        #expect(!workerInvalidated.withLock { $0 })
        #expect(store.feedSlice(for: "worker") === workerSlice)

        #expect(!athenaInvalidated.withLock { $0 })
        #expect(athenaSlice.feedRevision == athenaFeedRev)
        #expect(workerInvalidated.withLock { $0 })
        #expect(workerSlice.feedRevision > workerFeedRev)
        #expect(workerSlice.items.count == 1)
        #expect(workerSlice.isActivelyWorking)

        await store.snapshotStream.stop()
    }

    // MARK: - 2. Startup WS-First (No Double Fetch) + REST Fallback

    @Test("startLiveSync skips redundant HTTP GET /api/snapshot when /api/ws pushes initial snapshot")
    func startupWebSocketSkipsRedundantRESTSnapshot() async throws {
        let auth = try await makePairedAuth()
        let wsTask = MockWebSocketTask()
        let transport = MockHTTPTransport()
        transport.handler = { _ in (Data(#"{"ok":true}"#.utf8), 200) }

        let snap = makeSnapshot(
            generatedAt: 2_000,
            spaces: [makeSpace(key: "athena", number: 0, label: "ATHENA")]
        )
        wsTask.pushIncoming(try encodeWsSnapshot(snap))

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "NBRStartupWSTests-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 1.5
        )
        await store.bootstrap()

        let snapshotRequests = transport.recordedRequests.filter { $0.url?.path == "/api/snapshot" }
        #expect(snapshotRequests.isEmpty)
        #expect(store.isConnected)
        #expect(store.isSnapshotStreamConnected)
        #expect(store.snapshot.spaces.count == 1)

        await store.snapshotStream.stop()
    }

    @Test("startLiveSync falls back to HTTP GET /api/snapshot when /api/ws does not push within grace window")
    func startupFallsBackToRESTWhenWebSocketSilent() async throws {
        let auth = try await makePairedAuth()
        let wsTask = MockWebSocketTask() // silent WS: never pushes
        let snap = makeSnapshot(
            generatedAt: 2_000,
            spaces: [makeSpace(key: "athena", number: 0, label: "ATHENA")]
        )
        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/snapshot" {
                return (try JSONEncoder().encode(snap), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "NBRStartupFallbackTests-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.05
        )
        await store.bootstrap()

        let snapshotRequests = transport.recordedRequests.filter { $0.url?.path == "/api/snapshot" }
        #expect(snapshotRequests.count == 1)
        #expect(store.isConnected)
        #expect(!store.isSnapshotStreamConnected)
        #expect(store.snapshot.spaces.count == 1)

        await store.snapshotStream.stop()
    }

    // MARK: - 3. Post-Mutation refreshIfWebSocketDisconnected()

    @Test("Post-mutation actions skip redundant GET /api/snapshot while WS is connected and fall back when disconnected")
    func postMutationRefreshRespectsWebSocketState() async throws {
        let auth = try await makePairedAuth()
        let wsTask = MockWebSocketTask()

        let decision = DecisionCard(
            id: "D-10",
            space: "ATHENA",
            spaceKey: "athena",
            boundary: nil,
            paneId: "w0:p1",
            question: "Proceed?",
            text: "Proceed?",
            ifYes: "Yes",
            ifNo: "No",
            recommendation: "Yes",
            reason: "Ready",
            yesDefault: "Yes",
            group: 1,
            groupLabel: "Ops",
            status: .open,
            local: false,
            since: nil,
            answeredBy: nil,
            answer: nil,
            answeredAt: nil
        )
        let space = makeSpace(key: "athena", number: 0, label: "ATHENA")
        let snap = makeSnapshot(generatedAt: 2_000, spaces: [space], decisions: [decision])
        wsTask.pushIncoming(try encodeWsSnapshot(snap))

        let transport = MockHTTPTransport()
        transport.handler = { req in
            switch req.url?.path {
            case "/api/snapshot":
                return (try JSONEncoder().encode(snap), 200)
            case "/api/decide":
                return (Data(#"{"recorded":true,"decisionId":"D-10"}"#.utf8), 200)
            case "/api/spaces/athena/rename":
                return (Data(#"{"ok":true,"label":"ATHENA-2"}"#.utf8), 200)
            case "/api/review-queue":
                return (Data(#"{"ok":true,"item":{"id":"task-1","title":"Check logs","kind":"task","status":"open","priority":"normal","updatedAt":2000,"local":false}}"#.utf8), 200)
            default:
                return (Data(#"{"ok":true}"#.utf8), 200)
            }
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "NBRMutationTests-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.5
        )
        await store.bootstrap()
        #expect(store.isSnapshotStreamConnected)

        // While WS is connected: 0 GET /api/snapshot calls across mutations.
        #expect(await store.answerDecision(decision, yes: true))
        #expect(await store.renameSpace(space, to: "ATHENA-2"))
        #expect(await store.createReviewTask(title: "Check logs"))
        let connectedSnapshotReqs = transport.recordedRequests.filter { $0.url?.path == "/api/snapshot" }
        #expect(connectedSnapshotReqs.isEmpty)

        // Disconnect WS -> mutations now fall back cleanly to GET /api/snapshot.
        wsTask.close(code: 1006, reason: "network dropped")
        try await Task.sleep(for: .milliseconds(50))
        #expect(!store.isSnapshotStreamConnected)

        #expect(await store.answerDecision(decision, yes: true))
        let disconnectedSnapshotReqs = transport.recordedRequests.filter { $0.url?.path == "/api/snapshot" }
        #expect(disconnectedSnapshotReqs.count == 1)

        await store.snapshotStream.stop()
    }

    // MARK: - 4. Linear Staging Eliminates Redundant POST /api/linear/refresh

    @Test("stageLinearIssue patches local roadmap without triggering redundant POST /api/linear/refresh")
    func stageLinearIssueDoesNotTriggerRedundantRefresh() async throws {
        let auth = try await makePairedAuth()
        let wsTask = MockWebSocketTask()
        let snap = makeSnapshot(generatedAt: 1_000, spaces: [makeSpace(key: "athena", number: 0, label: "ATHENA")])
        wsTask.pushIncoming(try encodeWsSnapshot(snap))

        let personalIssue = LinearIssue(
            id: "dev-50-id",
            identifier: "DEV-50",
            title: "Feed CPU fix",
            teamKey: "DEV",
            stateName: "Backlog",
            stateType: "backlog"
        )
        let roadmap = LinearRoadmapSnapshot(
            version: 1,
            available: true,
            updatedAt: 100,
            teams: [LinearTeam(id: "t1", key: "DEV", name: "Personal", isPersonal: true)],
            projects: [LinearProject(id: "p1", name: "Desk OS", issues: [personalIssue])]
        )

        let transport = MockHTTPTransport()
        transport.handler = { req in
            let path = req.url?.path ?? ""
            let enc = JSONEncoder()
            if path == "/api/linear/roadmap" {
                return (try enc.encode(roadmap), 200)
            }
            if path == "/api/linear/issues/dev-50-id/stage" {
                let res = LinearStageIssueResponse(
                    ok: true,
                    issueId: "dev-50-id",
                    identifier: "DEV-50",
                    teamKey: "DEV",
                    action: .overnightGoal,
                    stateName: "Todo",
                    stateType: "unstarted",
                    labels: ["Overnight Goal"]
                )
                return (try enc.encode(res), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "NBRLinearTests-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.5
        )
        await store.bootstrap()
        await store.loadLinearRoadmap(force: true)

        let ok = await store.stageLinearIssue(issueId: "dev-50-id", action: .overnightGoal)
        #expect(ok)
        try await Task.sleep(for: .milliseconds(50))

        // Local roadmap was patched immediately from stage response.
        let updatedIssue = store.linearRoadmap?.projects.first?.issues.first
        #expect(updatedIssue?.stateName == "Todo")
        #expect(updatedIssue?.labels == ["Overnight Goal"])

        // Zero redundant POST /api/linear/refresh calls!
        let linearRefreshes = transport.recordedRequests.filter { $0.url?.path == "/api/linear/refresh" }
        #expect(linearRefreshes.isEmpty)

        await store.snapshotStream.stop()
    }

    @Test("Direct selectedSpaceKey binding assignment immediately updates effectiveSelectedSpaceKey and currentFeedSlice")
    func directSelectedSpaceKeyAssignmentSyncsCurrentFeedSlice() async throws {
        let auth = try await makePairedAuth()
        let wsTask = MockWebSocketTask()
        let spaceA = makeSpace(key: "alpha", number: 0, label: "ALPHA")
        let spaceB = makeSpace(key: "beta", number: 1, label: "BETA")
        wsTask.pushIncoming(try encodeWsSnapshot(makeSnapshot(generatedAt: 1_000, spaces: [spaceA, spaceB])))

        let store = DeskStore(
            auth: auth,
            transport: MockHTTPTransport(),
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "NBRSpaceKeySync-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.5
        )
        await store.bootstrap()
        #expect(store.effectiveSelectedSpaceKey == "alpha")
        #expect(store.currentFeedSlice?.spaceKey == "alpha")

        // Direct binding write (e.g. SwiftUI List(selection: $store.selectedSpaceKey))
        store.selectedSpaceKey = "beta"
        #expect(store.effectiveSelectedSpaceKey == "beta")
        #expect(store.currentFeedSlice?.spaceKey == "beta")

        await store.snapshotStream.stop()
    }
}
