import Foundation
import Testing
@testable import DeskCore

/// Desk 1.5.0 (JND-114): the rail's undo window for Allow / Approve / Deny, and the header strip's
/// quota polarity, Antigravity fallback and dynamic mini dots.
@Suite("Agenda undo window (JND-114)")
@MainActor
struct AgendaUndoQueueTests {
    @MainActor
    final class Recorder {
        var ran: [String] = []
    }

    @Test("A scheduled action runs once after its window")
    func runsAfterWindow() async {
        let queue = DeskUndoableActionQueue(delay: .milliseconds(40))
        let recorder = Recorder()
        queue.schedule(targetID: "permission:p1", label: "Allow · BETA") { recorder.ran.append("p1") }
        #expect(queue.isPending(targetID: "permission:p1"))
        #expect(queue.pending?.label == "Allow · BETA")
        #expect(recorder.ran.isEmpty, "nothing runs inside the undo window")

        #expect(await DeskChromeStateTests.waitUntil { recorder.ran == ["p1"] })
        #expect(queue.pending == nil)
        #expect(queue.committedCount == 1)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(recorder.ran == ["p1"], "runs exactly once")
    }

    @Test("Undo inside the window drops the action; it never runs")
    func cancelDropsAction() async {
        let queue = DeskUndoableActionQueue(delay: .milliseconds(40))
        let recorder = Recorder()
        queue.schedule(targetID: "decision:d1", label: "Approve · BETA") { recorder.ran.append("d1") }
        #expect(queue.cancel())
        #expect(queue.pending == nil)
        #expect(!queue.cancel(), "a second undo finds nothing")
        try? await Task.sleep(for: .milliseconds(120))
        #expect(recorder.ran.isEmpty)
        #expect(queue.committedCount == 0)
    }

    @Test("Scheduling a second action commits the first at once; commitNow runs the pending one once")
    func secondScheduleCommitsFirst() async {
        let queue = DeskUndoableActionQueue(delay: .seconds(30))
        let recorder = Recorder()
        queue.schedule(targetID: "permission:p1", label: "Allow") { recorder.ran.append("p1") }
        queue.schedule(targetID: "permission:p2", label: "Deny") { recorder.ran.append("p2") }
        #expect(queue.isPending(targetID: "permission:p2"))
        #expect(!queue.isPending(targetID: "permission:p1"))
        #expect(await DeskChromeStateTests.waitUntil { recorder.ran == ["p1"] })

        queue.commitNow()
        #expect(queue.pending == nil)
        #expect(!queue.cancel(), "a committed action can no longer be undone")
        #expect(await DeskChromeStateTests.waitUntil { recorder.ran == ["p1", "p2"] })
        queue.commitNow()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(recorder.ran == ["p1", "p2"])
        #expect(queue.committedCount == 2)
    }

    @Test("A chosen action still runs after the queue's owner lets it go (rail collapsed mid-window)")
    func actionSurvivesOwnerRelease() async {
        let recorder = Recorder()
        weak var released: DeskUndoableActionQueue?
        do {
            let committed = DeskUndoableActionQueue(delay: .seconds(30))
            committed.schedule(targetID: "permission:p1", label: "Allow") { recorder.ran.append("committed") }
            committed.commitNow()
            let timed = DeskUndoableActionQueue(delay: .milliseconds(40))
            timed.schedule(targetID: "permission:p2", label: "Deny") { recorder.ran.append("timed") }
            released = timed
        }
        #expect(await DeskChromeStateTests.waitUntil { recorder.ran.sorted() == ["committed", "timed"] })
        #expect(await DeskChromeStateTests.waitUntil { released == nil }, "the queue is freed once its window ends")
    }

    @Test("The default window is between 2.5 and 3 seconds")
    func defaultWindow() {
        #expect(DeskUndoableActionQueue.defaultDelay >= .milliseconds(2_500))
        #expect(DeskUndoableActionQueue.defaultDelay <= .seconds(3))
    }
}

