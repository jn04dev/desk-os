import DeskCore
import Foundation

// A made-up server with an Agenda v2, for the Agenda tests of both apps (JND-215). The iOS harness links to
// this file.

enum AgendaFixture {
    static let longTitle = "Send the investor data room with the revised twelve month plan and every appendix to the whole group"

    static func item(
        _ id: String, _ title: String, parent: String? = nil, status: AgendaItemStatus = .open, horizon: AgendaHorizon = .today,
        priority: AgendaPriority = .normal, inSpace: Bool = false, links: [AgendaLink] = []
    ) -> AgendaItem {
        AgendaItem(
            id: id, parentId: parent, title: title, hasDetails: true, status: status, horizon: horizon, priority: priority,
            spaceId: inSpace ? "w-garage" : nil, links: links, updatedAt: "2026-12-30T10:00:00.000Z"
        )
    }

    /// Two objectives for today, one of them with everything a row can hold, and two for later.
    static let tree = [
        item("ship", longTitle, priority: .high, inSpace: true, links: [
            AgendaLink(id: "plan", label: "Plan", kind: .file, target: "/Users/demo/scratch/desk/plan.md"),
            AgendaLink(id: "issue", label: "JND-215", kind: .linear, target: "JND-215"),
            AgendaLink(id: "space", label: "Garage", kind: .space, target: "w-garage"),
        ]),
        item("ship-1", "Check the numbers", parent: "ship"),
        item("ship-2", longTitle, parent: "ship", status: .done),
        item("ship-3", "Book the call", parent: "ship"),
        item("call", "Call the bank"),
        item("deck", longTitle, horizon: .thisWeek, priority: .high, inSpace: true),
        item("deck-1", "Pick the photographs", parent: "deck", horizon: .thisWeek),
        item("tax", "File the tax return", horizon: .later),
    ]

    static let permission = PermissionPrompt(
        id: "p1", spaceKey: "garage", spaceLabel: "Garage", paneId: "w-garage:p1", agent: .claude,
        promptText: "Allow Claude to run rm -rf \(String(repeating: "packages/very-long-folder-name/", count: 6))?",
        kind: .approval, detectedAt: 1_000, local: false
    )

    static let decision = DecisionCard(
        id: "d1", space: "Garage", spaceKey: "garage", boundary: nil, paneId: "w-garage:p1",
        question: "Should the new page replace the old one tonight, or wait for the photographs?", text: "", ifYes: nil, ifNo: nil,
        recommendation: nil, reason: nil, yesDefault: "Replace it tonight", group: 1, groupLabel: "ask-jake", status: .open,
        local: false, since: nil, answeredBy: nil, answer: nil, answeredAt: nil
    )

    static let approval = DeferredApproval(
        id: "a1", status: .pending, title: "rm prototype/node_modules", plainSummary: "Deletes prototype/node_modules.",
        reason: "Confirmation required: rm", command: "rm -rf prototype/node_modules", cwd: "/Users/demo/Code/garage",
        replayable: true, spaceLabel: "Garage", local: false
    )

    static func space(isWorking: Bool, feedTail: String) -> Space {
        let status: PaneStatus = isWorking ? .working : .idle
        return Space(
            spaceKey: "garage", workspaceId: "w-garage", number: 1, label: "Garage With A Rather Long Name", isAthena: false,
            focused: false, status: status, summary: "Garage", checklist: [], checklistSource: .live, ctxPct: 42, activeOffload: nil,
            paneCount: 1, tabCount: 1, openDecisionCount: 0, blockedCount: 0, local: false, primaryPaneId: "w-garage:p1",
            panes: [
                Pane(
                    paneId: "w-garage:p1", workspaceId: "w-garage", tabId: "t1", title: "lead", agent: .claude, status: status,
                    role: .coordinator, cwd: "/tmp/garage", ctxPct: 42, updatedAt: 1_000
                ),
            ],
            feed: [
                FeedItem(id: "m1", paneId: "w-garage:p1", role: .assistant, text: feedTail, at: "2026-12-30T10:00:00.000Z", local: false),
            ],
            artifacts: [], updatedAt: 1_000
        )
    }
}

