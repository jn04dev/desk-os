import Foundation
import Testing
@testable import DeskCore

/// Agenda v2 in the apps (JND-215): what the server's tree becomes on screen, what a lock hides, that a task
/// never counts as something that needs you, and that an edit shows at once and is taken back when refused.
@Suite("Agenda v2 (JND-215)", .timeLimit(.minutes(1)))
@MainActor
struct AgendaV2Tests {
    typealias F = DeskChromeStateTests

    // MARK: - Fixtures

    nonisolated static func item(
        _ id: String,
        parent: String? = nil,
        status: AgendaItemStatus = .open,
        horizon: AgendaHorizon = .today,
        priority: AgendaPriority = .normal,
        spaceId: String? = nil,
        links: [AgendaLink] = [],
        dismissedAt: String? = nil,
        local: Bool = false,
        updatedAt: String = "2026-12-30T10:00:00.000Z"
    ) -> AgendaItem {
        AgendaItem(
            id: id, parentId: parent, title: "Title \(id)", hasDetails: true, status: status, horizon: horizon,
            priority: priority, spaceId: spaceId, links: links, dismissedAt: dismissedAt, local: local, updatedAt: updatedAt
        )
    }

    static func link(_ kind: AgendaLink.Kind, _ target: String) -> AgendaLink {
        AgendaLink(id: target, label: target, kind: kind, target: target)
    }

    static let tree = [
        item("ship", priority: .high),
        item("ship-1", parent: "ship"),
        item("ship-2", parent: "ship", status: .done),
        item("call"),
        item("deck", horizon: .thisWeek),
        item("deck-1", parent: "deck", horizon: .thisWeek),
        item("tax", horizon: .later),
    ]

    static func fleet(
        _ items: [AgendaItem]? = tree,
        alphaTail: String = "a0",
        betaLocal: Bool = false,
        permissions: [PermissionPrompt] = [],
        decisions: [DecisionCard] = [],
        reviewItems: [ReviewQueueItem] = [],
        approvals: ApprovalsSummary? = nil,
        security: SnapshotSecurityPolicy = .defaultPolicy,
        generatedAt: Double = 1_000
    ) -> DeskSnapshot {
        F.snapshot(
            [
                F.space("alpha", number: 1, feed: F.feed("alpha", tail: alphaTail), updatedAt: generatedAt),
                F.space("beta", number: 2, feed: F.feed("beta"), local: betaLocal, updatedAt: generatedAt),
            ],
            decisions: decisions,
            permissions: permissions,
            reviewQueue: .recomputed(items: reviewItems),
            generatedAt: generatedAt,
            security: security
        )
        .replacing(agenda: items.map { AgendaSummary(items: $0) }, approvals: approvals)
    }

    static func store(_ snapshot: DeskSnapshot) -> DeskStore {
        let store = F.makeStore()
        store.setPairedForTesting(true)
        store.handleSnapshotEvent(.snapshot(snapshot))
        return store
    }

    static let path = "/api/agenda/items"

    static func answer(_ item: AgendaItem) throws -> String {
        let json = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        return #"{"ok":true,"item":\#(json)}"#
    }

    // MARK: - Decoding

