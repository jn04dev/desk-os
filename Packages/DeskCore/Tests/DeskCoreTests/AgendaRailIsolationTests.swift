import Foundation
import Observation
import Testing
@testable import DeskCore

/// Desk 1.5.0 (JND-114): the Mac agenda rail and the header "Needs N" badge read a stored, equality-
/// guarded `chrome.agenda` slice instead of `store.snapshot`, so streamed feed updates never re-run them.
@Suite("Agenda rail queue isolation and privacy (JND-114)")
@MainActor
struct AgendaRailIsolationTests {
    typealias F = DeskChromeStateTests

    // MARK: - Fixtures

    static func review(
        _ id: String,
        priority: ReviewQueuePriority = .normal,
        source: String? = "manual",
        status: ReviewQueueStatus = .open,
        spaceId: String? = nil,
        local: Bool = false,
        updatedAt: Double = 0
    ) -> ReviewQueueItem {
        ReviewQueueItem(
            id: id,
            title: "Task \(id)",
            source: source,
            status: status,
            priority: priority,
            spaceId: spaceId,
            spaceLabel: spaceId?.uppercased(),
            updatedAt: updatedAt,
            local: local
        )
    }

    static func localPermission(_ id: String, spaceKey: String) -> PermissionPrompt {
        PermissionPrompt(
            id: id,
            spaceKey: spaceKey,
            spaceLabel: spaceKey.uppercased(),
            paneId: "w-\(spaceKey):p1",
            agent: .claude,
            promptText: "Allow private edit?",
            kind: .approval,
            detectedAt: 1_796_000_000_000,
            local: true
        )
    }

    /// A working fleet with a permission, an open decision, an answered decision, and review items
    /// (one high priority, one normal, one done, two auto duplicates).
    static func queuedFleet(
        alphaTail: String = "a0",
        betaTail: String = "b0",
        permissions: [PermissionPrompt]? = nil,
        decisions: [DecisionCard]? = nil,
        reviewItems: [ReviewQueueItem]? = nil,
        generatedAt: Double = 1_000
    ) -> DeskSnapshot {
        let items = reviewItems ?? [
            review("urgent-1", priority: .high, updatedAt: 5),
            review("normal-1", updatedAt: 9),
            review("done-1", status: .done),
            review("auto-dec-1", source: "auto_decision"),
            review("auto-blk-1", source: "auto_blocker"),
        ]
        return F.snapshot(
            [
                F.space("athena", number: 0, isAthena: true, status: .idle, feed: F.feed("athena"), updatedAt: generatedAt),
                F.space("alpha", number: 1, feed: F.feed("alpha", tail: alphaTail), lastLine: "building", updatedAt: generatedAt),
                F.space("beta", number: 2, feed: F.feed("beta", tail: betaTail), lastLine: "testing", openDecisionCount: 1, updatedAt: generatedAt),
            ],
            decisions: decisions ?? [F.decision("d1", spaceKey: "beta"), F.decision("d2", spaceKey: "alpha", status: .answered)],
            permissions: permissions ?? [F.permission("p1", spaceKey: "beta")],
            reviewQueue: .recomputed(items: items),
            generatedAt: generatedAt
        )
    }

    /// A paired store (`canAccessLocalSpaces == true`) viewing `alpha` with `queuedFleet` applied.
    static func pairedStore(_ first: DeskSnapshot = queuedFleet()) -> DeskStore {
        let store = F.makeStore()
        store.setPairedForTesting(true)
        store.handleSnapshotEvent(.snapshot(first))
        store.selectedSpaceKey = "alpha"
        _ = store.feedSlice(for: "alpha")
        return store
    }

    /// What `MacAgendaRail.body` reads after the fix: the stored agenda slice and live-Space membership.
    static func railBodyRead(_ store: DeskStore) {
        _ = store.chrome.agenda
        for summary in store.chrome.sortedSpaces {
            _ = summary.isActivelyWorking
            _ = summary.isBlocked
            _ = summary.attention
            _ = summary.label
        }
        _ = store.isLocalLoopbackSession
    }

