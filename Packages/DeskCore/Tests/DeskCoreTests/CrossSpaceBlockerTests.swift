import Foundation
import Testing
@testable import DeskCore

@Suite("CrossSpaceBlockerAndAlerts")
struct CrossSpaceBlockerTests {
    private final class LockedString: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: String

        init(_ initial: String) {
            self.storage = initial
        }

        var value: String {
            get { lock.withLock { storage } }
            set { lock.withLock { storage = newValue } }
        }
    }

    @MainActor
    private final class RecordingNotifier: DeskAlertNotifier {
        struct BlockedEvent {
            let space: Space
            let prompt: PermissionPrompt?
        }

        var decisions: [DecisionCard] = []
        var blocked: [BlockedEvent] = []

        func notifyNewDecision(_ card: DecisionCard) {
            decisions.append(card)
        }

        func notifySpaceBlocked(_ space: Space, prompt: PermissionPrompt?) {
            blocked.append(BlockedEvent(space: space, prompt: prompt))
        }
    }

    private func makeDefaults(_ name: String) -> UserDefaults {
        let suiteName = "dev.jn04.desk.tests.blocker.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeSpace(
        key: String,
        number: Int,
        label: String,
        isAthena: Bool = false,
        status: PaneStatus = .idle,
        blockedCount: Int = 0,
        blockedSince: String? = nil,
        local: Bool = false,
        paneId: String? = nil
    ) -> Space {
        let resolvedPaneId = paneId ?? "w\(number):p1"
        let pane = Pane(
            paneId: resolvedPaneId,
            workspaceId: "w\(number)",
            tabId: "t1",
            title: "\(label) Lead",
            agent: .claude,
            status: status,
            role: .coordinator,
            local: local,
            focused: true,
            updatedAt: 1_795_900_000_000
        )
        return Space(
            spaceKey: key,
            workspaceId: "w\(number)",
            number: number,
            label: label,
            isAthena: isAthena,
            focused: isAthena,
            status: status,
            summary: local ? "Secret summary" : "Summary",
            checklist: [],
            checklistSource: .live,
            ctxPct: 30,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: blockedCount,
            local: local,
            primaryPaneId: resolvedPaneId,
            panes: [pane],
            feed: [],
            artifacts: [],
            updatedAt: 1_795_900_000_000,
            blockedSince: blockedSince
        )
    }

    private func makePrompt(
        id: String,
        spaceKey: String,
        spaceLabel: String,
        paneId: String,
        text: String = "Allow Bash: npm test?",
        kind: PermissionPromptKind = .approval,
        detectedAt: Double = 1_795_900_000_000,
        local: Bool = false,
        options: [PromptOption]? = nil
    ) -> PermissionPrompt {
        PermissionPrompt(
            id: id,
            spaceKey: spaceKey,
            spaceLabel: spaceLabel,
            paneId: paneId,
            agent: .claude,
            promptText: text,
            kind: kind,
            detectedAt: detectedAt,
            local: local,
            options: options,
            allowOther: true
        )
    }

    private func makeDecision(
        id: String,
        spaceKey: String,
        space: String,
        question: String = "Ship build?",
        local: Bool = false,
        status: DecisionStatus = .open
    ) -> DecisionCard {
        DecisionCard(
            id: id,
            space: space,
            spaceKey: spaceKey,
            boundary: "deploy",
            paneId: "w1:p1",
            question: question,
            text: question,
            ifYes: "Ships",
            ifNo: "Holds",
            recommendation: "Yes",
            reason: "Ready",
            yesDefault: "Yes",
            group: 1,
            groupLabel: "Release",
            status: status,
            local: local,
            since: "2026-11-30T18:00:00Z",
            answeredBy: nil,
            answer: nil,
            answeredAt: nil
        )
    }

    private func makeSnapshot(
        spaces: [Space],
        permissions: [PermissionPrompt] = [],
        decisions: [DecisionCard] = [],
        herdrOnline: Bool = true,
        portKind: PortKind = .remote
    ) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1_795_900_000_000,
            port: portKind == .local ? 8765 : 8766,
            portKind: portKind,
            herdrOnline: herdrOnline,
            herdrError: nil,
            spaces: spaces,
            decisions: decisions,
            permissions: permissions,
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
    }

    @Test("SendPromptResponse decodes stillBlocked backward-compatibly across true, false, null, and omitted")
    func sendPromptResponseDecodesStillBlocked() throws {
        let withTrue = #"{"delivered":true,"paneId":"w5:p1","stillBlocked":true,"error":"Pane still waiting at prompt"}"#
        let r1 = try JSONDecoder().decode(SendPromptResponse.self, from: Data(withTrue.utf8))
        #expect(r1.delivered == true)
        #expect(r1.stillBlocked == true)
        #expect(r1.error == "Pane still waiting at prompt")

        let withFalse = #"{"delivered":true,"paneId":"w5:p1","stillBlocked":false}"#
        let r2 = try JSONDecoder().decode(SendPromptResponse.self, from: Data(withFalse.utf8))
        #expect(r2.stillBlocked == false)

        let withNull = #"{"delivered":true,"paneId":"w5:p1","stillBlocked":null}"#
        let r3 = try JSONDecoder().decode(SendPromptResponse.self, from: Data(withNull.utf8))
        #expect(r3.stillBlocked == nil)

        let legacy = #"{"delivered":true,"paneId":"w5:p1","mode":"tui_allow_once"}"#
        let r4 = try JSONDecoder().decode(SendPromptResponse.self, from: Data(legacy.utf8))
        #expect(r4.delivered == true)
        #expect(r4.stillBlocked == nil)
        #expect(r4.mode == "tui_allow_once")
    }

    @Test("respondToPermission and respondToPermissionOption treat stillBlocked == true or delivered == false as error and keep prompt visible")
    @MainActor
    func stillBlockedAndUndeliveredDoNotSucceed() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok",
            localUnlockSecret: nil,
            device: nil
        )

        let researchSpace = makeSpace(
            key: "research-app",
            number: 2,
            label: "RESEARCH APP",
            status: .blocked,
            blockedCount: 1,
            blockedSince: "2026-11-30T17:58:00Z",
            paneId: "w2:p1"
        )
        let prompt = makePrompt(
            id: "perm-w2:p1",
            spaceKey: "research-app",
            spaceLabel: "RESEARCH APP",
            paneId: "w2:p1",
            options: [PromptOption(key: "1", label: "Allow once", selected: true)]
        )
        let snapData = try JSONEncoder().encode(makeSnapshot(spaces: [researchSpace], permissions: [prompt]))

        let respondBody = LockedString(#"{"delivered":true,"paneId":"w2:p1","stillBlocked":true,"error":"Still blocked in Terminal — confirm manually."}"#)
        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/snapshot" {
                return (snapData, 200)
            }
            if req.url?.path == "/api/permissions/perm-w2:p1/respond" {
                return (Data(respondBody.value.utf8), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: makeDefaults("still-blocked")
        )
        await store.bootstrap()
        #expect(store.visiblePermissions.count == 1)

        // 1. stillBlocked == true on respondToPermission -> returns false, shows server error toast, keeps permission visible
        let ok1 = await store.respondToPermission(prompt, responseText: "allow_once")
        #expect(ok1 == false)
        #expect(store.toast?.isError == true)
        #expect(store.toast?.message == "Still blocked in Terminal — confirm manually.")
        #expect(store.visiblePermissions.count == 1)

        // 2. stillBlocked == true with nil error on respondToPermissionOption -> returns false, fallback Terminal guidance toast
        respondBody.value = #"{"delivered":true,"paneId":"w2:p1","stillBlocked":true}"#
        let ok2 = await store.respondToPermissionOption(prompt, option: PromptOption(key: "1", label: "Allow once"))
        #expect(ok2 == false)
        #expect(store.toast?.isError == true)
        #expect(store.toast?.message.contains("Terminal") == true)
        #expect(store.visiblePermissions.count == 1)

        // 3. delivered == false -> returns false, shows error toast
        respondBody.value = #"{"delivered":false,"paneId":"w2:p1","error":"Keystroke rejected by pane"}"#
        let ok3 = await store.respondToPermission(prompt, responseText: "allow_once")
        #expect(ok3 == false)
        #expect(store.toast?.isError == true)
        #expect(store.toast?.message == "Keystroke rejected by pane")
        #expect(store.visiblePermissions.count == 1)

        // 4. delivered == true, stillBlocked == false -> returns true, non-error toast
        respondBody.value = #"{"delivered":true,"paneId":"w2:p1","stillBlocked":false}"#
        let ok4 = await store.respondToPermissionOption(prompt, option: PromptOption(key: "1", label: "Allow once"))
        #expect(ok4 == true)
        #expect(store.toast?.isError == false)

        await store.snapshotStream.stop()
    }

    @Test("DeskAlertTracker alerts on initial connect for active blockers/decisions without re-alerting on identical polls, and re-arms after clear")
    func alertTrackerInitialConnectDedupeAndRearm() {
        var tracker = DeskAlertTracker()

        let athena = makeSpace(key: "athena", number: 0, label: "ATHENA", isAthena: true, status: .idle)
        let workerBlocked = makeSpace(
            key: "research-app",
            number: 2,
            label: "RESEARCH APP",
            status: .blocked,
            blockedCount: 1,
            blockedSince: "2026-11-30T17:58:00Z",
            paneId: "w2:p1"
        )
        let prompt = makePrompt(
            id: "perm-w2:p1",
            spaceKey: "research-app",
            spaceLabel: "RESEARCH APP",
            paneId: "w2:p1",
            text: "Run swift test?"
        )
        let decision = makeDecision(id: "D-10", spaceKey: "research-app", space: "RESEARCH APP")

        // First live snapshot on connect -> fires ONCE for already-active blocker + open decision
        let snap1 = makeSnapshot(spaces: [athena, workerBlocked], permissions: [prompt], decisions: [decision])
        let batch1 = tracker.ingest(snap1)
        #expect(batch1.newDecisions.map(\.id) == ["D-10"])
        #expect(batch1.newBlockers.count == 1)
        #expect(batch1.newBlockers[0].space.spaceKey == "research-app")
        #expect(batch1.newBlockers[0].prompt?.id == "perm-w2:p1")

        // Second identical poll -> ZERO duplicate alerts
        let batch2 = tracker.ingest(snap1)
        #expect(batch2.isEmpty)

        // Transient offline empty snapshot -> does NOT reset keys or re-alert on recovery
        let offlineSnap = makeSnapshot(spaces: [], permissions: [], decisions: [], herdrOnline: false)
        #expect(tracker.ingest(offlineSnap).isEmpty)
        #expect(tracker.ingest(snap1).isEmpty)

        // Blocker clears, decision stays open -> no new alerts
        let researchClear = makeSpace(key: "research-app", number: 2, label: "RESEARCH APP", status: .working, blockedCount: 0, paneId: "w2:p1")
        let snapClear = makeSnapshot(spaces: [athena, researchClear], permissions: [], decisions: [decision])
        #expect(tracker.ingest(snapClear).isEmpty)

        // RESEARCH APP blocks again later -> re-alerts ONCE; decision D-10 still does NOT re-alert
        let batchReblock = tracker.ingest(snap1)
        #expect(batchReblock.newDecisions.isEmpty)
        #expect(batchReblock.newBlockers.count == 1)
        #expect(batchReblock.newBlockers[0].space.spaceKey == "research-app")
    }

    @Test("DeskAlertTracker redacts private local Space alerts and never replays on Face ID unlock")
    @MainActor
    func alertTrackerPrivateSpaceRedactionAndUnlockStability() {
        var tracker = DeskAlertTracker()

        let lockedTax = makeSpace(
            key: "tax",
            number: 9,
            label: "TAX 2026",
            status: .blocked,
            blockedCount: 1,
            blockedSince: "2026-11-30T17:55:00Z",
            local: true,
            paneId: "w9:p1"
        )
        let privateDecision = makeDecision(
            id: "D-99",
            spaceKey: "tax",
            space: "TAX 2026",
            question: "File confidential return with secret EIN 12-3456789?",
            local: false // Even if server forgot card.local, owning Space is local -> must redact!
        )

        // 1. Locked snapshot (redacted permissions absent)
        let lockedSnap = DeskStore.redactedSnapshotForLockedState(
            makeSnapshot(spaces: [lockedTax], permissions: [], decisions: [privateDecision])
        )
        let batchLocked = tracker.ingest(lockedSnap)
        #expect(batchLocked.newBlockers.count == 1)
        #expect(batchLocked.newBlockers[0].prompt == nil)
        #expect(batchLocked.newBlockers[0].space.isPrivateLocal == true)
        #expect(batchLocked.newBlockers[0].space.label == "Private Space")
        #expect(CrossSpaceBlockerEvaluator.notificationTitle(for: batchLocked.newBlockers[0].space) == "Action Needed • Private Space")
        #expect(CrossSpaceBlockerEvaluator.notificationBody(for: batchLocked.newBlockers[0].space, prompt: batchLocked.newBlockers[0].prompt) == "Private Space needs confirmation in Desk.")

        #expect(batchLocked.newDecisions.count == 1)
        #expect(batchLocked.newDecisions[0].local == true)
        #expect(batchLocked.newDecisions[0].space == "Private Space")
        #expect(!batchLocked.newDecisions[0].question.contains("EIN"))

        // 2. Unlocked snapshot (now includes private PermissionPrompt) -> MUST NOT replay alert!
        let privatePerm = makePrompt(
            id: "perm-w9:p1",
            spaceKey: "tax",
            spaceLabel: "TAX 2026",
            paneId: "w9:p1",
            text: "Upload secret-tax-return.pdf?",
            local: true
        )
        let unlockedSnap = makeSnapshot(spaces: [lockedTax], permissions: [privatePerm], decisions: [privateDecision])
        let batchUnlocked = tracker.ingest(unlockedSnap)
        #expect(batchUnlocked.isEmpty)

        // 3. Fresh tracker receiving unlocked private snapshot directly -> STILL redacts prompt & space label!
        var freshTracker = DeskAlertTracker()
        let directBatch = freshTracker.ingest(unlockedSnap)
        #expect(directBatch.newBlockers.count == 1)
        #expect(directBatch.newBlockers[0].prompt == nil)
        #expect(directBatch.newBlockers[0].space.label == "Private Space")
        #expect(directBatch.newDecisions.count == 1)
        #expect(directBatch.newDecisions[0].space == "Private Space")
        #expect(!directBatch.newDecisions[0].question.contains("EIN"))
    }

    @Test("DeskStore dispatches initial connect alert through notifier and resets on unpair")
    @MainActor
    func storeDispatchesInitialBlockerAlertAndRoutesBySpaceKey() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok",
            localUnlockSecret: nil,
            device: nil
        )

        let athena = makeSpace(key: "athena", number: 0, label: "ATHENA", isAthena: true, status: .idle)
        let researchSpace = makeSpace(
            key: "research-app",
            number: 2,
            label: "RESEARCH APP",
            status: .blocked,
            blockedCount: 1,
            blockedSince: "2026-11-30T17:58:00Z",
            paneId: "w2:p1"
        )
        let prompt = makePrompt(
            id: "perm-w2:p1",
            spaceKey: "research-app",
            spaceLabel: "RESEARCH APP",
            paneId: "w2:p1",
            text: "Allow writing report.md?"
        )
        let snapData = try JSONEncoder().encode(makeSnapshot(spaces: [athena, researchSpace], permissions: [prompt]))

        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/snapshot" {
                return (snapData, 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let notifier = RecordingNotifier()
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: makeDefaults("store-alerts")
        )
        store.notifier = notifier

        // Simulate notification tap before snapshots load (cold launch routing)
        let immediateMatch = store.selectSpace(byKey: "research-app", tab: .feed)
        #expect(immediateMatch == false)

        await store.bootstrap()
        #expect(store.currentSpace?.spaceKey == "research-app")
        #expect(notifier.blocked.count == 1)
        #expect(notifier.blocked[0].space.spaceKey == "research-app")
        #expect(notifier.blocked[0].prompt?.promptText == "Allow writing report.md?")

        // Refresh with identical snapshot -> zero duplicate notifications
        await store.refreshNow()
        #expect(notifier.blocked.count == 1)

        // Switching Space by key works immediately once loaded
        #expect(store.selectSpace(byKey: "athena", tab: .terminal) == true)
        #expect(store.currentSpace?.spaceKey == "athena")
        #expect(store.selectedTab == .terminal)
        #expect(store.otherSpaceBlockedPermissions.map(\.id) == ["perm-w2:p1"])

        // Stale notification for a closed/unknown Space after snapshots have loaded leaves selection untouched
        #expect(store.selectSpace(byKey: "closed-space", tab: .feed) == false)
        #expect(store.selectedSpaceKey == "athena")
        #expect(store.selectedTab == .terminal)

        // Current Space blocker is included in crossSpaceBlockers when viewing the blocked Space
        #expect(store.selectSpace(byKey: "research-app", tab: .feed) == true)
        #expect(store.crossSpaceBlockers.currentSpaceCount == 1)
        #expect(store.crossSpaceBlockers.items.first?.spaceKey == "research-app")
        #expect(store.crossSpaceBlockers.items.first?.isCurrentSpace == true)

        await store.unpair()
        await store.snapshotStream.stop()
    }

    @Test("CrossSpaceBlockerEvaluator orders current Space first, then oldest waiting, and enforces fail-closed privacy")
    func crossSpaceBlockerOrderingPrivacyAndFormatting() {
        let athena = makeSpace(key: "athena", number: 0, label: "ATHENA", isAthena: true, status: .idle)
        let researchSpace = makeSpace(
            key: "research-app",
            number: 2,
            label: "RESEARCH APP",
            status: .blocked,
            blockedCount: 1,
            blockedSince: "2026-11-30T17:50:00Z",
            paneId: "w2:p1"
        )
        let checkoutSpace = makeSpace(
            key: "checkout-app",
            number: 3,
            label: "CHECKOUT APP",
            status: .blocked,
            blockedCount: 1,
            blockedSince: "2026-11-30T17:58:00Z",
            paneId: "w3:p1"
        )
        let tax = makeSpace(
            key: "tax",
            number: 4,
            label: "TAX",
            status: .blocked,
            blockedCount: 1,
            blockedSince: "2026-11-30T17:55:00Z",
            local: true,
            paneId: "w4:p1"
        )

        let pResearch = makePrompt(id: "perm-w2:p1", spaceKey: "research-app", spaceLabel: "RESEARCH APP", paneId: "w2:p1")
        let pCheckout = makePrompt(id: "perm-w3:p1", spaceKey: "checkout-app", spaceLabel: "CHECKOUT APP", paneId: "w3:p1")
        let pTax = makePrompt(id: "perm-w4:p1", spaceKey: "tax", spaceLabel: "TAX", paneId: "w4:p1", text: "Secret filing prompt", local: true)

        let snap = makeSnapshot(spaces: [athena, researchSpace, checkoutSpace, tax], permissions: [pCheckout, pTax, pResearch])

        // Viewing ATHENA while locked: oldest first -> RESEARCH APP (17:50), locked TAX (17:55), CHECKOUT APP (17:58)
        let lockedSummary = CrossSpaceBlockerEvaluator.summarize(
            snapshot: snap,
            currentSpaceKey: "athena",
            canAccessLocalSpaces: false
        )
        #expect(lockedSummary.totalCount == 3)
        #expect(lockedSummary.currentSpaceCount == 0)
        #expect(lockedSummary.otherSpaceCount == 3)
        #expect(lockedSummary.hasLockedPrivateBlocker == true)
        #expect(lockedSummary.items.map(\.spaceKey) == ["research-app", "tax", "checkout-app"])
        #expect(lockedSummary.items[1].isLocked == true)
        #expect(lockedSummary.items[1].prompt == nil)
        #expect(lockedSummary.items[1].lockedSpace?.spaceKey == "tax")

        // Viewing CHECKOUT APP while unlocked: current Space (CHECKOUT APP) comes first, then RESEARCH APP (17:50), then unlocked TAX (17:55)
        let unlockedSummary = CrossSpaceBlockerEvaluator.summarize(
            snapshot: snap,
            currentSpaceKey: "checkout-app",
            canAccessLocalSpaces: true
        )
        #expect(unlockedSummary.totalCount == 3)
        #expect(unlockedSummary.currentSpaceCount == 1)
        #expect(unlockedSummary.otherSpaceCount == 2)
        #expect(unlockedSummary.hasLockedPrivateBlocker == false)
        #expect(unlockedSummary.items.map(\.spaceKey) == ["checkout-app", "research-app", "tax"])
        #expect(unlockedSummary.items[2].isLocked == false)
        #expect(unlockedSummary.items[2].prompt?.promptText == "Secret filing prompt")

        // otherSpaceBlockedPermissions excludes currentSpace
        let others = CrossSpaceBlockerEvaluator.otherSpaceBlockedPermissions(
            snapshot: snap,
            currentSpaceKey: "research-app",
            canAccessLocalSpaces: false
        )
        #expect(others.map(\.spaceKey) == ["checkout-app"])

        // Elapsed wait time formatting
        let base = Date(timeIntervalSince1970: 1_795_900_000)
        #expect(CrossSpaceBlockerEvaluator.waitingElapsedLabel(since: nil, now: base) == nil)
        #expect(CrossSpaceBlockerEvaluator.waitingElapsedLabel(since: base.addingTimeInterval(30), now: base) == "waiting <1m")
        #expect(CrossSpaceBlockerEvaluator.waitingElapsedLabel(since: base.addingTimeInterval(-45), now: base) == "waiting <1m")
        #expect(CrossSpaceBlockerEvaluator.waitingElapsedLabel(since: base.addingTimeInterval(-125), now: base) == "waiting 2m")
        #expect(CrossSpaceBlockerEvaluator.waitingElapsedLabel(since: base.addingTimeInterval(-3600), now: base) == "waiting 1h")
        #expect(CrossSpaceBlockerEvaluator.waitingElapsedLabel(since: base.addingTimeInterval(-4500), now: base) == "waiting 1h 15m")

        // Snippet cleaning & truncation
        let multiLinePrompt = makePrompt(
            id: "perm-m",
            spaceKey: "research-app",
            spaceLabel: "RESEARCH APP",
            paneId: "w2:p1",
            text: "\n   Line 1  \n\n  Line 2\n  Line 3\n  Line 4\n"
        )
        #expect(CrossSpaceBlockerEvaluator.compactSnippet(for: multiLinePrompt, maxLines: 3) == "Line 1\nLine 2\nLine 3")
        #expect(CrossSpaceBlockerEvaluator.isSnippetTruncated(for: multiLinePrompt, maxLines: 3) == true)

        // Notification copy privacy check (fail-closed if EITHER space or prompt is local)
        #expect(CrossSpaceBlockerEvaluator.notificationTitle(for: researchSpace) == "Action Needed • RESEARCH APP")
        #expect(CrossSpaceBlockerEvaluator.notificationBody(for: researchSpace, prompt: pResearch) == "Allow Bash: npm test?")
        #expect(CrossSpaceBlockerEvaluator.notificationTitle(for: tax) == "Action Needed • Private Space")
        #expect(CrossSpaceBlockerEvaluator.notificationBody(for: tax, prompt: pTax) == "Private Space needs confirmation in Desk.")
        #expect(CrossSpaceBlockerEvaluator.notificationBody(for: researchSpace, prompt: pTax) == "Private Space needs confirmation in Desk.")
    }

    @Test("sortedSpaces honors Herdr number ordering even when ATHENA is moved below another Space")
    func sortedSpacesHonorsNumberOrder() {
        let s1 = makeSpace(key: "alpha", number: 1, label: "ALPHA", isAthena: false, status: .idle)
        let s2 = makeSpace(key: "athena", number: 2, label: "ATHENA", isAthena: true, status: .idle)
        let s3 = makeSpace(key: "desk", number: 3, label: "DESK V2", isAthena: false, status: .idle)
        let snap = makeSnapshot(spaces: [s3, s2, s1])
        #expect(snap.sortedSpaces.map(\.spaceKey) == ["alpha", "athena", "desk"])
    }

    @Test("DeskStore.reorderedWorkspaceIds computes exact drag reorder sequence")
    @MainActor
    func reorderedWorkspaceIdsHelper() {
        #expect(DeskStore.reorderedWorkspaceIds(["w1", "w2", "w3"], moving: "w3", to: "w1") == ["w3", "w1", "w2"])
        #expect(DeskStore.reorderedWorkspaceIds(["w1", "w2", "w3"], moving: "w1", to: "w3") == ["w2", "w3", "w1"])
        #expect(DeskStore.reorderedWorkspaceIds(["w1", "w2"], moving: "w1", to: "w1") == nil)
        #expect(DeskStore.reorderedWorkspaceIds(["w1", "w2"], moving: "w9", to: "w1") == nil)
    }

    @Test("DeskStore.reorderSpaces updates optimistically, posts /api/spaces/reorder, and rolls back on failure")
    @MainActor
    func storeReorderOptimisticAndRollback() async throws {
        final class ReorderMockState: @unchecked Sendable {
            private let lock = NSLock()
            var snapshot: DeskSnapshot
            var recordedPayloads: [[String]] = []
            var failReorder = false
            init(snapshot: DeskSnapshot) { self.snapshot = snapshot }
            func withLock<T>(_ body: (ReorderMockState) throws -> T) rethrows -> T {
                lock.lock()
                defer { lock.unlock() }
                return try body(self)
            }
        }

        let defaults = makeDefaults("store-reorder")
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let s1 = makeSpace(key: "athena", number: 1, label: "ATHENA", isAthena: true, status: .idle)
        let s2 = makeSpace(key: "alpha", number: 2, label: "ALPHA", isAthena: false, status: .idle)
        let s3 = makeSpace(key: "desk-v2", number: 3, label: "DESK V2", isAthena: false, status: .idle)
        let reorderedSpaces = [
            Space(
                spaceKey: s3.spaceKey, workspaceId: s3.workspaceId, number: 1, label: s3.label,
                isAthena: false, focused: false, status: .idle, summary: "", checklist: [],
                checklistSource: .live, ctxPct: nil, activeOffload: nil, paneCount: 1, tabCount: 1,
                openDecisionCount: 0, blockedCount: 0, local: false, primaryPaneId: s3.primaryPaneId,
                panes: [], feed: [], artifacts: [], updatedAt: s3.updatedAt,
                lastFinishedAt: nil, blockedSince: nil, lastLine: nil, gitBranch: nil, queuedPrompts: []
            ),
            Space(
                spaceKey: s1.spaceKey, workspaceId: s1.workspaceId, number: 2, label: s1.label,
                isAthena: true, focused: false, status: .idle, summary: "", checklist: [],
                checklistSource: .live, ctxPct: nil, activeOffload: nil, paneCount: 1, tabCount: 1,
                openDecisionCount: 0, blockedCount: 0, local: false, primaryPaneId: s1.primaryPaneId,
                panes: [], feed: [], artifacts: [], updatedAt: s1.updatedAt,
                lastFinishedAt: nil, blockedSince: nil, lastLine: nil, gitBranch: nil, queuedPrompts: []
            ),
            Space(
                spaceKey: s2.spaceKey, workspaceId: s2.workspaceId, number: 3, label: s2.label,
                isAthena: false, focused: false, status: .idle, summary: "", checklist: [],
                checklistSource: .live, ctxPct: nil, activeOffload: nil, paneCount: 1, tabCount: 1,
                openDecisionCount: 0, blockedCount: 0, local: false, primaryPaneId: s2.primaryPaneId,
                panes: [], feed: [], artifacts: [], updatedAt: s2.updatedAt,
                lastFinishedAt: nil, blockedSince: nil, lastLine: nil, gitBranch: nil, queuedPrompts: []
            ),
        ]
        let state = ReorderMockState(snapshot: makeSnapshot(spaces: [s1, s2, s3]))
        let reorderedSnap = makeSnapshot(spaces: reorderedSpaces)

        let transport = MockHTTPTransport()
        transport.handler = { req in
            let path = req.url?.path ?? ""
            if path == "/api/spaces/reorder" {
                let fail = state.withLock { box -> Bool in
                    if let body = req.httpBody,
                       let decoded = try? JSONDecoder().decode(SpaceReorderRequest.self, from: body) {
                        box.recordedPayloads.append(decoded.workspaceIds)
                    }
                    if !box.failReorder {
                        box.snapshot = reorderedSnap
                    }
                    return box.failReorder
                }
                if fail {
                    return (Data(#"{"ok":false,"refused":true,"error":"reorder refused"}"#.utf8), 400)
                }
                return (Data(#"{"ok":true,"workspaceIds":["w3","w1","w2"]}"#.utf8), 200)
            }
            let snap = state.withLock { $0.snapshot }
            let data = try JSONEncoder().encode(snap)
            return (data, 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults
        )
        await store.bootstrap()
        #expect(store.sortedSpaces.map(\.workspaceId) == ["w1", "w2", "w3"])

        let ok = await store.moveSpace(workspaceId: "w3", to: "w1")
        #expect(ok == true)
        #expect(state.withLock { $0.recordedPayloads } == [["w3", "w1", "w2"]])
        #expect(store.sortedSpaces.map(\.workspaceId) == ["w3", "w1", "w2"])

        state.withLock { $0.failReorder = true }
        let failed = await store.moveSpace(store.sortedSpaces[0], delta: 1)
        #expect(failed == false)
        #expect(store.sortedSpaces.map(\.workspaceId) == ["w3", "w1", "w2"])
        #expect(store.toast?.isError == true)
        await store.snapshotStream.stop()
    }

    @Test("DeskAlertTracker deduplicates generic space:<key> blocker upgrading to perm:<key>:<id>")
    func alertTrackerDeduplicatesSpaceToPermUpgrade() {
        var tracker = DeskAlertTracker()
        let blockedSpace = makeSpace(key: "alpha", number: 1, label: "ALPHA", status: .blocked)
        let snap1 = makeSnapshot(spaces: [blockedSpace])
        let batch1 = tracker.ingest(snap1)
        #expect(batch1.newBlockers.count == 1)

        let perm = makePrompt(
            id: "perm-w1:p1",
            spaceKey: "alpha",
            spaceLabel: "ALPHA",
            paneId: "w1:p1",
            text: "Do you want to proceed?\n1. Yes\n2. No"
        )
        let snap2 = makeSnapshot(spaces: [blockedSpace], permissions: [perm])
        let batch2 = tracker.ingest(snap2)
        #expect(batch2.newBlockers.isEmpty)
    }
}