    private static let wire = #"""
    {"version":2,"openObjectiveCount":9,"openSubtaskCount":9,"truncated":true,"items":[
      {"id":"agd-1","parentId":null,"kind":"objective","title":"Ship it","subtitle":"Today","detailsMarkdown":null,
       "hasDetails":true,"status":"in_progress","horizon":"this_week","priority":"high","rank":3,"owner":"agent",
       "curator":"athena","spaceId":"w-alpha","spaceLabel":"ALPHA","sourceRef":"linear:JND-215",
       "links":[{"id":"l1","label":"Issue","kind":"linear","target":"JND-215"},
                {"id":"l2","label":"New","kind":"hologram","target":"x"}],
       "userEditedAt":"2026-12-30T09:00:00.000Z","dismissedAt":null,"local":false,
       "createdAt":"2026-12-29T09:00:00.000Z","updatedAt":"2026-12-30T09:00:00.000Z"},
      {"id":"broken"},
      {"id":"agd-2","parentId":"agd-1","title":"Odd","status":"levitating","horizon":"someday","priority":"max","links":[]}
    ]}
    """#

    @Test("Every field is read; an unreadable item or link and unknown words cost nothing else")
    func decoding() throws {
        let summary = try JSONDecoder().decode(AgendaSummary.self, from: Data(Self.wire.utf8))
        #expect(summary.items.map(\.id) == ["agd-1", "agd-2"])
        #expect(summary.truncated)
        #expect(summary.openObjectiveCount == 1 && summary.openSubtaskCount == 1, "counted from what is there")
        let ship = summary.items[0]
        #expect(ship.isObjective && ship.hasDetails && ship.detailsMarkdown == nil)
        #expect(ship.status == .inProgress && ship.horizon == .thisWeek && ship.priority == .high && ship.rank == 3)
        #expect(ship.userEditedAt == "2026-12-30T09:00:00.000Z")
        #expect(ship.sourceRef == "linear:JND-215" && ship.spaceId == "w-alpha" && ship.spaceLabel == "ALPHA")
        #expect(ship.links.map(\.id) == ["l1"])
        let odd = summary.items[1]
        #expect(odd.status == .open && odd.horizon == .later && odd.priority == .normal)
        #expect(odd.local, "an item that does not say whether it is private counts as private")
    }

    @Test("A snapshot without an agenda, or with one of another version, decodes and has none")
    func snapshotCompatibility() throws {
        func decode(_ agenda: Any?) throws -> DeskSnapshot {
            var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.fleet(nil))) as? [String: Any])
            json["agenda"] = agenda
            return try JSONDecoder().decode(DeskSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        }
        #expect(try decode(nil).agenda == nil)
        #expect(try decode(["version": 3, "items": []]).agenda == nil)
        #expect(try decode(["version": 2, "items": []]).agenda == AgendaSummary(items: []))
        let round = try JSONDecoder().decode(DeskSnapshot.self, from: JSONEncoder().encode(Self.fleet()))
        #expect(round.agenda == AgendaSummary(items: Self.tree))
    }

    @Test("A delta changes, keeps or clears the agenda")
    func deltas() throws {
        func apply(_ agenda: String) throws -> AgendaSummary? {
            let json = #"{"type":"snapshot_delta","baseSeq":1,"seq":2,"generatedAt":2000\#(agenda)}"#
            guard case .snapshotDelta(let delta) = try JSONDecoder().decode(DeskPushMessage.self, from: Data(json.utf8)) else {
                Issue.record("not a delta")
                return nil
            }
            let again = try JSONDecoder().decode(SnapshotDelta.self, from: JSONEncoder().encode(delta))
            #expect(again == delta)
            return Self.fleet().applying(delta: delta).agenda
        }
        #expect(try apply("") == AgendaSummary(items: Self.tree))
        #expect(try apply(#","agenda":\#(Self.wire)"#)?.items.map(\.id) == ["agd-1", "agd-2"])
        #expect(try apply(#","agenda":null"#) == nil)
        #expect(try apply(#","agenda":{"version":9}"#) == nil, "one it cannot read must not cost the whole delta")
        #expect(Self.fleet().replacingFeed(forSpaceKey: "alpha", feed: []).agenda == AgendaSummary(items: Self.tree))
    }

    @Test("A web link opens only as a web page", arguments: [
        (AgendaLink.Kind.linear, "jnd-215", "https://linear.app/issue/JND-215" as String?),
        (.linear, "https://linear.app/flora/issue/JND-1", "https://linear.app/flora/issue/JND-1"),
        (.url, "https://example.com/a", "https://example.com/a"),
        (.url, "javascript:alert(1)", nil),
        (.url, "file:///etc/passwd", nil),
        (.url, "JND-215", nil),
        (.file, "/Users/demo/a.md", nil),
        (.space, "w-alpha", nil),
    ])
    func webLinks(kind: AgendaLink.Kind, target: String, expected: String?) {
        #expect(Self.link(kind, target).webURL?.absoluteString == expected)
    }

    // MARK: - What the sections show

    @Test("Today holds today's objectives with their sub-tasks; this week and later stand apart")
    func partition() {
        let agenda = Self.store(Self.fleet()).chrome.agenda
        #expect(agenda.todayObjectives.map(\.id) == ["ship", "call"], "in the server's order")
        #expect(agenda.todayObjectives[0].subtasks.map(\.id) == ["ship-1", "ship-2"])
        #expect(agenda.todayObjectives[0].doneCount == 1)
        #expect(agenda.upcomingObjectives.map(\.id) == ["deck", "tax"])
        #expect(agenda.upcomingObjectives[0].subtasks.map(\.id) == ["deck-1"])
        #expect(agenda.agendaItem(id: "deck-1")?.parentId == "deck")
        #expect(agenda.agendaItem(id: "gone") == nil)
    }

    @Test("Done, snoozed and dismissed objectives are gone, and a sub-task without its objective is not shown")
    func finished() {
        let agenda = Self.store(Self.fleet([
            Self.item("done", status: .done),
            Self.item("snoozed", status: .snoozed),
            Self.item("dismissed", dismissedAt: "2026-12-30T10:00:00.000Z"),
            Self.item("orphan", parent: "nobody"),
            Self.item("left", status: .waiting),
            Self.item("left-1", parent: "left", dismissedAt: "2026-12-30T10:00:00.000Z"),
        ])).chrome.agenda
        #expect(agenda.objectives == [AgendaObjective(item: Self.item("left", status: .waiting))])
    }

    @Test("Needs You counts permissions, decisions and open approvals, and never a task")
    func needsYou() {
        let approvals = ApprovalsSummary(items: [
            DeferredApprovalsTests.item("a"), DeferredApprovalsTests.item("b", status: .succeeded),
        ])
        let urgent = [
            AgendaRailIsolationTests.review("ship", priority: .high),
            AgendaRailIsolationTests.review("agy", priority: .high, source: "auto_blocker"),
        ]
        let quiet = Self.store(Self.fleet(reviewItems: urgent))
        #expect(quiet.chrome.queue.needsYouCount == 0)
        #expect(quiet.chrome.agenda.hasNoInterrupts)
        #expect(quiet.chrome.agenda.todayObjectives.first?.item.priority == .high)

        let busy = Self.store(Self.fleet(
            permissions: [F.permission("p1", spaceKey: "beta")], decisions: [F.decision("d1", spaceKey: "beta")],
            reviewItems: urgent, approvals: approvals
        ))
        #expect(busy.chrome.queue.needsYouCount == 3)
        #expect(busy.chrome.queue.openApprovalCount == 1)
    }

    @Test("With Agenda v2 only what the server found by itself is left of the review queue")
    func reviewItems() {
        let items = [
            AgendaRailIsolationTests.review("ship", priority: .high),
            AgendaRailIsolationTests.review("agy", source: "auto_blocker"),
        ]
        #expect(Self.store(Self.fleet(reviewItems: items)).chrome.agenda.todayReviewItems.map(\.id) == ["agy"])
    }

    @Test("An older server's tasks all stand in Today, high priority first")
    func olderServer() {
        let store = Self.store(Self.fleet(nil, reviewItems: [
            AgendaRailIsolationTests.review("normal"),
            AgendaRailIsolationTests.review("urgent", priority: .high),
        ]))
        let agenda = store.chrome.agenda
        #expect(agenda.objectives == nil)
        #expect(agenda.todayReviewItems.map(\.id) == ["urgent", "normal"])
        #expect(agenda.upcomingObjectives.isEmpty)
        #expect(store.chrome.queue.needsYouCount == 0)
    }

    // MARK: - Privacy lock

    private static let guarded = [
        item("public", links: [link(.file, "/Users/demo/plan.md"), link(.url, "https://example.com"), link(.space, "w-alpha")]),
        item("public-1", parent: "public"),
        item("public-2", parent: "public", local: true),
        item("marked", local: true),
        item("marked-1", parent: "marked"),
        item("in-private-space", spaceId: "w-beta"),
        item("links-private-space", links: [link(.space, "w-beta")]),
        item("links-private-space-1", parent: "links-private-space"),
        item("in-closed-space", spaceId: "w-gone"),
        item("in-public-space", spaceId: "w-alpha"),
    ]

    @Test("Locked: private items, sub-tasks of hidden objectives and file links are gone, and the counts say nothing")
    func lock() throws {
        let snapshot = Self.fleet(Self.guarded, betaLocal: true)
        let locked = try #require(DeskStore.redactedSnapshotForLockedState(snapshot).agenda)
        #expect(locked.items.map(\.id) == ["public", "public-1", "in-public-space"])
        #expect(locked.items[0].links.map(\.kind) == [.url, .space])
        #expect(locked.openObjectiveCount == 2 && locked.openSubtaskCount == 1)

        let cut = AgendaSummary(items: Self.guarded, truncated: true)
        #expect(!cut.redacted(publicWorkspaceIds: ["w-alpha"]).truncated)

        // The view's slice filters again, whatever snapshot it is given.
        let store = F.makeStore()
        store.handleSnapshotEvent(.snapshot(snapshot))
        #expect(!store.canAccessLocalSpaces)
        #expect(store.chrome.agenda.objectives?.map(\.id) == ["public", "in-public-space"])
        #expect(store.chrome.agenda.todayObjectives[0].subtasks.map(\.id) == ["public-1"])
        store.setPairedForTesting(true)
        #expect(store.chrome.agenda.objectives?.count == 6)
    }

    @Test("A copy from an item is private when the item is, or its Space is private or unknown")
    func copies() {
        let store = Self.store(Self.fleet(betaLocal: true))
        #expect(!store.isPrivate(Self.item("a")))
        #expect(!store.isPrivate(Self.item("a", spaceId: "w-alpha")))
        #expect(store.isPrivate(Self.item("a", local: true)))
        #expect(store.isPrivate(Self.item("a", spaceId: "w-beta")))
        #expect(store.isPrivate(Self.item("a", spaceId: "w-gone")))
        #expect(store.isPrivate(Self.item("a", parent: "gone")), "its objective may be a private one")
    }

    @Test("What a lock hides is what counts as private, for every item")
    func oneRule() throws {
        let snapshot = Self.fleet(Self.guarded, betaLocal: true)
        let store = Self.store(snapshot)
        let shown = try #require(DeskStore.redactedSnapshotForLockedState(snapshot).agenda).items.map(\.id)
        #expect(Self.guarded.filter { !store.isPrivate($0) }.map(\.id) == shown)
    }

    // MARK: - Isolation

    @Test("Feed text never re-runs the Agenda, and an agenda change re-runs it once without touching the badge")
    func isolation() {
        let store = Self.store(Self.fleet())
        func fired(_ snapshot: DeskSnapshot) -> [String] {
            let probe = ObservationProbe()
            probe.track("rail") { AgendaRailIsolationTests.railBodyRead(store) }
            probe.track("badge") { _ = store.chrome.queue.needsYouCount }
            store.handleSnapshotEvent(.snapshot(snapshot))
            return probe.firedNames
        }
        for tick in 1...6 {
            #expect(fired(Self.fleet(alphaTail: "streamed \(tick)", generatedAt: 1_000 + Double(tick))) == [])
        }
        #expect(fired(Self.fleet([Self.item("new", priority: .high)], alphaTail: "streamed 6", generatedAt: 1_100)) == ["rail"])
        #expect(store.chrome.agenda.todayObjectives.map(\.id) == ["new"])
    }

    // MARK: - Edits

    @Test("A checked sub-task stays checked while the feed streams, and the server's answer stands after it")
    func toggleHolds() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet())
        let path = "\(Self.path)/ship-1"
        func subtask() -> AgendaItem? { store.chrome.agenda.agendaItem(id: "ship-1") }
        server.holdNext(path)
        let toggle = Task { await store.toggleAgendaItem(Self.tree[1]) }
        #expect(await server.waitForHeld(path))
        #expect(subtask()?.isDone == true, "shown before the server answers")
        #expect(store.chrome.agenda.todayObjectives[0].doneCount == 2)

        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "a1", generatedAt: 1_100)))
        #expect(store.snapshot.spaces[0].feed.last?.text == "a1")
        #expect(subtask()?.isDone == true, "a snapshot from before the answer must not uncheck it")

        server.release(path, json: try Self.answer(Self.item("ship-1", parent: "ship", status: .done, updatedAt: "2026-12-30T11:00:00.000Z")))
        #expect(await toggle.value)
        #expect(subtask()?.isDone == true)
        #expect(subtask()?.updatedAt == "2026-12-30T11:00:00.000Z")
        let sent = try #require(server.requests(to: path).first)
        #expect(sent.httpMethod == "PATCH")
        #expect(sent.httpBody.map { String(decoding: $0, as: UTF8.self) } == #"{"status":"done"}"#)
    }

    @Test("A refused or lost edit is taken back and says why, and leaves another edit alone", arguments: [true, false])
    func rollback(isRefusal: Bool) async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet())
        let (call, ship) = ("\(Self.path)/call", "\(Self.path)/ship")
        server.holdNext(call)
        server.holdNext(ship)
        let failing = Task { await store.updateAgendaItem(Self.tree[3], AgendaItemPatch(title: "Renamed", horizon: .later)) }
        let pending = Task { await store.updateAgendaItem(Self.tree[0], AgendaItemPatch(priority: .normal)) }
        #expect(await server.waitForHeld(call))
        #expect(await server.waitForHeld(ship))
        #expect(store.chrome.agenda.upcomingObjectives.contains { $0.item.title == "Renamed" })

        if isRefusal {
            server.release(call, json: #"{"ok":false,"locked":true,"error":"Unlock first."}"#, status: 403)
        } else {
            server.release(call, with: nil)
        }
        #expect(await failing.value == false)
        #expect(store.toast?.isError == true)
        if isRefusal { #expect(store.toast?.message == "Unlock first.") }
        #expect(store.chrome.agenda.agendaItem(id: "call") == Self.tree[3])
        #expect(store.chrome.agenda.agendaItem(id: "ship")?.priority == .normal, "the other edit is still on its way")

        server.release(ship, with: nil)
        #expect(await pending.value == false)
        #expect(store.chrome.agenda.objectives == AgendaObjective.tree(of: AgendaSummary(items: Self.tree)))
    }

    @Test("Quick-add shows at once, never twice, and takes the server's item")
    func quickAdd() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet())
        func titles() -> [String] { store.chrome.agenda.todayObjectives.map(\.item.title) }
        server.holdNext(Self.path)
        let add = Task { await store.addAgendaItem(title: "  Buy coffee ") }
        #expect(await server.waitForHeld(Self.path))
        #expect(titles() == ["Title ship", "Title call", "Buy coffee"])
        let draft = try #require(store.chrome.agenda.todayObjectives.last?.item)
        #expect(draft.isPending)
        #expect(await store.toggleAgendaItem(draft) == false, "the server does not know it yet")

        let created = AgendaItem(id: "agd-9", title: "Buy coffee", updatedAt: "2026-12-30T11:00:00.000Z")
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.tree + [created], generatedAt: 1_100)))
        #expect(titles() == ["Title ship", "Title call", "Buy coffee"], "the snapshot came before the answer")

        server.release(Self.path, json: try Self.answer(created), status: 201)
        #expect(await add.value)
        #expect(store.chrome.agenda.todayObjectives.map(\.id) == ["ship", "call", "agd-9"])
        let body = try #require(server.requests(to: Self.path).first?.httpBody)
        #expect(try JSONSerialization.jsonObject(with: body) as? [String: String] == ["title": "Buy coffee", "horizon": "today"])
        #expect(await store.addAgendaItem(title: "   ") == false)
    }

    @Test("A sub-task joins its objective")
    func addSubtask() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet())
        let created = Self.item("ship-3", parent: "ship")
        server.setAnswer(Data(try Self.answer(created).utf8), status: 201, for: Self.path)
        #expect(await store.addAgendaItem(title: "Title ship-3", under: Self.tree[0]))
        #expect(store.chrome.agenda.todayObjectives[0].subtasks.map(\.id) == ["ship-1", "ship-2", "ship-3"])
        let body = try #require(server.requests(to: Self.path).first?.httpBody)
        #expect(try JSONSerialization.jsonObject(with: body) as? [String: String] == ["title": "Title ship-3", "parent": "ship"])
    }

    @Test("An older server gets a review task instead, and no sub-task")
    func quickAddOnOlderServer() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet(nil))
        await store.addAgendaItem(title: "Buy coffee")
        #expect(server.requests(to: "/api/review-queue").map(\.httpMethod) == ["POST"])
        #expect(await store.addAgendaItem(title: "Step", under: Self.tree[0]) == false)
        #expect(server.requests(to: Self.path).isEmpty)
    }

    @Test("Dismissing an objective takes its sub-tasks along")
    func dismiss() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet())
        #expect(await store.dismissAgendaItem(Self.tree[0]))
        #expect(store.chrome.agenda.todayObjectives.map(\.id) == ["call"])
        #expect(store.snapshot.agenda?.items.contains { $0.parentId == "ship" } == false)
        #expect(server.requests(to: "\(Self.path)/ship").map(\.httpMethod) == ["DELETE"])
    }

    @Test("Details are fetched on demand and never kept in the snapshot")
    func details() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet())
        var full = Self.tree[0]
        full.detailsMarkdown = "# Plan"
        server.setAnswer(Data(try Self.answer(full).utf8), for: "\(Self.path)/ship")
        #expect(await store.loadAgendaDetails(of: Self.tree[0])?.detailsMarkdown == "# Plan")
        #expect(server.requests(to: "\(Self.path)/ship").map(\.httpMethod) == ["GET"])

        #expect(await store.updateAgendaItem(Self.tree[0], AgendaItemPatch(priority: .high)))
        #expect(store.snapshot.agenda?.items.allSatisfy { $0.detailsMarkdown == nil } == true)

        server.setAnswer(Data(#"{"ok":false,"error":"Agenda item not found."}"#.utf8), status: 404, for: "\(Self.path)/call")
        #expect(await store.loadAgendaDetails(of: Self.tree[3]) == nil)
        #expect(store.toast?.isError != true, "a missing detail says so in the sheet, not over it")
    }

    @Test("An answer that comes after a newer snapshot changes nothing")
    func lateAnswer() {
        let newer = AgendaSummary(items: [Self.item("a", status: .done, updatedAt: "2026-12-30T12:00:00.000Z")])
        let edit = PendingAgendaEdits.Edit.patch(id: "a", AgendaItemPatch(status: .open))
        #expect(edit.settled(in: newer, with: Self.item("a", updatedAt: "2026-12-30T11:00:00.000Z")) == newer)
    }

    @Test("An item dismissed while its change was on its way does not come back with the answer")
    func dismissedMeanwhile() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet())
        let path = "\(Self.path)/call"
        server.holdNext(path)
        let change = Task { await store.updateAgendaItem(Self.tree[3], AgendaItemPatch(priority: .high)) }
        #expect(await server.waitForHeld(path))
        #expect(await store.dismissAgendaItem(Self.tree[3]))
        server.release(path, json: try Self.answer(Self.item("call", priority: .high, updatedAt: "2026-12-30T11:00:00.000Z")))
        _ = await change.value
        #expect(store.chrome.agenda.agendaItem(id: "call") == nil)
        #expect(store.snapshot.agenda?.items.contains { $0.id == "call" } == false)
    }

    @Test("An answer that arrives after a lock puts nothing private into the locked snapshot")
    func answerAfterLock() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet(
            Self.guarded, betaLocal: true, security: SnapshotSecurityPolicy(localLockMode: .timeout15m, requireBiometricStepUp: false)
        ))
        let path = "\(Self.path)/public"
        server.holdNext(path)
        let change = Task { await store.updateAgendaItem(Self.guarded[0], AgendaItemPatch(priority: .high)) }
        #expect(await server.waitForHeld(path))
        #expect(store.localLockMode == .timeout15m)
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        let locked = try #require(store.snapshot.agenda)
        server.release(path, json: try Self.answer(Self.guarded[0]))
        _ = await change.value
        #expect(locked.items.map(\.id) == ["public", "public-1", "in-public-space"])
        #expect(store.snapshot.agenda == locked)
        #expect(store.chrome.agenda.agendaItem(id: "public")?.links.contains { $0.kind == .file } == false)
        await store.snapshotStream.stop()
    }

    @Test("An edit made after a lock brings back nothing that the lock took away")
    func editWhileLocked() async throws {
        let security = SnapshotSecurityPolicy(localLockMode: .timeout15m, requireBiometricStepUp: false)
        let fleet = Self.fleet(Self.guarded, betaLocal: true, security: security)
        let (store, server) = try await HeldTransport.makeStore(applying: fleet)
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        let locked = try #require(store.snapshot.agenda)
        let shown = try #require(store.chrome.agenda.agendaItem(id: "public"))
        let path = "\(Self.path)/public"

        func edit(answer: AgendaItem) async throws {
            server.holdNext(path)
            let change = Task { await store.updateAgendaItem(shown, AgendaItemPatch(priority: .high)) }
            #expect(await server.waitForHeld(path))
            server.release(path, json: try Self.answer(answer))
            #expect(await change.value)
        }
        var changed = Self.guarded[0]
        changed.priority = .high
        try await edit(answer: changed)
        #expect(store.snapshot.agenda?.items.map(\.id) == locked.items.map(\.id))
        #expect(store.snapshot.agenda?.items.first?.priority == .high, "the edit itself stands")
        #expect(store.snapshot.agenda?.items.contains { $0.links.contains { $0.kind == .file } } == false)

        try await edit(answer: Self.item("public", local: true))
        #expect(store.snapshot.agenda?.items.map(\.id) == ["in-public-space"], "private by now, and its sub-task with it")

        // What the server sends next is its own answer to what this device may see.
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.guarded, betaLocal: true, security: security, generatedAt: 1_100)))
        try await edit(answer: changed)
        #expect(store.snapshot.agenda?.items.first?.links == changed.links)
        await store.snapshotStream.stop()
    }

    @Test("A title is trimmed, and an empty one is never sent")
    func renames() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet())
        let path = "\(Self.path)/call"
        #expect(await store.updateAgendaItem(Self.tree[3], AgendaItemPatch(title: " \n ")) == false)
        #expect(server.requests(to: path).isEmpty)
        server.holdNext(path)
        let rename = Task { await store.updateAgendaItem(Self.tree[3], AgendaItemPatch(title: " Call them ")) }
        #expect(await server.waitForHeld(path))
        #expect(store.chrome.agenda.agendaItem(id: "call")?.title == "Call them")
        server.release(path, json: try Self.answer(Self.tree[3]))
        _ = await rename.value
        await store.snapshotStream.stop()
    }

    @Test("Details asked for before a lock are dropped when they come after it")
    func detailsAfterLock() async throws {
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet(
            Self.guarded, betaLocal: true, security: SnapshotSecurityPolicy(localLockMode: .timeout15m, requireBiometricStepUp: false)
        ))
        let path = "\(Self.path)/public"
        server.holdNext(path)
        let load = Task { await store.loadAgendaDetails(of: Self.guarded[0]) }
        #expect(await server.waitForHeld(path))
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        var full = Self.guarded[0]
        full.detailsMarkdown = "Private by now"
        server.release(path, json: try Self.answer(full))
        #expect(await load.value == nil)
        await store.snapshotStream.stop()
    }

    @Test("Details asked for after a lock follow the lock's rule until the server's next snapshot")
    func detailsWhileLocked() async throws {
        let security = SnapshotSecurityPolicy(localLockMode: .timeout15m, requireBiometricStepUp: false)
        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet(Self.guarded, betaLocal: true, security: security))
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        let shown = try #require(store.chrome.agenda.agendaItem(id: "public"))
        let path = "\(Self.path)/public"

        func details(answer: AgendaItem) async throws -> AgendaItem? {
            var full = answer
            full.detailsMarkdown = "The details"
            server.holdNext(path)
            let load = Task { await store.loadAgendaDetails(of: shown) }
            #expect(await server.waitForHeld(path))
            server.release(path, json: try Self.answer(full))
            return await load.value
        }
        let clean = try await details(answer: Self.guarded[0])
        #expect(clean?.detailsMarkdown == "The details")
        #expect(clean?.links.contains { $0.kind == .file } == false)
        #expect(try await details(answer: Self.item("public", local: true)) == nil, "private by now")
        #expect(try await details(answer: Self.item("public", spaceId: "w-beta")) == nil, "in a private Space by now")

        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.guarded, betaLocal: true, security: security, generatedAt: 1_100)))
        #expect(try await details(answer: Self.item("public", local: true))?.detailsMarkdown == "The details", "the server decides again")
        await store.snapshotStream.stop()
    }

    @Test("Two new objectives with one title both show, and a sub-task takes no sub-task")
    func twins() async throws {
        let summary = AgendaSummary(items: Self.tree)
        var pending = PendingAgendaEdits()
        for id in ["pending-1", "pending-2"] {
            _ = pending.begin(.add(AgendaItem(id: id, title: "Buy coffee"), knownIds: Set(Self.tree.map(\.id))))
        }
        #expect(pending.applied(to: summary).items.suffix(2).map(\.id) == ["pending-1", "pending-2"])

        let (store, server) = try await HeldTransport.makeStore(applying: Self.fleet())
        #expect(await store.addAgendaItem(title: "Deeper", under: Self.tree[1]) == false)
        #expect(server.requests(to: Self.path).isEmpty)
    }

    @Test("While locked, a Space that closes takes its items off the Agenda")
    func spaceClosesWhileLocked() {
        let store = F.makeStore()
        let items = [Self.item("a", spaceId: "w-alpha"), Self.item("b", spaceId: "w-beta")]
        store.handleSnapshotEvent(.snapshot(Self.fleet(items)))
        #expect(!store.canAccessLocalSpaces)
        #expect(store.chrome.agenda.objectives?.map(\.id) == ["a", "b"])
        let alone = F.snapshot([F.space("alpha", number: 1, feed: F.feed("alpha"), updatedAt: 1_100)], generatedAt: 1_100)
        store.handleSnapshotEvent(.snapshot(alone.replacing(agenda: AgendaSummary(items: items), approvals: nil)))
        #expect(store.chrome.agenda.objectives?.map(\.id) == ["a"])
    }
}