/// Answers every request at once, and keeps what an edit changes.
final class AgendaServer: HTTPTransport, @unchecked Sendable {
    struct Request: Equatable {
        let method: String
        let path: String
        let body: String
    }

    struct State {
        /// Nil is a server without Agenda v2.
        var items: [AgendaItem]? = AgendaFixture.tree
        var reviewItems: [ReviewQueueItem] = []
        var permissions: [PermissionPrompt] = []
        var decisions: [DecisionCard] = []
        var approvals: [DeferredApproval] = []
        var isWorking = false
        var feedTail = "Hello"
        /// Nil is a server that cannot give them.
        var details: String? = "Read the [notes](file:///Users/demo/scratch/desk/notes.md) first."
        var isLockable = false
    }

    private let lock = NSLock()
    private var state: State
    private var clock = 1_000.0
    private var received: [Request] = []

    init(_ state: State = State()) { self.state = state }

    func change(_ edit: (inout State) -> Void) { lock.withLock { edit(&state) } }

    /// What was asked of the Agenda, in order.
    var agendaRequests: [Request] { lock.withLock { received.filter { $0.path.hasPrefix("/api/agenda") } } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body = try lock.withLock { try answer(request) }
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!)
    }

    private func answer(_ request: URLRequest) throws -> Data {
        let path = request.url?.path ?? "", method = request.httpMethod ?? "GET"
        received.append(Request(method: method, path: path, body: String(decoding: request.httpBody ?? Data(), as: UTF8.self)))
        if path == "/api/snapshot" { return try JSONEncoder().encode(snapshot()) }
        guard path.hasPrefix("/api/agenda/items"), var items = state.items else { return Data(#"{"ok":true}"#.utf8) }

        let fields = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        let id = String(path.dropFirst("/api/agenda/items/".count))
        var item: AgendaItem
        if method == "POST" {
            item = AgendaFixture.item("new-\(items.count)", fields["title"] as? String ?? "", parent: fields["parent"] as? String)
            items.append(item)
        } else {
            guard let index = items.firstIndex(where: { $0.id == id }) else { return Data(#"{"ok":false,"error":"No such item."}"#.utf8) }
            item = items[index]
            if let status = (fields["status"] as? String).flatMap(AgendaItemStatus.init) { item.status = status }
            if let horizon = (fields["horizon"] as? String).flatMap(AgendaHorizon.init) { item.horizon = horizon }
            if method == "DELETE" { items.remove(at: index) } else { items[index] = item }
            if method == "GET", state.details == nil { return Data(#"{"ok":false,"error":"Not now."}"#.utf8) }
            if method == "GET" { item.detailsMarkdown = state.details }
        }
        state.items = items
        return try JSONEncoder().encode(Answer(ok: true, item: item))
    }

    private struct Answer: Encodable {
        let ok: Bool
        let item: AgendaItem
    }

    private func snapshot() -> DeskSnapshot {
        clock += 1
        return DeskSnapshot(
            schemaVersion: "desk-v2-2", generatedAt: clock, port: 8766, portKind: .remote, herdrOnline: true, herdrError: nil,
            spaces: [AgendaFixture.space(isWorking: state.isWorking, feedTail: state.feedTail)], decisions: state.decisions,
            permissions: state.permissions, rolloverCandidates: [], voice: .standby, telemetry: .empty,
            reviewQueue: .recomputed(items: state.reviewItems), agenda: state.items.map { AgendaSummary(items: $0) },
            approvals: ApprovalsSummary(items: state.approvals), security: state.isLockable ? SnapshotSecurityPolicy(localLockMode: .timeout15m, requireBiometricStepUp: false) : .defaultPolicy
        )
    }
}
