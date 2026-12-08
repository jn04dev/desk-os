import Foundation
import Testing
@testable import DeskCore

@Suite("Linear Lanes & Live Whiteboard")
struct LinearLanesAndWhiteboardTests {
    // MARK: - Linear Issue Extended Schema & Lanes Classification

    @Test("LinearIssue decodes labels, blocksIds, and description backward-compatibly")
    func linearIssueExtendedDecode() throws {
        let fullJSON = """
        {
          "id": "iss-1",
          "identifier": "PER-30",
          "title": "Native Linear Lanes + Whiteboard",
          "url": "https://linear.app/demo/issue/PER-30",
          "teamKey": "PER",
          "stateName": "In Progress",
          "stateType": "started",
          "priority": 2,
          "priorityLabel": "High",
          "isMine": true,
          "blockedByIds": ["iss-0"],
          "blocksIds": ["iss-2"],
          "labels": ["Overnight Goal", "Native"],
          "description": "Bring Lanes and Whiteboard to Desk Mac and iOS."
        }
        """
        let full = try JSONDecoder().decode(LinearIssue.self, from: Data(fullJSON.utf8))
        #expect(full.blocksIds == ["iss-2"])
        #expect(full.labels == ["Overnight Goal", "Native"])
        #expect(full.description == "Bring Lanes and Whiteboard to Desk Mac and iOS.")
        #expect(LinearLanesFormatter.isPersonalWritable(full, personalTeamKey: "PER"))

        // Backward-compat when optional fields are omitted
        let legacyJSON = """
        {
          "id": "iss-legacy",
          "identifier": "OPS-42",
          "title": "Operations work",
          "teamKey": "OPS",
          "stateName": "Todo",
          "stateType": "unstarted"
        }
        """
        let legacy = try JSONDecoder().decode(LinearIssue.self, from: Data(legacyJSON.utf8))
        #expect(legacy.blocksIds.isEmpty)
        #expect(legacy.labels.isEmpty)
        #expect(legacy.description == nil)
        #expect(!LinearLanesFormatter.isPersonalWritable(legacy, personalTeamKey: "PER"))
    }

