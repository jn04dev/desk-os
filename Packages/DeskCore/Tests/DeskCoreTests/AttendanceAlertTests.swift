import Foundation
import Testing
@testable import DeskCore

/// Alerts of the iPhone while somebody is at the Mac, and taking alerts back (JND-146).
@Suite("Attendance and alerts (JND-146)")
@MainActor
struct AttendanceAlertTests {
    typealias F = DeskChromeStateTests

    nonisolated static let start = Date(timeIntervalSince1970: 1_797_000_000)

    /// BETA is blocked with a prompt and OMEGA has an open decision, unless told otherwise.
    static func fleet(
        macActive: Bool?,
        prompt: String? = "p1",
        decision: Bool = true,
        betaBlocked: Bool = true,
        betaLocal: Bool = false,
        settled: [SettledSpace] = [],
        generatedAt: Double = 1_000
    ) -> DeskSnapshot {
        let beta = F.space(
            "beta", number: 2, status: betaBlocked ? .blocked : .working, feed: [],
            blockedCount: betaBlocked ? 1 : 0, blockedSince: "2026-12-16T09:30:00Z", local: betaLocal
        )
        return F.snapshot(
            [beta, F.space("omega", number: 5, feed: [], openDecisionCount: 1)],
            decisions: decision ? [F.decision("d1", spaceKey: "omega")] : [],
            permissions: prompt.map { [Self.prompt($0)] } ?? [],
            generatedAt: generatedAt
        ).replacing(
            inbox: SpaceInboxSummary(pinnedWorkspaceIds: [], settled: settled, calendarRevision: 1),
            attendance: macActive.map { AttendanceSummary(macActive: $0) }
        )
    }

    static func prompt(_ id: String) -> PermissionPrompt {
        PermissionPrompt(
            id: id, spaceKey: "beta", spaceLabel: "BETA", paneId: "w-beta:p1", agent: .claude,
            promptText: "Deploy the secret thing?", kind: .approval, detectedAt: 1, local: false, options: nil, allowOther: true
        )
    }

    // MARK: - The wire