    /// What `MacAgendaRail.body` read in c1cb42a (computed from `store.snapshot`).
    static func legacyRailBodyRead(_ store: DeskStore) {
        _ = store.visiblePermissions
        _ = store.openDecisions
        _ = store.deduplicatedOpenReviewQueueItems
    }

    /// `store.openDecisions` less local / private-Space cards while locked (the rail's fail-closed rule).
    static func visibleOpenDecisions(_ store: DeskStore) -> [DecisionCard] {
        let privateKeys = Set(store.snapshot.spaces.filter(\.isPrivateLocal).map(\.spaceKey))
        return store.openDecisions.filter { card in
            store.canAccessLocalSpaces || !(card.local || privateKeys.contains(card.spaceKey))
        }
    }

    static func expectAgendaMatchesStore(_ store: DeskStore, sourceLocation: SourceLocation = #_sourceLocation) {
        let agenda = store.chrome.agenda
        let decisions = visibleOpenDecisions(store)
        #expect(agenda.permissions == store.visiblePermissions, sourceLocation: sourceLocation)
        #expect(agenda.decisions == decisions, sourceLocation: sourceLocation)
        #expect(agenda.reviewItems == store.deduplicatedOpenReviewQueueItems, sourceLocation: sourceLocation)
        #expect(store.chrome.queue.needsYouCount == agenda.needsYouCount, sourceLocation: sourceLocation)
        #expect(
            store.chrome.queue.badgeCount
                == store.visiblePermissions.count + decisions.count + store.deduplicatedOpenReviewQueueItems.count,
            sourceLocation: sourceLocation
        )
    }

    static func localDecision(_ id: String, spaceKey: String) -> DecisionCard {
        let card = F.decision(id, spaceKey: spaceKey)
        return DecisionCard(
            id: card.id,
            space: card.space,
            spaceKey: card.spaceKey,
            boundary: card.boundary,
            paneId: card.paneId,
            question: "Private question?",
            text: "Private detail",
            ifYes: card.ifYes,
            ifNo: card.ifNo,
            recommendation: card.recommendation,
            reason: card.reason,
            yesDefault: card.yesDefault,
            group: card.group,
            groupLabel: card.groupLabel,
            status: .open,
            local: true,
            since: card.since,
            answeredBy: nil,
            answer: nil,
            answeredAt: nil
        )
    }

    // MARK: - 1. Feed deltas never touch the slice

    @Test("Streamed feed deltas leave the stored rail slice untouched (0 invalidations), while the legacy reads fire")
    func feedDeltasDoNotInvalidateAgenda() {
        let store = Self.pairedStore()
        let before = store.chrome.agenda
        #expect(before.needsYouCount == 3)

        var railInvalidations = 0
        var legacyInvalidations = 0
        var badgeInvalidations = 0
        var alphaTail = "a0"
        var betaTail = "b0"
        for tick in 1...12 {
            let rail = ObservationProbe()
            rail.track("MacAgendaRail") { Self.railBodyRead(store) }
            let badge = ObservationProbe()
            badge.track("NeedsBadge") { _ = store.chrome.queue.needsYouCount }
            let legacy = ObservationProbe()
            legacy.track("LegacyRail") { Self.legacyRailBodyRead(store) }

            // Alternate a streamed tail in the viewed Space and in a background Space.
            if tick.isMultiple(of: 2) {
                alphaTail = "alpha streamed \(tick)"
            } else {
                betaTail = "beta streamed \(tick)"
            }
            let snap = Self.queuedFleet(alphaTail: alphaTail, betaTail: betaTail, generatedAt: Double(1_000 + tick))
            store.handleSnapshotEvent(.snapshot(snap))

            railInvalidations += rail.count
            badgeInvalidations += badge.count
            legacyInvalidations += legacy.count
        }

        #expect(store.snapshot.spaces.first { $0.spaceKey == "beta" }?.feed.last?.text == "beta streamed 11")
        #expect(store.currentFeedSlice?.items.last?.text == "alpha streamed 12")
        #expect(railInvalidations == 0, "rail body re-ran on feed deltas")
        #expect(badgeInvalidations == 0, "Needs badge re-ran on feed deltas")
        #expect(legacyInvalidations == 12, "control: the c1cb42a reads must see every delta, or this test proves nothing")
        #expect(store.chrome.agenda == before)
    }

    @Test("A telemetry-only tick and a Space status change leave the rail slice untouched")
    func telemetryAndStatusChurnDoNotInvalidateAgenda() {
        let store = Self.pairedStore()
        let probe = ObservationProbe()
        probe.track("agenda") { _ = store.chrome.agenda }

        // Same queue, later generatedAt (the 2.5 s heartbeat shape).
        store.handleSnapshotEvent(.snapshot(Self.queuedFleet(generatedAt: 1_500)))
        #expect(probe.count == 0)

        // A Space status change re-runs only that Space's summary, never the agenda.
        var snap = Self.queuedFleet(generatedAt: 1_600)
        snap = F.snapshot(
            snap.spaces.map { $0.spaceKey == "alpha" ? F.space("alpha", number: 1, status: .idle, feed: F.feed("alpha"), lastLine: "idle", updatedAt: 1_600) : $0 },
            decisions: snap.decisions,
            permissions: snap.permissions,
            reviewQueue: snap.reviewQueue,
            generatedAt: 1_600
        )
        store.handleSnapshotEvent(.snapshot(snap))
        #expect(store.chrome.summary(for: "alpha")?.status == .idle)
        #expect(probe.count == 0)
    }

    // MARK: - 2. Queue changes do update the slice

    @Test("Permission, decision and review-queue changes update the slice and keep header and rail counts equal")
    func queueChangesUpdateAgenda() {
        let store = Self.pairedStore()
        Self.expectAgendaMatchesStore(store)
        #expect(store.chrome.agenda.permissions.map(\.id) == ["p1"])
        #expect(store.chrome.agenda.decisions.map(\.id) == ["d1"])
        #expect(store.chrome.agenda.reviewItems.map(\.id) == ["urgent-1", "normal-1"], "open, de-duplicated, high priority first")
        #expect(store.chrome.agenda.urgentReviewItems.map(\.id) == ["urgent-1"])
        #expect(store.chrome.agenda.agendaReviewItems.map(\.id) == ["normal-1"])
        #expect(store.chrome.queue.needsYouCount == 3)

        // A new permission arrives.
        var probe = ObservationProbe()
        probe.track("agenda") { _ = store.chrome.agenda }
        store.handleSnapshotEvent(.snapshot(Self.queuedFleet(
            permissions: [F.permission("p1", spaceKey: "beta"), F.permission("p2", spaceKey: "alpha")],
            generatedAt: 1_100
        )))
        #expect(probe.count == 1)
        #expect(store.chrome.agenda.permissions.map(\.id) == ["p1", "p2"])
        #expect(store.chrome.queue.needsYouCount == 4)
        Self.expectAgendaMatchesStore(store)

        // The decision is answered and the permission resolved.
        probe = ObservationProbe()
        probe.track("agenda") { _ = store.chrome.agenda }
        store.handleSnapshotEvent(.snapshot(Self.queuedFleet(
            permissions: [F.permission("p2", spaceKey: "alpha")],
            decisions: [F.decision("d1", spaceKey: "beta", status: .answered)],
            generatedAt: 1_200
        )))
        #expect(probe.count == 1)
        #expect(store.chrome.agenda.decisions.isEmpty)
        #expect(store.chrome.agenda.permissions.map(\.id) == ["p2"])
        #expect(store.chrome.queue.needsYouCount == 2)
        Self.expectAgendaMatchesStore(store)

        // A review item becomes high priority, another is completed.
        probe = ObservationProbe()
        probe.track("agenda") { _ = store.chrome.agenda }
        store.handleSnapshotEvent(.snapshot(Self.queuedFleet(
            permissions: [F.permission("p2", spaceKey: "alpha")],
            decisions: [],
            reviewItems: [
                Self.review("urgent-1", priority: .high, status: .done),
                Self.review("normal-1", priority: .high, updatedAt: 9),
                Self.review("new-1", updatedAt: 12),
                Self.review("auto-dec-9", source: "auto_decision"),
            ],
            generatedAt: 1_300
        )))
        #expect(probe.count == 1)
        #expect(store.chrome.agenda.reviewItems.map(\.id) == ["normal-1", "new-1"])
        #expect(store.chrome.agenda.urgentReviewItems.map(\.id) == ["normal-1"])
        #expect(store.chrome.queue.needsYouCount == 2)
        #expect(store.chrome.queue.badgeCount == 3)
        Self.expectAgendaMatchesStore(store)
    }

    // MARK: - 3. Privacy lock fails closed

    @Test("Locked: local and private-Space permissions, decisions and review items are hidden; unlocking reveals them")
    func privacyLockFailsClosed() {
        let fleet = Self.queuedFleet(
            permissions: [
                F.permission("public-p", spaceKey: "beta"),
                Self.localPermission("local-p", spaceKey: "beta"),
                F.permission("private-space-p", spaceKey: "vault"),
            ],
            decisions: [
                F.decision("public-d", spaceKey: "beta"),
                Self.localDecision("local-d", spaceKey: "beta"),
                F.decision("private-space-d", spaceKey: "vault"),
            ],
            reviewItems: [
                Self.review("public-r", priority: .high),
                Self.review("local-r", priority: .high, local: true),
            ]
        )
        let withVault = F.snapshot(
            fleet.spaces + [F.space("vault", number: 9, status: .blocked, feed: F.feed("vault"), blockedCount: 1, local: true)],
            decisions: fleet.decisions,
            permissions: fleet.permissions,
            reviewQueue: fleet.reviewQueue,
            generatedAt: 1_000
        )

        // Paired: everything is visible.
        let store = Self.pairedStore(withVault)
        #expect(store.canAccessLocalSpaces)
        #expect(Set(store.chrome.agenda.permissions.map(\.id)) == ["public-p", "local-p", "private-space-p"])
        #expect(Set(store.chrome.agenda.decisions.map(\.id)) == ["public-d", "local-d", "private-space-d"])
        #expect(Set(store.chrome.agenda.reviewItems.map(\.id)) == ["public-r", "local-r"])
        Self.expectAgendaMatchesStore(store)

        // Lock: the slice drops every private item at once and notifies its readers.
        let probe = ObservationProbe()
        probe.track("agenda") { _ = store.chrome.agenda }
        store.setPairedForTesting(false)
        #expect(!store.canAccessLocalSpaces)
        #expect(probe.count == 1)
        #expect(store.chrome.agenda.permissions.map(\.id) == ["public-p"])
        #expect(store.chrome.agenda.decisions.map(\.id) == ["public-d"])
        #expect(!store.chrome.agenda.reviewItems.contains { $0.local })
        #expect(store.chrome.queue.visiblePermissionCount == 1)
        #expect(store.chrome.queue.openDecisionCount == 1)
        #expect(store.chrome.queue.needsYouCount == store.chrome.agenda.needsYouCount)
        Self.expectAgendaMatchesStore(store)

        // Still locked: a fresh snapshot with the same private prompts never leaks them.
        store.handleSnapshotEvent(.snapshot(withVault))
        #expect(store.chrome.agenda.permissions.map(\.id) == ["public-p"])
        #expect(store.chrome.agenda.decisions.map(\.id) == ["public-d"])
        #expect(!store.chrome.agenda.reviewItems.contains { $0.local })
        Self.expectAgendaMatchesStore(store)

        // Unlock: the private prompts come back.
        store.setPairedForTesting(true)
        store.handleSnapshotEvent(.snapshot(withVault))
        #expect(store.chrome.agenda.permissions.map(\.id).contains("local-p"))
        #expect(store.chrome.agenda.decisions.map(\.id).contains("local-d"))
        Self.expectAgendaMatchesStore(store)
    }

    @Test("A never-paired store applies a snapshot with private prompts fail closed")
    func unpairedStoreStartsClosed() {
        let store = F.makeStore()
        #expect(!store.canAccessLocalSpaces)
        store.handleSnapshotEvent(.snapshot(Self.queuedFleet(
            permissions: [Self.localPermission("local-p", spaceKey: "beta"), F.permission("public-p", spaceKey: "beta")],
            decisions: [Self.localDecision("local-d", spaceKey: "beta"), F.decision("public-d", spaceKey: "beta")],
            reviewItems: [Self.review("local-r", local: true), Self.review("public-r")]
        )))
        #expect(store.chrome.agenda.permissions.map(\.id) == ["public-p"])
        #expect(store.chrome.agenda.decisions.map(\.id) == ["public-d"])
        #expect(!store.chrome.agenda.decisions.contains { $0.question == "Private question?" })
        #expect(store.chrome.agenda.reviewItems.map(\.id) == ["public-r"])
        Self.expectAgendaMatchesStore(store)
    }

    // MARK: - 4. Source guard: the Mac rail and header read only stored slices

    @Test("MacAgendaRail and the header never read snapshot-derived queue properties")
    func macRailReadsOnlyStoredSlices() throws {
        let path = "DeskMacApp/Views/MacAgendaRail.swift"
        let rail = try MacSourceGuard.structSource(named: "MacAgendaRail", in: path)
        let header = try MacSourceGuard.structSource(
            named: "MacOperationsTopHeaderBar",
            in: "DeskMacApp/Views/MacWorkspaceView.swift"
        )
        let forbidden = [
            "store.snapshot",
            "store.visiblePermissions",
            "store.openDecisions",
            "store.deduplicatedOpenReviewQueueItems",
            "store.unifiedQueueBadgeCount",
            "store.telemetrySnapshot",
            ".lastLine",
            ".ctxPct",
        ]
        for token in forbidden {
            #expect(!rail.contains(token), "MacAgendaRail body reads \(token)")
        }
        for token in forbidden.prefix(5) {
            #expect(!header.contains(token), "MacOperationsTopHeaderBar reads \(token)")
        }
        #expect(rail.contains("chrome.agenda"))
        #expect(header.contains("chrome.queue.needsYouCount"))
        #expect(!header.contains("chrome.queue.badgeCount"), "the header badge must use the rail's Needs You count")
    }

    @Test("Rail Allow / Approve / Deny go through the undo queue, never straight to the store")
    func railDecisiveActionsAreUndoable() throws {
        let rail = try MacSourceGuard.strippedSource("DeskMacApp/Views/MacAgendaRail.swift")
        #expect(rail.contains("DeskUndoableActionQueue"))
        #expect(rail.contains("undoQueue.schedule("))
        // Every decisive call sits inside a scheduled operation (`scheduleDecisive`), never a bare button action.
        let decisive = [
            #"responseText: "allow_once""#,
            #"responseText: "deny""#,
            "answerDecision(card, yes: true)",
            #"answerDecision(card, yes: false, customAnswer: "No")"#,
        ]
        for call in decisive {
            #expect(rail.contains(call), "missing \(call)")
        }
        let scheduledBlocks = rail.components(separatedBy: "scheduleDecisive(").count - 1
        #expect(scheduledBlocks >= 5, "Allow, Deny, Approve and decision Deny must each be scheduled (plus the helper)")
        #expect(!rail.contains("Button(\"Allow\")"), "Allow must not be a bare instant Button")
    }

    @Test("Workspace rail and Spaces sidebar toggles do not animate the feed width")
    func workspaceUsesStableFeedContainer() throws {
        let workspace = try MacSourceGuard.strippedSource("DeskMacApp/Views/MacWorkspaceView.swift")
        #expect(!workspace.contains("NavigationSplitView"))
        #expect(workspace.contains("offset(x: isViewingSpace && router.isAgendaRailExpanded ? 0 : 305)"))
        #expect(!workspace.contains("if router.isAgendaRailExpanded {"))
        #expect(workspace.contains("isSidebarExpanded.toggle()"))
    }
}