@Suite("Header quota polarity and mini dots (JND-114)")
struct HeaderTelemetryFormatterTests {
    static func provider(
        _ provider: String,
        _ name: String,
        accounts: [LicensePoolAccountTelemetry]
    ) -> LicensePoolProviderTelemetry {
        LicensePoolProviderTelemetry(provider: provider, displayName: name, accounts: accounts)
    }

    static func telemetry(providers: [LicensePoolProviderTelemetry], machines: [MachineTelemetry] = []) -> FleetTelemetry {
        FleetTelemetry(
            updatedAt: 1_000,
            machines: machines,
            gcpBurst: FleetTelemetry.empty.gcpBurst,
            quotas: [],
            licences: [],
            tokenDays: [],
            weeklyTotalTokens: 0,
            ledgerReason: nil,
            audioRoute: nil,
            quotaBurn: nil,
            tokenSummary30d: nil,
            licensePool: LicensePoolTelemetry(updatedAt: 1_000, providers: providers),
            techStats: nil
        )
    }

    static func machine(_ label: String, reachable: Bool = true) -> MachineTelemetry {
        MachineTelemetry(
            label: label,
            isLocal: false,
            reachable: reachable,
            health: .ok,
            mode: nil,
            memFreeGb: nil,
            diskFreeGb: nil,
            floorGb: nil,
            load1m: nil,
            cpus: nil,
            jobs: nil,
            suites: nil,
            containers: nil,
            agents: nil,
            runningWork: [],
            error: nil,
            ageS: nil
        )
    }

    @Test("weeklyPct is percent used: 20 used shows 80 free; 90 warns; 100 is exhausted")
    func weeklyPolarity() throws {
        let cards = FleetDashboardFormatter.providerReviewCards(from: Self.telemetry(providers: [
            Self.provider("anthropic", "Claude", accounts: [
                LicensePoolAccountTelemetry(accountId: "c1", label: "Seat", ready: true, fiveHourPct: 70, weeklyPct: 20),
            ]),
            Self.provider("openai", "Codex", accounts: [
                LicensePoolAccountTelemetry(accountId: "x1", label: "Codex", ready: true, weeklyPct: 90),
            ]),
        ]))
        let claude = try #require(cards.first { $0.summary.kind == .claude })
        let codex = try #require(cards.first { $0.summary.kind == .codex })

        let claudeAvailability = try #require(FleetDashboardFormatter.providerAvailability(for: claude))
        #expect(claudeAvailability.basis == .weekly, "weekly wins over the 5h window")
        #expect(claudeAvailability.usedPct == 20)
        #expect(claudeAvailability.freePct == 80)
        #expect(!claudeAvailability.isWarning)

        let codexAvailability = try #require(FleetDashboardFormatter.providerAvailability(for: codex))
        #expect(codexAvailability.freePct == 10)
        #expect(codexAvailability.isWarning)
        #expect(!codexAvailability.isExhausted)

        #expect(FleetProviderAvailability(usedPct: 100, basis: .weekly).isExhausted)
        #expect(FleetProviderAvailability(usedPct: 140, basis: .weekly).freePct == 0, "clamped")
        #expect(FleetProviderAvailability(usedPct: -5, basis: .weekly).freePct == 100, "clamped")

        let summary = try #require(FleetDashboardFormatter.availabilitySummary(for: [claude, codex]))
        #expect(summary.providerCount == 2)
        #expect(summary.averageFreePct == 45)
        #expect(summary.worstUsedPct == 90)
        #expect(summary.isWarning)
    }