    @Test("LinearLanesFormatter classifies all 6 stages, staging kinds, nightly summary, and dependencies")
    func lanesStageClassificationAndDependencies() {
        let iBacklog = LinearIssue(id: "b1", identifier: "PER-1", title: "Idea", teamKey: "PER", stateName: "Backlog", stateType: "backlog")
        let iStaged = LinearIssue(id: "s1", identifier: "PER-2", title: "Nightly task", teamKey: "PER", stateName: "Backlog", stateType: "backlog", labels: ["Overnight Goal"])
        let iBuilding = LinearIssue(id: "u1", identifier: "PER-3", title: "Building", teamKey: "PER", stateName: "In Progress", stateType: "started", assigneeName: "Alex", blockedByIds: ["b1"], blocksIds: ["r1"])
        let iReview = LinearIssue(id: "r1", identifier: "PER-4", title: "Reviewing", teamKey: "PER", stateName: "In Review", stateType: "started", labels: ["Stretch Goal"])
        let iReady = LinearIssue(id: "rd1", identifier: "PER-5", title: "Verified", teamKey: "PER", stateName: "In Progress", stateType: "started", labels: ["Ready to Land"])
        let iDone = LinearIssue(id: "d1", identifier: "PER-6", title: "Shipped", teamKey: "PER", stateName: "Done", stateType: "completed", labels: ["Overnight Goal"])
        let iCanceled = LinearIssue(id: "c1", identifier: "PER-7", title: "Dropped", teamKey: "PER", stateName: "Canceled", stateType: "canceled", labels: ["Overnight Goal"])

        #expect(LinearLanesFormatter.classifyIssueLaneStage(iBacklog) == .backlog)
        #expect(LinearLanesFormatter.classifyIssueLaneStage(iStaged) == .staged)
        #expect(LinearLanesFormatter.classifyIssueLaneStage(iBuilding) == .building)
        #expect(LinearLanesFormatter.classifyIssueLaneStage(iReview) == .review)
        #expect(LinearLanesFormatter.classifyIssueLaneStage(iReady) == .ready)
        #expect(LinearLanesFormatter.classifyIssueLaneStage(iDone) == .done)

        #expect(LinearLanesFormatter.getIssueStagingKind(iStaged) == .overnight)
        #expect(LinearLanesFormatter.getIssueStagingKind(iReview) == .stretch)
        #expect(LinearLanesFormatter.getIssueStagingKind(iBacklog) == nil)

        let project = LinearProject(
            id: "p1",
            name: "Desk",
            url: "https://linear.app/demo/project/desk",
            state: "started",
            milestones: [LinearMilestone(id: "m1", name: "M1")],
            issues: [iBacklog, iStaged, iBuilding, iReview, iReady, iDone, iCanceled]
        )

        let summary = LinearLanesFormatter.computeNightlyGoalsSummary(projects: [project])
        #expect(summary.overnightDone == 1)
        #expect(summary.overnightTotal == 2) // canceled excluded
        #expect(summary.stretchDone == 0)
        #expect(summary.stretchTotal == 1)
        #expect(summary.totalIssues == 6)
        #expect(summary.stageTotals[.building] == 1)
        #expect(summary.stageTotals[.ready] == 1)

        let byId = Dictionary(uniqueKeysWithValues: project.issues.map { ($0.id, $0) })
        let upstream = LinearLanesFormatter.resolveUpstreamIssues(for: iBuilding, allIssuesById: byId)
        #expect(upstream.map(\.id) == ["b1"])
        let downstream = LinearLanesFormatter.resolveDownstreamIssues(for: iBuilding, allIssuesById: byId)
        #expect(downstream.map(\.id) == ["r1"])
        // Reverse blockedByIds discovery (b1 doesn't list blocksIds, but u1 has blockedByIds: ["b1"])
        let reverseDownstream = LinearLanesFormatter.resolveDownstreamIssues(for: iBacklog, allIssuesById: byId)
        #expect(reverseDownstream.map(\.id) == ["u1"])

        #expect(LinearLanesFormatter.describeIssueHappeningNow(iBuilding, allIssuesById: byId).contains("Actively being built"))
        #expect(LinearLanesFormatter.describeIssueHappeningNow(iStaged, allIssuesById: byId).contains("Overnight Goal"))
        #expect(LinearLanesFormatter.describeIssueHappeningNow(iReady, allIssuesById: byId).contains("Ready to land"))
    }

    @Test("buildLaneTreeRows expands Project -> Milestone -> Parent -> Child and filters Goals Only")
    func laneTreeHierarchyAndGoalsOnlyFilter() {
        let parent = LinearIssue(id: "p-iss", identifier: "PER-10", title: "Parent Goal", teamKey: "PER", stateName: "Todo", stateType: "unstarted", milestoneId: "m1", labels: ["Overnight Goal"])
        let child = LinearIssue(id: "c-iss", identifier: "PER-11", title: "Child Goal", teamKey: "PER", stateName: "In Progress", stateType: "started", milestoneId: "m1", parentId: "p-iss", labels: ["Stretch Goal"])
        let plain = LinearIssue(id: "n-iss", identifier: "PER-12", title: "Normal Backlog", teamKey: "PER", stateName: "Backlog", stateType: "backlog")

        let proj = LinearProject(
            id: "proj-1",
            name: "Desk",
            milestones: [LinearMilestone(id: "m1", name: "Launch")],
            issues: [parent, child, plain]
        )

        let expandable = LinearLanesFormatter.collectLaneExpandableIds(projects: [proj], goalsOnly: false)
        #expect(expandable.projectIds == ["proj-1"])
        #expect(expandable.milestoneIds == ["m1", "proj-1::other"])
        #expect(expandable.parentIssueIds == ["p-iss"])

        let allExpanded = LinearLanesFormatter.buildLaneTreeRows(
            projects: [proj],
            expandedProjects: expandable.projectIds,
            expandedMilestones: expandable.milestoneIds,
            expandedParents: expandable.parentIssueIds,
            goalsOnly: false
        )
        #expect(allExpanded.count == 6) // project + m1 + p-iss + c-iss + other + n-iss

        let goalsOnly = LinearLanesFormatter.buildLaneTreeRows(
            projects: [proj],
            expandedProjects: expandable.projectIds,
            expandedMilestones: expandable.milestoneIds,
            expandedParents: expandable.parentIssueIds,
            goalsOnly: true
        )
        #expect(goalsOnly.count == 4) // project + m1 + p-iss + c-iss (plain + Other omitted)
    }

