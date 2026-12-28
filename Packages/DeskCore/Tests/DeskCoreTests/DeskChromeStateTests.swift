import Foundation
import Observation
import os
import Testing
@testable import DeskCore

/// JND-113 lane `store`: chrome facts off `snapshot` (A-01, A-02, B-05..B-09, D-02, D-11, D-12, C2-12),
/// bookmark/viewed observation hygiene (A-07), latest-wins coalescing (A-03), lazy background slices
/// (A-05), LRU merge reuse (A-06) and the hidden-app apply rate (A-10 / D-14).
@Suite("DeskStore chrome facts, coalescing and hidden-mode apply (JND-113)")
@MainActor
struct DeskChromeStateTests {
    // MARK: - Fixtures

    static func item(_ id: String, _ text: String, role: FeedRole = .assistant, local: Bool = false) -> FeedItem {
        FeedItem(id: id, paneId: "p", role: role, text: text, at: "2026-12-16T10:00:00.000Z", local: local)
    }

    static func feed(_ key: String, count: Int = 20, tail: String = "Tail") -> [FeedItem] {
        (0..<count).map { n in
            item("\(key)-m-\(n)", n == count - 1 ? tail : "Message \(n) in \(key)", role: n.isMultiple(of: 3) ? .user : .assistant)
        }
    }

    static func space(
        _ key: String,
        number: Int,
        isAthena: Bool = false,
        status: PaneStatus = .working,
        feed: [FeedItem],
        lastLine: String? = nil,
        lastFinishedAt: String? = nil,
        blockedCount: Int = 0,
        blockedSince: String? = nil,
        openDecisionCount: Int = 0,
        local: Bool = false,
        updatedAt: Double = 1_000,
        feedTotalCount: Int? = nil,
        feedTruncated: Bool? = nil,
        checklist: [ChecklistItem] = []
    ) -> Space {
        Space(
            spaceKey: key,
            workspaceId: "w-\(key)",
            number: number,
            label: key.uppercased(),
            isAthena: isAthena,
            focused: false,
            status: status,
            summary: "Summary \(key)",
            checklist: checklist,
            checklistSource: .live,
            ctxPct: 42,
            activeOffload: nil,
            paneCount: 2,
            tabCount: 1,
            openDecisionCount: openDecisionCount,
            blockedCount: blockedCount,
            local: local,
            primaryPaneId: "w-\(key):p1",
            panes: [
                Pane(
                    paneId: "w-\(key):p1",
                    workspaceId: "w-\(key)",
                    tabId: "t-\(key)",
                    title: "\(key) lead",
                    agent: .claude,
                    status: status,
                    role: .coordinator,
                    cwd: "/tmp/\(key)",
                    model: "opus-5.5",
                    effort: "high",
                    ctxPct: 42,
                    local: local,
                    updatedAt: updatedAt
                ),
                Pane(
                    paneId: "w-\(key):p2",
                    workspaceId: "w-\(key)",
                    tabId: "t-\(key)",
                    title: "\(key) worker",
                    agent: .codex,
                    status: .idle,
                    role: nil,
                    cwd: "/tmp/\(key)/w",
                    model: "gpt-6",
                    ctxPct: 71,
                    local: local,
                    updatedAt: updatedAt
                ),
            ],
            feed: feed,
            artifacts: [],
            updatedAt: updatedAt,
            lastFinishedAt: lastFinishedAt,
            blockedSince: blockedSince,
            lastLine: lastLine,
            gitBranch: "feat/\(key)",
            feedTotalCount: feedTotalCount,
            feedTruncated: feedTruncated
        )
    }