    @Test("Attendance is read, changed by a delta and kept by the copies; an old server has none")
    func wire() throws {
        let base = Self.fleet(macActive: false)
        let delta = try JSONDecoder().decode(SnapshotDelta.self, from: Data(#"{"type":"snapshot_delta","baseSeq":1,"seq":2,"generatedAt":2,"attendance":{"macActive":true}}"#.utf8))
        #expect(try JSONDecoder().decode(SnapshotDelta.self, from: JSONEncoder().encode(delta)) == delta)
        let next = base.applying(delta: delta)
        #expect(next.attendance?.macActive == true)
        #expect(next.applying(delta: SnapshotDelta(baseSeq: 2, seq: 3, generatedAt: 3)).attendance == next.attendance)
        #expect(next.replacingFeed(forSpaceKey: "beta", feed: []).attendance == next.attendance)
        #expect(DeskStore.redactedSnapshotForLockedState(next).attendance == next.attendance)
        #expect(try JSONDecoder().decode(DeskSnapshot.self, from: JSONEncoder().encode(next)).attendance == next.attendance)
        #expect(Self.fleet(macActive: nil).attendance == nil)
    }

    // MARK: - Holding

    @Test("While somebody is at the Mac an alert waits, and it rings once when that person leaves")
    func holdsThenRings() {
        var delivery = DeskAlertDelivery()
        let held = delivery.ingest(Self.fleet(macActive: true), holds: true, now: Self.start)
        #expect(held.ring.isEmpty)
        #expect(held.ringLater?.names == ["decision.d1", "blocked.beta.p1"])
        #expect(delivery.isHolding)

        let rung = delivery.ingest(Self.fleet(macActive: false), holds: true, now: Self.start + 20)
        #expect(rung.ring.names == ["decision.d1", "blocked.beta.p1"] && rung.ringLater?.isEmpty == true)
        #expect(!delivery.isHolding)
        #expect(delivery.ingest(Self.fleet(macActive: false), holds: true, now: Self.start + 21).ring.isEmpty)
        // Somebody comes back: what already rang stays as it is.
        #expect(delivery.ingest(Self.fleet(macActive: true), holds: true, now: Self.start + 30).ringLater == nil)
    }

    @Test("Rings at once when nobody is at the Mac, when the server does not say, and on the Mac itself")
    func failsOpen() {
        for (macActive, holds) in [(false, true), (nil, true), (true, false)] as [(Bool?, Bool)] {
            var delivery = DeskAlertDelivery()
            let step = delivery.ingest(Self.fleet(macActive: macActive), holds: holds, now: Self.start)
            #expect(step.ring.names.count == 2 && step.ringLater == nil && !delivery.isHolding)
        }
    }

    @Test("What was answered at the Mac never rings on the phone")
    func resolvedWhileHeld() {
        var delivery = DeskAlertDelivery()
        _ = delivery.ingest(Self.fleet(macActive: true), holds: true, now: Self.start)
        let step = delivery.ingest(Self.fleet(macActive: true, prompt: nil, betaBlocked: false), holds: true, now: Self.start + 5)
        #expect(step.ringLater?.names == ["decision.d1"])
        #expect(step.openNames == ["decision.d1"])
        let last = delivery.ingest(Self.fleet(macActive: true, prompt: nil, decision: false, betaBlocked: false), holds: true, now: Self.start + 6)
        #expect(last.openNames == [] && !delivery.isHolding)
        #expect(delivery.ingest(Self.fleet(macActive: false, prompt: nil, decision: false, betaBlocked: false), holds: true, now: Self.start + 9).ring.isEmpty)
    }

    @Test("The wait is put off only now and then, and an alert that rang by itself does not ring twice")
    func renewsAndRunsOut() {
        var delivery = DeskAlertDelivery()
        let snap = Self.fleet(macActive: true)
        _ = delivery.ingest(snap, holds: true, now: Self.start)
        #expect(delivery.ingest(snap, holds: true, now: Self.start + 10).ringLater == nil)
        #expect(delivery.ingest(snap, holds: true, now: Self.start + 60).ringLater?.names.count == 2)
        // The phone slept, so nothing put the wait off again and iOS showed both.
        let late = Self.start + 60 + DeskAlertDelivery.failOpenDelay
        #expect(!delivery.isHolding(at: late))
        let after = delivery.ingest(Self.fleet(macActive: true, prompt: "p2"), holds: true, now: late)
        #expect(after.ringLater?.names == ["blocked.beta.p2"] && after.ring.isEmpty)
        #expect(delivery.ingest(Self.fleet(macActive: false, prompt: "p2"), holds: true, now: late + 5).ring.names == ["blocked.beta.p2"])
    }

    @Test("An alert whose time is up is left to iOS, which may show it a moment late")
    func timeIsUp() {
        for macActive in [true, false] {
            var delivery = DeskAlertDelivery()
            _ = delivery.ingest(Self.fleet(macActive: true), holds: true, now: Self.start)
            let step = delivery.ingest(Self.fleet(macActive: macActive), holds: true, now: Self.start + DeskAlertDelivery.failOpenDelay)
            #expect(step.ringLater == nil && step.ring.isEmpty)
        }
    }

    @Test("A Space that turned private while its alert waited is announced without a word of it")
    func privateWhileHeld() throws {
        var delivery = DeskAlertDelivery()
        _ = delivery.ingest(Self.fleet(macActive: true, decision: false), holds: true, now: Self.start)
        let step = delivery.ingest(Self.fleet(macActive: true, decision: false, betaLocal: true), holds: true, now: Self.start + 1)
        #expect(step.ringLater?.names == ["blocked.beta"] && step.openNames == ["blocked.beta"])
        let rung = delivery.ingest(Self.fleet(macActive: false, decision: false, betaLocal: true), holds: true, now: Self.start + 2).ring
        let blocked = try #require(rung.newBlockers.first)
        #expect(blocked.prompt == nil && blocked.space.label == "Private Space")
    }

    // MARK: - Taking back

    @Test("Says which alerts are still open, once per change, and says nothing while the server is away")
    func openNames() {
        var delivery = DeskAlertDelivery()
        func names(_ snap: DeskSnapshot) -> Set<String>? { delivery.ingest(snap, holds: false, now: Self.start).openNames }
        #expect(names(Self.fleet(macActive: nil, prompt: nil)) == ["decision.d1", "blocked.beta"])
        #expect(names(Self.fleet(macActive: nil, prompt: nil)) == nil)
        // The first alert was about the Space. It stands for the prompt that is read a moment later.
        #expect(names(Self.fleet(macActive: nil)) == ["decision.d1", "blocked.beta", "blocked.beta.p1"])
        #expect(names(.empty) == nil)
        #expect(names(Self.fleet(macActive: nil, prompt: nil, decision: false, betaBlocked: false)) == [])
    }

    @Test("Settling a Space takes its alerts back, and an alert that never rang rings when the Space returns")
    func settled() {
        var delivery = DeskAlertDelivery()
        let away = [SettledSpace(workspaceId: "w-beta", spaceKey: "beta", outcome: .paused, settledAt: "2026-12-16T10:00:00Z", entryId: "e")]
        #expect(delivery.ingest(Self.fleet(macActive: true), holds: true, now: Self.start).ringLater?.names.count == 2)
        let step = delivery.ingest(Self.fleet(macActive: false, settled: away), holds: true, now: Self.start + 1)
        #expect(step.ring.names == ["decision.d1"] && step.openNames == ["decision.d1"])
        #expect(delivery.ingest(Self.fleet(macActive: false), holds: true, now: Self.start + 2).ring.names == ["blocked.beta.p1"])
    }

    @Test("Only the alerts of this app that are over are taken back")
    func staleIdentifiers() {
        let ids = ["desk.decision.d1", "desk.decision.d2", "desk.blocked.beta", "desk.update.ready", "other"]
        #expect(DeskAlertName.stale(ids, prefix: "desk.", open: ["decision.d1"]) == ["desk.decision.d2", "desk.blocked.beta"])
    }

    // MARK: - The store

    final class Phone: DeskAlertNotifier {
        var holdsAlertsWhileMacActive = true
        var log: [String] = []
        func notifyNewDecision(_ card: DecisionCard) { log.append("ring decision.\(card.id)") }
        func notifySpaceBlocked(_ space: Space, prompt: PermissionPrompt?) { log.append("ring \(space.spaceKey)") }
        func scheduleAlerts(_ alerts: DeskAlertBatch, after delay: TimeInterval) {
            log.append("in \(Int(delay)) \(alerts.names.sorted().joined(separator: " "))")
        }
        func withdrawAlerts(exceptOpen names: Set<String>) { log.append("open \(names.sorted().joined(separator: " "))") }
    }

    @Test("The store holds, rings and withdraws, and unpairing takes every alert back")
    func store() async throws {
        let phone = Phone()
        let store = try await SpaceInboxTests.store(.empty)
        store.notifier = phone
        store.handleSnapshotEvent(.snapshot(Self.fleet(macActive: true, decision: false, generatedAt: 1_100)))
        #expect(phone.log == ["open blocked.beta blocked.beta.p1", "in 180 blocked.beta.p1"])
        #expect(store.isRecheckingHeldAlerts)
        phone.log = []
        store.handleSnapshotEvent(.snapshot(Self.fleet(macActive: false, decision: false, generatedAt: 1_200)))
        #expect(phone.log == ["in 180 ", "ring beta"] && !store.isRecheckingHeldAlerts)
        phone.log = []
        store.handleSnapshotEvent(.snapshot(Self.fleet(macActive: false, prompt: nil, decision: false, betaBlocked: false, generatedAt: 1_300)))
        #expect(phone.log == ["open "])
        phone.log = []
        await store.unpair()
        #expect(phone.log == ["open "])
    }

    // MARK: - The Mac

    @Test("Somebody is at the Mac only while it is awake, unlocked, used, and able to show the alert")
    func macRule() {
        func sample(idle: TimeInterval = 5, locked: Bool = false, asleep: Bool = false, canAlert: Bool = true) -> Bool {
            MacAttendanceSample(idleSeconds: idle, isLocked: locked, isAsleep: asleep, canAlert: canAlert).isActive
        }
        #expect(sample() && sample(idle: 179))
        #expect(!sample(idle: 180) && !sample(idle: .nan) && !sample(idle: -1))
        #expect(!sample(locked: true) && !sample(asleep: true) && !sample(canAlert: false))
    }

    @Test("Reports go only to a server that knows them")
    func report() async throws {
        let transport = MockHTTPTransport()
        transport.handler = { _ in (Data(#"{"ok":true}"#.utf8), 200) }
        let store = try await SpaceInboxTests.store(Self.fleet(macActive: nil), transport: transport)
        await store.reportPresence(active: true)
        #expect(SpaceInboxTests.requests(transport, "/api/presence").isEmpty)
        store.handleSnapshotEvent(.snapshot(Self.fleet(macActive: false, generatedAt: 1_100)))
        await store.reportPresence(active: true)
        await store.reportPresence(active: false)
        let sent = SpaceInboxTests.requests(transport, "/api/presence")
        #expect(sent.count == 2 && sent[0].contains(#""state":"active""#) && sent[1].contains(#""state":"away""#))
    }
}
