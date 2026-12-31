import DeskCore
import Foundation

/// A made-up fleet with a Space of every kind a row of the Spaces sidebar can show (JND-229).
enum SpacesSidebarFixture {
    static let keys = ["athena", "garage", "launch", "letters", "archive", "report"]

    static func space(
        _ key: String, _ number: Int, _ label: String, status: PaneStatus = .idle, model: String? = "claude-opus-5-6",
        effort: String? = "high", ctx: Double? = 42, branch: String? = nil, lastLine: String? = nil, blocked: Bool = false,
        decisions: Int = 0
    ) -> Space {
        Space(
            spaceKey: key, workspaceId: "w-\(key)", number: number, label: label, isAthena: key == "athena", focused: false,
            status: status, summary: label, checklist: [], checklistSource: .live, ctxPct: ctx, activeOffload: nil, paneCount: 1,
            tabCount: 1, openDecisionCount: decisions, blockedCount: blocked ? 1 : 0, local: false, primaryPaneId: "w-\(key):p1",
            panes: [
                Pane(
                    paneId: "w-\(key):p1", workspaceId: "w-\(key)", tabId: "t1", title: "lead", agent: .claude, status: status,
                    role: .coordinator, cwd: "/tmp/\(key)", model: model, effort: effort, ctxPct: ctx, updatedAt: 1_000
                ),
            ],
            feed: [], artifacts: [], updatedAt: 1_000, blockedSince: blocked ? "2026-12-30T09:30:00Z" : nil,
            lastLine: lastLine, gitBranch: branch
        )
    }

    static let spaces = [
        space("athena", 0, "ATHENA", lastLine: "Everything is quiet."),
        space(
            "garage", 1, "Garage Door Controller", status: .blocked, ctx: 91, branch: "feat/garage-door-controller-v2",
            lastLine: "Waiting for permission to run the installer on the test bench.", blocked: true
        ),
        space("launch", 2, "SPRING LAUNCH SITE", status: .working, branch: "main", lastLine: "Running the layout tests."),
        space("letters", 3, "Letters", ctx: 12, lastLine: "The draft is ready to read.", decisions: 2),
        space("archive", 4, "A Space With A Name That Nobody Would Call Short", status: .working, branch: "chore/archive"),
        space("report", 5, "Report", model: nil, effort: nil, ctx: nil),
    ]

    static func snapshot(at clock: Double) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-2", generatedAt: clock, port: 8766, portKind: .remote, herdrOnline: true, herdrError: nil,
            spaces: spaces, decisions: [], permissions: [], rolloverCandidates: [], voice: .standby, telemetry: .empty,
            inbox: SpaceInboxSummary(
                pinnedWorkspaceIds: ["w-athena"],
                settled: [
                    SettledSpace(workspaceId: "w-report", spaceKey: "report", outcome: .paused, settledAt: "2026-12-30T10:00:00Z", entryId: "e1"),
                ]
            ),
            spaceGroups: SpaceGroupsSummary(
                groups: [
                    SpaceGroup(id: "g1", name: "Websites", createdBy: .user, privacy: .members),
                    SpaceGroup(id: "g2", name: "Empty For Now", createdBy: .user, privacy: .members),
                ],
                assignments: [
                    SpaceGroupAssignment(workspaceId: "w-launch", spaceKey: "launch", groupId: "g1", assignedBy: .user),
                    SpaceGroupAssignment(workspaceId: "w-garage", spaceKey: "garage", groupId: "g1", assignedBy: .user),
                ]
            )
        )
    }
}

/// Answers every request at once.
final class SpacesSidebarServer: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var clock = 1_000.0

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body = try lock.withLock {
            clock += 1
            return request.url?.path == "/api/snapshot"
                ? try JSONEncoder().encode(SpacesSidebarFixture.snapshot(at: clock)) : Data(#"{"ok":true}"#.utf8)
        }
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
    }
}