    static func snapshot(
        _ spaces: [Space],
        decisions: [DecisionCard] = [],
        permissions: [PermissionPrompt] = [],
        rolloverCandidates: [RolloverCandidate] = [],
        reviewQueue: ReviewQueueSummary? = .empty,
        generatedAt: Double = 1_000,
        herdrOnline: Bool = true,
        security: SnapshotSecurityPolicy = .defaultPolicy
    ) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-2",
            generatedAt: generatedAt,
            port: 8766,
            portKind: .remote,
            herdrOnline: herdrOnline,
            herdrError: nil,
            spaces: spaces,
            decisions: decisions,
            permissions: permissions,
            rolloverCandidates: rolloverCandidates,
            voice: .standby,
            telemetry: .empty,
            reviewQueue: reviewQueue,
            security: security
        )
    }

    static func decision(_ id: String, spaceKey: String, paneId: String? = nil, status: DecisionStatus = .open) -> DecisionCard {
        DecisionCard(
            id: id,
            space: spaceKey.uppercased(),
            spaceKey: spaceKey,
            boundary: "deploy",
            paneId: paneId ?? "w-\(spaceKey):p1",
            question: "Ship?",
            text: "Ship?",
            ifYes: "Ships",
            ifNo: "Holds",
            recommendation: "Yes",
            reason: "Ready",
            yesDefault: "Yes",
            group: 1,
            groupLabel: "Release",
            status: status,
            local: false,
            since: "2026-12-16T09:00:00Z",
            answeredBy: nil,
            answer: nil,
            answeredAt: nil
        )
    }

    static func permission(_ id: String, spaceKey: String, detectedAt: Double = 1_796_000_000_000) -> PermissionPrompt {
        PermissionPrompt(
            id: id,
            spaceKey: spaceKey,
            spaceLabel: spaceKey.uppercased(),
            paneId: "w-\(spaceKey):p1",
            agent: .claude,
            promptText: "Allow edit?",
            kind: .approval,
            detectedAt: detectedAt,
            local: false
        )
    }

    static func makeStore(hiddenInterval: TimeInterval = DeskStore.defaultHiddenSnapshotApplyInterval) -> DeskStore {
        DeskStore(
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "DeskChromeStateTests-\(UUID().uuidString)")!,
            hiddenSnapshotApplyInterval: hiddenInterval
        )
    }

    /// Three working Spaces; `alpha` is viewed, `beta` and `gamma` are background.
    static func fleet(alphaTail: String = "a0", betaTail: String = "b0", betaStatus: PaneStatus = .working, generatedAt: Double = 1_000) -> DeskSnapshot {
        snapshot(
            [
                space("athena", number: 0, isAthena: true, status: .idle, feed: feed("athena"), lastLine: "ready", updatedAt: generatedAt),
                space("alpha", number: 1, feed: feed("alpha", tail: alphaTail), lastLine: "building", updatedAt: generatedAt),
                space("beta", number: 2, status: betaStatus, feed: feed("beta", tail: betaTail), lastLine: "testing", updatedAt: generatedAt),
                space("gamma", number: 3, feed: feed("gamma"), lastLine: "linting", updatedAt: generatedAt),
            ],
            generatedAt: generatedAt
        )
    }

    static func viewingAlpha() -> DeskStore {
        let store = makeStore()
        store.handleSnapshotEvent(.snapshot(fleet()))
        store.selectedSpaceKey = "alpha"
        _ = store.feedSlice(for: "alpha")
        store.handleSnapshotEvent(.snapshot(fleet(generatedAt: 1_100)))
        return store
    }

    /// Polls `condition` on the main actor until it holds or `timeout` passes (no fixed sleeps).
    static func waitUntil(timeout: Duration = .seconds(20), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    // MARK: - A-01: zero chrome invalidations on feed updates

    @Test("A background Space tail update invalidates no chrome reader")
    func backgroundTailUpdateInvalidatesNoChrome() {
        let store = Self.viewingAlpha()
        let probe = ObservationProbe()
        ChromeReaders.trackAll(ChromeReaders.readers(store), on: probe)
        let snapshotProbe = ObservationProbe()
        snapshotProbe.track("snapshot") { _ = store.snapshot }

        store.handleSnapshotEvent(.snapshot(Self.fleet(betaTail: "b1 streamed more", generatedAt: 1_200)))

        #expect(store.snapshot.spaces.first { $0.spaceKey == "beta" }?.feed.last?.text == "b1 streamed more")
        #expect(snapshotProbe.count == 1, "the update must really land in `snapshot`")
        #expect(probe.firedNames.isEmpty, "chrome readers invalidated: \(probe.firedNames)")
    }

    @Test("A viewed Space tail update invalidates no chrome reader; only its feed slice changes")
    func viewedTailUpdateInvalidatesNoChrome() throws {
        let store = Self.viewingAlpha()
        let slice = try #require(store.currentFeedSlice)
        #expect(slice.spaceKey == "alpha")
        let probe = ObservationProbe()
        ChromeReaders.trackAll(ChromeReaders.readers(store), on: probe)
        let sliceProbe = ObservationProbe()
        sliceProbe.track("slice") { _ = slice.groupedEntries }

        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "a1 streamed more", generatedAt: 1_200)))

        #expect(slice.items.last?.text == "a1 streamed more")
        #expect(sliceProbe.count == 1)
        #expect(probe.firedNames.isEmpty, "chrome readers invalidated: \(probe.firedNames)")
    }

    @Test("A background Space status change invalidates only that Space's summary and the facts that changed")
    func backgroundStatusChangeInvalidatesOnlyItsSummary() throws {
        let store = Self.viewingAlpha()
        let chrome = store.chrome
        let probe = ObservationProbe()
        for summary in chrome.sortedSpaces {
            probe.track("summary.\(summary.spaceKey)") { ChromeReaders.touchSummary(summary) }
        }
        probe.track("sortedSpaces") { _ = chrome.sortedSpaces }
        probe.track("currentSpace") { _ = chrome.currentSpace }
        probe.track("queue") { _ = chrome.queue }
        probe.track("waitingSpaces") { _ = chrome.waitingSpaces }
        probe.track("fleetRollup") { _ = chrome.fleetRollup }
        probe.track("fleetHealthTone") { _ = chrome.fleetHealthTone }
        probe.track("crossSpaceBlockers") { _ = chrome.crossSpaceBlockers }
        #expect(chrome.fleetRollup.workingCount == 3)

        store.handleSnapshotEvent(.snapshot(Self.fleet(betaStatus: .idle, generatedAt: 1_200)))

        #expect(probe.firedNames == ["fleetRollup", "summary.beta"])
        #expect(chrome.fleetRollup.workingCount == 2)
        #expect(chrome.summary(for: "beta")?.status == .idle)
        #expect(chrome.summary(for: "beta")?.isActivelyWorking == false)
    }

    // MARK: - A-02: stored facts equal the store's computed ones

    private static func expectChromeMatchesStore(_ store: DeskStore, sourceLocation: SourceLocation = #_sourceLocation) {
        let chrome = store.chrome
        #expect(chrome.sortedSpaces.map(\.spaceKey) == store.sortedSpaces.map(\.spaceKey), sourceLocation: sourceLocation)
        #expect(chrome.currentSpace?.spaceKey == store.currentSpace?.spaceKey, sourceLocation: sourceLocation)
        #expect(chrome.queue.openDecisionCount == store.openDecisions.count, sourceLocation: sourceLocation)
        #expect(chrome.queue.visiblePermissionCount == store.visiblePermissions.count, sourceLocation: sourceLocation)
        #expect(chrome.queue.needsApprovalCount == store.unifiedQueueNeedsApprovalCount, sourceLocation: sourceLocation)
        #expect(chrome.queue.badgeCount == store.unifiedQueueBadgeCount, sourceLocation: sourceLocation)
        #expect(
            chrome.queue.hasBlockedSpace == store.snapshot.spaces.contains { $0.status == .blocked || $0.blockedCount > 0 },
            sourceLocation: sourceLocation
        )
        #expect(
            chrome.waitingSpaces.map { "\($0.spaceKey):\($0.kind.rawValue):\($0.label)" }
                == store.waitingSpaces.map { "\($0.space.spaceKey):\($0.kind.rawValue):\($0.space.label)" },
            sourceLocation: sourceLocation
        )
        #expect(chrome.nextWaitingSpace(excluding: store.selectedSpaceKey)?.spaceKey == store.nextWaitingSpace?.space.spaceKey, sourceLocation: sourceLocation)
        #expect(chrome.fleetRollup == store.fleetRollup, sourceLocation: sourceLocation)
        #expect(chrome.crossSpaceBlockers == store.crossSpaceBlockers, sourceLocation: sourceLocation)
        #expect(chrome.fleetHealthTone == FleetDashboardFormatter.healthStrip(snapshot: store.snapshot).overallTone, sourceLocation: sourceLocation)
        for space in store.snapshot.spaces {
            guard let summary = chrome.summary(for: space.spaceKey) else {
                Issue.record("missing summary for \(space.spaceKey)", sourceLocation: sourceLocation)
                continue
            }
            #expect(summary.label == space.label, sourceLocation: sourceLocation)
            #expect(summary.number == space.number, sourceLocation: sourceLocation)
            #expect(summary.status == space.status, sourceLocation: sourceLocation)
            #expect(summary.isPrivateLocal == space.isPrivateLocal, sourceLocation: sourceLocation)
            #expect(summary.isActivelyWorking == space.isActivelyWorking, sourceLocation: sourceLocation)
            #expect(summary.isBlocked == space.isBlocked, sourceLocation: sourceLocation)
            #expect(summary.canRollOver == space.canRollOver, sourceLocation: sourceLocation)
            #expect(summary.isProtectedSystemSpace == space.isProtectedSystemSpace, sourceLocation: sourceLocation)
            #expect(summary.openDecisionCount == space.openDecisionCount, sourceLocation: sourceLocation)
            #expect(summary.lastLine == space.lastLine, sourceLocation: sourceLocation)
            #expect(summary.artifactCount == space.artifacts.count, sourceLocation: sourceLocation)
            #expect(summary.rolloverCandidate == store.rolloverCandidate(for: space), sourceLocation: sourceLocation)
            #expect(summary.attention == store.attentionKind(for: space), sourceLocation: sourceLocation)
            #expect(
                summary.primaryPaneMetadata == SessionMetadataFormatter.format(space: space, pane: space.primaryPane),
                sourceLocation: sourceLocation
            )
            for pane in space.panes {
                #expect(
                    summary.metadata(forPaneId: pane.paneId) == SessionMetadataFormatter.format(space: space, pane: pane),
                    sourceLocation: sourceLocation
                )
            }
        }
        if let current = store.currentSpace, let summary = chrome.currentSpace {
            #expect(summary.resolvedPane(id: store.selectedPaneId)?.paneId == store.currentPane?.paneId, sourceLocation: sourceLocation)
            #expect(
                summary.metadata(forPaneId: store.selectedPaneId)
                    == SessionMetadataFormatter.format(space: current, pane: store.currentPane),
                sourceLocation: sourceLocation
            )
        }
    }

    static func mixedFleet(generatedAt: Double = 2_000, betaBlockedSince: String? = "2026-12-16T09:30:00Z") -> DeskSnapshot {
        let review = ReviewQueueSummary.recomputed(items: [
            ReviewQueueItem(id: "auto-dec-1", title: "Dup of decision", source: "auto_decision"),
            ReviewQueueItem(id: "auto-blk-1", title: "Dup of blocker", source: "auto_blocker"),
            ReviewQueueItem(id: "manual-1", title: "Review PR", source: "manual"),
            ReviewQueueItem(id: "manual-2", title: "Done task", source: "manual", status: .done),
        ])
        return snapshot(
            [
                space("athena", number: 0, isAthena: true, status: .idle, feed: feed("athena")),
                space("alpha", number: 1, status: .done, feed: feed("alpha"), lastFinishedAt: "2026-12-16T09:45:00.000Z"),
                space("beta", number: 2, status: .blocked, feed: feed("beta"), blockedCount: 1, blockedSince: betaBlockedSince, openDecisionCount: 1),
                space("gamma", number: 3, feed: feed("gamma")),
                space("delta", number: 3, status: .idle, feed: feed("delta"), lastFinishedAt: "2026-12-16T09:40:00Z"),
            ],
            decisions: [Self.decision("d1", spaceKey: "beta"), Self.decision("d2", spaceKey: "alpha", status: .answered)],
            permissions: [Self.permission("p1", spaceKey: "beta"), Self.permission("p2", spaceKey: "gamma", detectedAt: 1_795_000_000_000)],
            rolloverCandidates: [
                RolloverCandidate(
                    spaceKey: "gamma",
                    workspaceId: "w-gamma",
                    label: "GAMMA",
                    paneId: "w-gamma:p1",
                    ctxPct: 81,
                    staleMinutes: 3,
                    reason: "context 81%",
                    handoverPath: "/tmp/gamma/HANDOVER.md",
                    hasHandoverFile: false,
                    suggestedLabel: "GAMMA 2"
                ),
            ],
            reviewQueue: review,
            generatedAt: generatedAt
        )
    }

    @Test("Stored chrome facts equal the store's computed properties across selection, viewed and status changes")
    func chromeFactsMatchComputedProperties() {
        let store = Self.makeStore()
        store.handleSnapshotEvent(.snapshot(Self.mixedFleet()))
        Self.expectChromeMatchesStore(store)
        #expect(store.chrome.waitingSpaces.map(\.spaceKey) == ["beta", "delta", "alpha"])

        // Selection change: current Space and the blockers' current-Space ordering follow.
        store.selectedSpaceKey = "gamma"
        store.selectedPaneId = "w-gamma:p2"
        Self.expectChromeMatchesStore(store)
        #expect(store.chrome.currentSpace?.spaceKey == "gamma")

        // Viewing a done Space clears its done-unread mark (A-07 `viewedRevision`).
        let revision = store.viewedRevision
        store.markSpaceFeedViewed(store.snapshot.spaces.first { $0.spaceKey == "alpha" })
        #expect(store.viewedRevision > revision)
        #expect(store.chrome.summary(for: "alpha")?.attention == nil)
        Self.expectChromeMatchesStore(store)

        // A status change elsewhere and an unknown selection (falls back to ATHENA).
        store.handleSnapshotEvent(.snapshot(Self.mixedFleet(generatedAt: 3_000, betaBlockedSince: nil)))
        store.selectedSpaceKey = "no-such-space"
        Self.expectChromeMatchesStore(store)
    }

    @Test("Chrome facts follow every snapshot write, not only applySnapshot (reorder, redaction, unpair paths)")
    func chromeFollowsDirectSnapshotWrites() async {
        let store = Self.makeStore()
        store.handleSnapshotEvent(.snapshot(Self.fleet()))
        #expect(store.chrome.sortedSpaces.map(\.spaceKey) == ["athena", "alpha", "beta", "gamma"])
        await store.unpair()
        #expect(store.chrome.sortedSpaces.isEmpty)
        #expect(store.chrome.currentSpace == nil)
        #expect(store.chrome.queue == .zero)
    }

    @Test("Viewed-state readers subscribe to viewedRevision, not to the tracker (A-07)")
    func viewedReadersInvalidateOnlyOnRealChange() {
        let store = Self.makeStore()
        store.handleSnapshotEvent(.snapshot(Self.mixedFleet()))
        let alpha = store.snapshot.spaces.first { $0.spaceKey == "alpha" }!
        let probe = ObservationProbe()
        probe.track("attentionKind") { _ = store.attentionKind(for: alpha) }
        store.markSpaceFeedViewed(alpha)
        #expect(probe.count == 1)

        // Marking again moves the stamp but changes no attention state, so no chrome fact wakes.
        let second = ObservationProbe()
        second.track("chrome.fleetRollup") { _ = store.chrome.fleetRollup }
        second.track("chrome.waitingSpaces") { _ = store.chrome.waitingSpaces }
        second.track("chrome.alpha") { ChromeReaders.touchSummary(store.chrome.summary(for: "alpha")!) }
        store.markSpaceFeedViewed(alpha)
        #expect(second.count == 0)
    }

    // MARK: - A-07: bookmark scrub

    @Test("The bookmark scrub runs when the private-Space set changes, not on plain updates")
    func bookmarkScrubSkipsPlainUpdates() {
        let store = Self.makeStore()
        let withPrivate: (String) -> DeskSnapshot = { tail in
            Self.snapshot([
                Self.space("athena", number: 0, isAthena: true, status: .idle, feed: Self.feed("athena")),
                Self.space("secret", number: 1, feed: Self.feed("secret", tail: tail), local: true),
            ])
        }
        store.handleSnapshotEvent(.snapshot(withPrivate("t0")))
        let afterFirst = store.bookmarkScrubCount
        #expect(afterFirst == 1)
        let bookmarksProbe = ObservationProbe()
        bookmarksProbe.track("bookmarks") {
            _ = store.visibleBookmarks
            _ = store.bookmarkedEntryIDs(for: "athena")
            _ = store.hasVisibleBookmarks
        }

        for n in 1...5 {
            store.handleSnapshotEvent(.snapshot(withPrivate("t\(n)")))
        }
        #expect(store.bookmarkScrubCount == afterFirst)
        #expect(bookmarksProbe.count == 0)

        // The private set changes: scrub once more.
        store.handleSnapshotEvent(.snapshot(Self.snapshot([
            Self.space("athena", number: 0, isAthena: true, status: .idle, feed: Self.feed("athena"), local: true),
            Self.space("secret", number: 1, feed: Self.feed("secret"), local: true),
        ])))
        #expect(store.bookmarkScrubCount == afterFirst + 1)
    }

    // MARK: - A-03: latest-wins coalescing

    @Test("Coalescing queue keeps the newest of consecutive snapshots and every other event in order")
    func coalescingQueueOrdering() {
        let s1 = Self.fleet(generatedAt: 1)
        let s2 = Self.fleet(generatedAt: 2)
        let s3 = Self.fleet(generatedAt: 3)
        let s4 = Self.fleet(generatedAt: 4)
        let s5 = Self.fleet(generatedAt: 5)
        var queue = SnapshotEventQueue()
        var askedForDrain: [Bool] = []
        for event: SnapshotStreamEvent in [
            .snapshot(s1), .snapshot(s2), .connected, .snapshot(s3), .snapshot(s4),
            .disconnected(error: "drop"), .localUnlockExpired, .snapshot(s5),
        ] {
            askedForDrain.append(queue.enqueue(event))
        }
        #expect(askedForDrain == [true, false, false, false, false, false, false, false])
        #expect(queue.drain() == [.snapshot(s2), .connected, .snapshot(s4), .disconnected(error: "drop"), .localUnlockExpired, .snapshot(s5)])
        #expect(queue.drain().isEmpty)
        let wasEmpty = queue.enqueue(.deviceRevoked)
        #expect(wasEmpty, "an empty queue asks for a new drain")
    }

    @Test("Socket events queued while the main actor is busy apply once (newest) and keep connection-event order")
    func coalescingSinkAppliesNewestOnce() async throws {
        let store = Self.makeStore()
        let sink = store.makeSnapshotEventSink(streamGeneration: store.currentSnapshotStreamGeneration)
        let before = store.appliedSnapshotCount

        // The main actor is busy running this test, so nothing drains until we suspend.
        sink(.snapshot(Self.fleet(alphaTail: "one", generatedAt: 1)))
        sink(.snapshot(Self.fleet(alphaTail: "two", generatedAt: 2)))
        sink(.snapshot(Self.fleet(alphaTail: "three", generatedAt: 3)))
        sink(.disconnected(error: "socket closed"))
        #expect(store.appliedSnapshotCount == before)

        // The disconnect is the last event queued, so once it has landed the batch is done.
        #expect(await Self.waitUntil { !store.isConnected && store.connectionError == "socket closed" })
        #expect(store.appliedSnapshotCount == before + 1)
        #expect(store.snapshot.spaces.first { $0.spaceKey == "alpha" }?.feed.last?.text == "three")
        // The disconnect came after the snapshots, so it must win.
        #expect(!store.isConnected)
        #expect(store.connectionError == "socket closed")

        // A stale generation's sink is ignored. Its drain is queued on the main actor before the
        // live sink's `.connected`, so once that lands the stale batch has been dropped.
        let staleSink = store.makeSnapshotEventSink(streamGeneration: store.currentSnapshotStreamGeneration &+ 1)
        staleSink(.snapshot(Self.fleet(alphaTail: "stale", generatedAt: 9)))
        sink(.connected)
        #expect(await Self.waitUntil { store.isConnected })
        #expect(store.snapshot.spaces.first { $0.spaceKey == "alpha" }?.feed.last?.text == "three")
    }

    // MARK: - A-10 / D-14: hidden apply rate

    private static func alphaTail(_ store: DeskStore) -> String? {
        store.snapshot.spaces.first { $0.spaceKey == "alpha" }?.feed.last?.text
    }

    @Test("While hidden, snapshots apply at most once per interval; returning to visible applies the newest at once")
    func hiddenModeLimitsAppliesAndFlushesOnVisible() {
        let store = Self.makeStore(hiddenInterval: 60)
        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "visible", generatedAt: 1)))
        store.setAppPresentation(.hidden)
        let base = store.appliedSnapshotCount

        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "h1", generatedAt: 2)))
        #expect(store.appliedSnapshotCount == base + 1, "the first snapshot after hiding applies at once")
        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "h2", generatedAt: 3)))
        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "h3", generatedAt: 4)))
        #expect(store.appliedSnapshotCount == base + 1)
        #expect(Self.alphaTail(store) == "h1")

        store.setAppPresentation(.visible)
        #expect(store.appliedSnapshotCount == base + 2)
        #expect(Self.alphaTail(store) == "h3")

        // Visible again: every snapshot applies.
        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "v1", generatedAt: 5)))
        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "v2", generatedAt: 6)))
        #expect(store.appliedSnapshotCount == base + 4)
    }

    @Test("While hidden, the held-back snapshot applies when the interval elapses")
    func hiddenModeFlushesAfterInterval() async throws {
        let store = Self.makeStore(hiddenInterval: 0.05)
        store.setAppPresentation(.hidden)
        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "h1", generatedAt: 1)))
        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "h2", generatedAt: 2)))
        #expect(Self.alphaTail(store) == "h1")
        #expect(await Self.waitUntil { Self.alphaTail(store) == "h2" })
    }

    @Test("While hidden, a held-back snapshot lands before a later connection event")
    func hiddenModeKeepsEventOrder() {
        let store = Self.makeStore(hiddenInterval: 60)
        store.setAppPresentation(.hidden)
        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "h1", generatedAt: 1)))
        store.handleSnapshotEvent(.snapshot(Self.fleet(alphaTail: "h2", generatedAt: 2)))
        store.handleSnapshotEvent(.disconnected(error: "gone"))
        #expect(Self.alphaTail(store) == "h2")
        #expect(!store.isConnected)
    }

    // MARK: - A-05: lazy background slices

    @Test("A slice for a Space nobody views is not regrouped on update, and is current when next requested")
    func backgroundSliceUpdatesLazily() {
        let store = Self.viewingAlpha()
        let betaSlice = store.feedSlice(for: "beta")
        #expect(betaSlice.items.last?.text == "b0")
        let probe = ObservationProbe()
        probe.track("beta.slice") { _ = betaSlice.groupedEntries }

        store.handleSnapshotEvent(.snapshot(Self.fleet(betaTail: "b1", generatedAt: 1_200)))
        store.handleSnapshotEvent(.snapshot(Self.fleet(betaTail: "b2", generatedAt: 1_300)))
        #expect(probe.count == 0)
        #expect(betaSlice.items.last?.text == "b0")

        let fetched = store.feedSlice(for: "beta")
        #expect(fetched === betaSlice)
        #expect(betaSlice.items.last?.text == "b2")
        #expect(probe.count == 1)

        // Selecting a stale Space brings its slice up to date before anything reads it.
        store.handleSnapshotEvent(.snapshot(Self.fleet(betaTail: "b3", generatedAt: 1_400)))
        store.selectedSpaceKey = "beta"
        #expect(betaSlice.items.last?.text == "b3")
    }

    // MARK: - A-06: LRU merge reuse

    @Test("An unchanged background preview reuses the merged feed instead of merging again")
    func unchangedBackgroundPreviewSkipsMerge() {
        let store = Self.makeStore()
        let full = Self.feed("beta", count: 150)
        let athena = Self.space("athena", number: 0, isAthena: true, status: .idle, feed: Self.feed("athena"))
        store.handleSnapshotEvent(.snapshot(Self.snapshot([
            athena,
            Self.space("beta", number: 1, feed: full, feedTotalCount: 150, feedTruncated: false),
        ])))
        let preview = Array(full.suffix(3))
        let truncated: (Double) -> DeskSnapshot = { stamp in
            Self.snapshot([
                athena,
                Self.space("beta", number: 1, feed: preview, updatedAt: stamp, feedTotalCount: 150, feedTruncated: true),
            ], generatedAt: stamp)
        }
        store.handleSnapshotEvent(.snapshot(truncated(2_000)))
        #expect(store.backgroundMergeCount == 1)
        #expect(store.snapshot.spaces[1].feed.count == 150)

        store.handleSnapshotEvent(.snapshot(truncated(3_000)))
        store.handleSnapshotEvent(.snapshot(truncated(4_000)))
        #expect(store.backgroundMergeCount == 1)
        #expect(store.snapshot.spaces[1].feed.count == 150)

        // A changed preview merges again.
        let grown = Array(full.suffix(2)) + [Self.item("beta-m-150", "new")]
        store.handleSnapshotEvent(.snapshot(Self.snapshot([
            athena,
            Self.space("beta", number: 1, feed: grown, updatedAt: 5_000, feedTotalCount: 151, feedTruncated: true),
        ], generatedAt: 5_000)))
        #expect(store.backgroundMergeCount == 2)
        #expect(store.snapshot.spaces[1].feed.last?.id == "beta-m-150")
        #expect(store.snapshot.spaces[1].feed.count == 150)
    }
}