    @Test("Antigravity with only modelPct falls back to the per-model cap; nothing reported gives nil")
    func antigravityModelFallback() throws {
        let cards = FleetDashboardFormatter.providerReviewCards(from: Self.telemetry(providers: [
            Self.provider("google", "Antigravity", accounts: [
                LicensePoolAccountTelemetry(accountId: "g1", label: "AGY 1", ready: true, modelPct: 30),
                LicensePoolAccountTelemetry(accountId: "g2", label: "AGY 2", ready: true, modelPct: 50),
                LicensePoolAccountTelemetry(accountId: "g3", label: "AGY 3", ready: false, modelPct: 100),
            ]),
            Self.provider("anthropic", "Claude", accounts: [
                LicensePoolAccountTelemetry(accountId: "c1", label: "Seat", ready: true, fiveHourPct: 35),
            ]),
            Self.provider("openai", "Codex", accounts: [
                LicensePoolAccountTelemetry(accountId: "x1", label: "Codex", ready: true),
            ]),
        ]))
        let agy = try #require(cards.first { $0.summary.kind == .antigravity })
        #expect(agy.weeklyPct == nil, "the precondition: Antigravity reports no weekly window")
        let agyAvailability = try #require(FleetDashboardFormatter.providerAvailability(for: agy))
        #expect(agyAvailability.basis == .model)
        #expect(agyAvailability.usedPct == 40, "average over ready accounts only")
        #expect(agyAvailability.freePct == 60)

        let claude = try #require(cards.first { $0.summary.kind == .claude })
        let claudeAvailability = try #require(FleetDashboardFormatter.providerAvailability(for: claude))
        #expect(claudeAvailability.basis == .fiveHour)
        #expect(claudeAvailability.freePct == 65)

        let codex = try #require(cards.first { $0.summary.kind == .codex })
        #expect(FleetDashboardFormatter.providerAvailability(for: codex) == nil)

        // Every Antigravity account capped and unready: reads exhausted (0% free), never "no data".
        let exhaustedCards = FleetDashboardFormatter.providerReviewCards(from: Self.telemetry(providers: [
            Self.provider("google", "Antigravity", accounts: [
                LicensePoolAccountTelemetry(accountId: "g1", label: "AGY 1", ready: false, modelPct: 100),
                LicensePoolAccountTelemetry(accountId: "g2", label: "AGY 2", ready: false, modelPct: 100),
            ]),
        ]))
        let exhausted = try #require(exhaustedCards.first { $0.summary.kind == .antigravity })
        let exhaustedAvailability = try #require(FleetDashboardFormatter.providerAvailability(for: exhausted))
        #expect(exhaustedAvailability.basis == .model)
        #expect(exhaustedAvailability.freePct == 0)
        #expect(exhaustedAvailability.isExhausted)
        let exhaustedSummary = try #require(FleetDashboardFormatter.availabilitySummary(for: [exhausted, claude]))
        #expect(exhaustedSummary.isExhausted, "an exhausted provider drives the capsule colour")

        let primary = FleetDashboardFormatter.primaryProviderCards(cards)
        let summary = try #require(FleetDashboardFormatter.availabilitySummary(for: primary))
        #expect(summary.providerCount == 2, "Codex without data is left out, not counted as 0% or 100%")
        #expect(summary.averageFreePct == 62.5)
        #expect(summary.worstUsedPct == 40)
        #expect(FleetDashboardFormatter.availabilitySummary(for: [codex]) == nil)
    }

    @Test("Mini dots: jn, cg, iv first when present, then any other machine by label")
    func machineOrdering() {
        let machines = [
            Self.machine("office-mini-iv"),
            Self.machine("build-node-02"),
            Self.machine("Office-Mini-JN"),
            Self.machine("office-mini-cg"),
            Self.machine("alpha-box"),
            Self.machine("office-mini-cg"),
        ]
        let ordered = FleetDashboardFormatter.orderedHeaderMachines(machines)
        #expect(ordered.map(\.label) == ["Office-Mini-JN", "office-mini-cg", "office-mini-iv", "alpha-box", "build-node-02"])
        #expect(FleetDashboardFormatter.headerMachineCountLabel(ordered) == "5 hosts")

        let minis = FleetDashboardFormatter.orderedHeaderMachines([Self.machine("office-mini-cg"), Self.machine("office-mini-iv")])
        #expect(minis.map(\.label) == ["office-mini-cg", "office-mini-iv"], "a missing mini leaves no placeholder")
        #expect(FleetDashboardFormatter.headerMachineCountLabel(minis) == "2 minis")
        #expect(FleetDashboardFormatter.headerMachineCountLabel([Self.machine("office-mini-jn")]) == "1 mini")
        #expect(FleetDashboardFormatter.headerMachineCountLabel([]) == "No hosts")
    }
}