    // MARK: - Backward Compatibility for Legacy Whiteboard WS Pushes

    @Test("DeskPushMessage ignores legacy whiteboard pushes and unknown future push types cleanly")
    func pushMessageIgnoresLegacyWhiteboardAndUnknownForwardCompat() throws {
        let wbPush = """
        {
          "type": "whiteboard",
          "board": {
            "version": 1,
            "updatedAt": 1700000000000,
            "items": [],
            "counts": { "open": 0, "active": 0, "needs_jake": 0, "done": 0 }
          }
        }
        """
        let decoded = try JSONDecoder().decode(DeskPushMessage.self, from: Data(wbPush.utf8))
        #expect(decoded == .ignored(type: "whiteboard"))

        let futurePush = #"{"type":"future_event_v9","payload":{}}"#
        let decodedFuture = try JSONDecoder().decode(DeskPushMessage.self, from: Data(futurePush.utf8))
        #expect(decodedFuture == .ignored(type: "future_event_v9"))
    }

    @Test("DeskStore stages personal team issues and blocks non-personal writes")
    @MainActor
    func deskStoreStagingLifecycle() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-per-test",
            localUnlockSecret: nil,
            device: nil
        )

        let transport = MockHTTPTransport()
        let personalIssue = LinearIssue(id: "per-30-id", identifier: "PER-30", title: "Lanes", teamKey: "PER", stateName: "Backlog", stateType: "backlog")
        let sharedIssue = LinearIssue(id: "ops-1-id", identifier: "OPS-1", title: "Operations", teamKey: "OPS", stateName: "Backlog", stateType: "backlog")
        let initialRoadmap = LinearRoadmapSnapshot(
            version: 1,
            available: true,
            updatedAt: 100,
            defaultTeamKey: "PER",
            teams: [
                LinearTeam(id: "t-per", key: "PER", name: "Personal", isPersonal: true),
                LinearTeam(id: "t-ops", key: "OPS", name: "Operations", isPersonal: false),
            ],
            projects: [LinearProject(id: "p1", name: "Desk", issues: [personalIssue, sharedIssue])]
        )

        transport.handler = { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            let enc = JSONEncoder()
            if path == "/api/linear/roadmap" || path == "/api/linear/refresh" {
                return (try enc.encode(initialRoadmap), 200)
            }
            if method == "POST" && path == "/api/linear/issues/per-30-id/stage" {
                let res = LinearStageIssueResponse(
                    ok: true,
                    issueId: "per-30-id",
                    identifier: "PER-30",
                    teamKey: "PER",
                    action: .overnightGoal,
                    stateName: "Todo",
                    stateType: "unstarted",
                    labels: ["Overnight Goal"]
                )
                return (try enc.encode(res), 200)
            }
            return (Data("{}".utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "desk.test.lanes.\(UUID().uuidString)")!
        )
        await store.bootstrap()
        await store.loadLinearRoadmap(force: true)

        // Non-personal issue refused client-side without network call
        let blockedShared = await store.stageLinearIssue(issueId: "ops-1-id", action: .overnightGoal)
        #expect(!blockedShared)
        #expect(store.stagingError?.contains("personal") == true)

        // Personal issue stages cleanly and updates local snapshot immediately
        let stagedOK = await store.stageLinearIssue(issueId: "per-30-id", action: .overnightGoal)
        #expect(stagedOK)
        await store.snapshotStream.stop()
    }
}
