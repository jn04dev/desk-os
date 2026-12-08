import Foundation
import Testing
@testable import DeskCore

@Suite("OptimisticFeedSend")
struct OptimisticFeedSendTests {
    private func makeSpace(
        spaceKey: String = "desk-ios",
        label: String = "DESK IOS",
        local: Bool = false,
        status: PaneStatus = .waiting,
        feed: [FeedItem] = []
    ) -> Space {
        Space(
            spaceKey: spaceKey,
            workspaceId: "w-\(spaceKey)",
            number: 1,
            label: label,
            isAthena: false,
            focused: true,
            status: status,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: 25,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: local,
            primaryPaneId: "w1:p1",
            panes: [
                Pane(
                    paneId: "w1:p1",
                    workspaceId: "w-\(spaceKey)",
                    tabId: "t1",
                    title: "Lead",
                    agent: .agy,
                    status: status,
                    local: local
                )
            ],
            feed: feed,
            artifacts: [],
            updatedAt: 0
        )
    }

    private func makeSnapshot(spaces: [Space], portKind: PortKind = .remote) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1,
            port: portKind == .local ? 8765 : 8766,
            portKind: portKind,
            herdrOnline: true,
            herdrError: nil,
            spaces: spaces,
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
    }

    @Test("Unwraps Desk v2 prompt envelopes and normalizes text reliably")
    func unwrapsDeskEnvelopesAndNormalizes() {
        #expect(
            OptimisticFeedSendReconciler.unwrapDeskPromptEnvelope(#"Owner (via Desk v2, 12:41): "Check the build""#)
                == "Check the build"
        )
        #expect(
            OptimisticFeedSendReconciler.unwrapDeskPromptEnvelope("Owner (via Desk, 09:05): \u{201C}Ship 1.0.8\u{201D}")
                == "Ship 1.0.8"
        )
        #expect(
            OptimisticFeedSendReconciler.matchesUserFeedText(
                sentText: "Check   the\nbuild",
                feedText: #"Owner (via Desk v2, 12:41): "check the build""#
            )
        )
        #expect(
            OptimisticFeedSendReconciler.matchesUserFeedText(
                sentText: String(repeating: "a", count: 40),
                feedText: #"Owner (via Desk v2, 12:41): ""# + String(repeating: "a", count: 28) + "... [Truncated at 24,000 chars; open Terminal for full output]\""
            )
        )
        #expect(
            !OptimisticFeedSendReconciler.matchesUserFeedText(
                sentText: "Ship 1.0.8",
                feedText: #"Owner (via Desk v2, 12:41): "Run tests""#
            )
        )
        // Strict normalized equality prevents short prompts like "yes" from matching unrelated longer turns.
        #expect(
            !OptimisticFeedSendReconciler.matchesUserFeedText(
                sentText: "yes",
                feedText: #"Owner (via Desk v2, 12:41): "yes, but first revert X""#
            )
        )
    }

    @Test("Reconciles wrapped user messages while ignoring pre-existing identical messages in baselineFeedIds")
    func reconcilesWrappedMatchAndIgnoresBaselineDuplicates() {
        let t0 = Date(timeIntervalSince1970: 1_764_445_200) // 2025-11-29T19:40:00Z
        let oldYes = FeedItem(
            id: "u-old",
            paneId: "w1:p1",
            role: .user,
            text: #"Owner (via Desk v2, 12:30): "yes""#,
            at: "2025-11-29T19:30:00Z",
            local: false
        )
        let pending = OptimisticFeedSend(
            id: "opt-1",
            spaceKey: "desk-ios",
            paneId: "w1:p1",
            text: "yes",
            isLocal: false,
            sentAt: t0,
            baselineFeedIds: ["u-old"],
            phase: .delivered
        )

        // Pre-existing identical message MUST NOT clear the new optimistic bubble.
        let beforeArrival = OptimisticFeedSendReconciler.reconcile(
            pending: [pending],
            against: [oldYes],
            now: t0.addingTimeInterval(2)
        )
        #expect(beforeArrival.count == 1)

        // Newly arrived wrapped user message reconciles immediately.
        let newYes = FeedItem(
            id: "u-new",
            paneId: "w1:p1",
            role: .user,
            text: #"Owner (via Desk v2, 12:40): "yes""#,
            at: "2025-11-29T19:40:01Z",
            local: false
        )
        let afterArrival = OptimisticFeedSendReconciler.reconcile(
            pending: [pending],
            against: [oldYes, newYes],
            now: t0.addingTimeInterval(3)
        )
        #expect(afterArrival.isEmpty)
    }

    @Test("Reconciles consecutive optimistic sends 1-to-1 without dropping the second prompt")
    func reconcilesRapidConsecutiveSendsOneToOne() {
        let t0 = Date(timeIntervalSince1970: 1_764_445_200)
        let first = OptimisticFeedSend(
            id: "opt-1",
            spaceKey: "desk-ios",
            paneId: "w1:p1",
            text: "First task",
            isLocal: false,
            sentAt: t0,
            baselineFeedIds: ["u0"],
            phase: .delivered
        )
        let second = OptimisticFeedSend(
            id: "opt-2",
            spaceKey: "desk-ios",
            paneId: "w1:p1",
            text: "Second task",
            isLocal: false,
            sentAt: t0.addingTimeInterval(0.3),
            baselineFeedIds: ["u0"],
            phase: .delivered
        )

        // Only the first prompt arrives (with timestamp > second.sentAt); second must stay pending.
        let firstReal = FeedItem(
            id: "u1",
            paneId: "w1:p1",
            role: .user,
            text: #"Owner (via Desk v2, 12:40): "First task""#,
            at: "2025-11-29T19:40:01.000Z",
            local: false
        )
        let remaining = OptimisticFeedSendReconciler.reconcile(
            pending: [first, second],
            against: [firstReal],
            now: t0.addingTimeInterval(2)
        )
        #expect(remaining.map(\.id) == ["opt-2"])
    }

    @Test("Reconciles on post-send user/assistant timestamps and 20s timeout fallback")
    func reconcilesOnPostSendTimestampsAndTimeout() {
        let t0 = Date(timeIntervalSince1970: 1_764_445_200.400) // 2025-11-29T19:40:00.400Z
        let pending = OptimisticFeedSend(
            id: "opt-1",
            spaceKey: "desk-ios",
            paneId: "w1:p1",
            text: "Summarize status",
            isLocal: false,
            sentAt: t0,
            baselineFeedIds: [],
            phase: .delivered
        )

        // Pre-send assistant message (before sentAt) must NOT reconcile.
        let oldAssistant = FeedItem(
            id: "a-old",
            paneId: "w1:p1",
            role: .assistant,
            text: "Earlier reply",
            at: "2025-11-29T19:39:59.900Z",
            local: false
        )
        #expect(
            OptimisticFeedSendReconciler.reconcile(
                pending: [pending],
                against: [oldAssistant],
                now: t0.addingTimeInterval(5)
            ).count == 1
        )

        // Activity-only items do NOT prematurely reconcile the user bubble.
        let activity = FeedItem(
            id: "act-1",
            paneId: "w1:p1",
            role: .activity,
            text: "Reading files",
            at: "2025-11-29T19:40:02.000Z",
            local: false
        )
        // Post-send items from a DIFFERENT pane must NOT clear this pane's optimistic bubble.
        let otherPaneAssistant = FeedItem(
            id: "a-other-pane",
            paneId: "w1:p2",
            role: .assistant,
            text: "Worker pane reply",
            at: "2025-11-29T19:40:03.000Z",
            local: false
        )
        #expect(
            OptimisticFeedSendReconciler.reconcile(
                pending: [pending],
                against: [oldAssistant, activity, otherPaneAssistant],
                now: t0.addingTimeInterval(5)
            ).count == 1
        )

        // While still `.sending`, timestamp-only fallback must NOT clear on unrelated post-send user messages.
        let stillSending = OptimisticFeedSend(
            id: "opt-sending",
            spaceKey: "desk-ios",
            paneId: "w1:p1",
            text: "Ship 1.0.8",
            isLocal: false,
            sentAt: t0,
            baselineFeedIds: [],
            phase: .sending
        )
        let unrelatedUser = FeedItem(
            id: "u-unrelated",
            paneId: "w1:p1",
            role: .user,
            text: "Different prompt from desktop",
            at: "2025-11-29T19:40:02.000Z",
            local: false
        )
        #expect(
            OptimisticFeedSendReconciler.reconcile(
                pending: [stillSending],
                against: [unrelatedUser],
                now: t0.addingTimeInterval(2)
            ).count == 1
        )

        // Whole-second ISO timestamp at the same second as sentAt reconciles cleanly on assistant reply.
        let postAssistant = FeedItem(
            id: "a-new",
            paneId: "w1:p1",
            role: .assistant,
            text: "All green.",
            at: "2025-11-29T19:40:00Z",
            local: false
        )
        #expect(
            OptimisticFeedSendReconciler.reconcile(
                pending: [pending],
                against: [oldAssistant, postAssistant],
                now: t0.addingTimeInterval(3)
            ).isEmpty
        )

        // 20s timeout fallback clears lingering bubbles even if no feed items arrive.
        #expect(
            OptimisticFeedSendReconciler.reconcile(
                pending: [pending],
                against: [],
                now: t0.addingTimeInterval(19.9)
            ).count == 1
        )
        #expect(
            OptimisticFeedSendReconciler.reconcile(
                pending: [pending],
                against: [],
                now: t0.addingTimeInterval(20.0)
            ).isEmpty
        )
    }

    private final class AsyncPromptTestTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _handler: (@Sendable (URLRequest) async throws -> (Data, Int))?

        var handler: (@Sendable (URLRequest) async throws -> (Data, Int))? {
            get { lock.withLock { _handler } }
            set { lock.withLock { _handler = newValue } }
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let fn = handler
            let (data, status) = try await (fn?(request) ?? (Data(), 200))
            let url = request.url ?? URL(string: "https://desk.example.ts.net/")!
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (data, response)
        }
    }

    @MainActor
    private final class SendLifecycleTestState {
        var currentNow: Date
        var currentSnap: DeskSnapshot
        var shouldFailSend = false
        var observedSendingMidFlight = false

        init(currentNow: Date, currentSnap: DeskSnapshot) {
            self.currentNow = currentNow
            self.currentSnap = currentSnap
        }
    }

    @Test("DeskStore.sendPrompt enqueues optimistically, transitions to delivered, reconciles on snapshot, and rolls back on failure")
    @MainActor
    func storeSendLifecycleAndRollback() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        let serverURL = URL(string: "https://desk.example.ts.net/")!
        try await auth.savePairing(
            serverURL: serverURL,
            bearerToken: "tok",
            localUnlockSecret: nil,
            device: nil
        )

        let state = SendLifecycleTestState(
            currentNow: Date(timeIntervalSince1970: 1_764_445_200),
            currentSnap: makeSnapshot(spaces: [makeSpace()])
        )

        let transport = AsyncPromptTestTransport()
        let defaults = UserDefaults(suiteName: "OptimisticStoreTests-\(UUID().uuidString)")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults,
            nowProvider: { state.currentNow },
            optimisticSendTimeoutInterval: 20.0
        )

        transport.handler = { req in
            if req.url?.path == "/api/snapshot" {
                let snap = await MainActor.run { state.currentSnap }
                return (try JSONEncoder().encode(snap), 200)
            }
            if req.url?.path == "/api/prompt" {
                // Verify optimistic send is ALREADY present in `.sending` phase while HTTP is in flight!
                let fail = await MainActor.run {
                    let midFlight = store.optimisticSends(for: store.currentSpace)
                    state.observedSendingMidFlight = (midFlight.count == 1 && midFlight[0].phase == .sending)
                    return state.shouldFailSend
                }
                if fail {
                    return (Data(#"{"delivered":false,"error":"Pane blocked on approval"}"#.utf8), 409)
                }
                return (Data(#"{"delivered":true,"paneId":"w1:p1"}"#.utf8), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        await store.bootstrap()
        #expect(store.optimisticSends(for: store.currentSpace).isEmpty)

        // 1) Successful send: `.sending` mid-flight -> `.delivered` after response -> cleared once wrapped feed item arrives.
        let ok = await store.sendPrompt(text: "Ship Desk 1.0.8")
        #expect(ok)
        #expect(state.observedSendingMidFlight)
        let afterSend = store.optimisticSends(for: store.currentSpace)
        #expect(afterSend.count == 1)
        #expect(afterSend[0].phase == .delivered)
        #expect(afterSend[0].text == "Ship Desk 1.0.8")

        // Feed updates with Desk v2 wrapped message -> optimistic send reconciles cleanly.
        state.currentNow = state.currentNow.addingTimeInterval(2)
        state.currentSnap = makeSnapshot(spaces: [
            makeSpace(feed: [
                FeedItem(
                    id: "u-real-1",
                    paneId: "w1:p1",
                    role: .user,
                    text: #"Owner (via Desk v2, 12:40): "Ship Desk 1.0.8""#,
                    at: "2025-11-29T19:40:01Z",
                    local: false
                )
            ])
        ])
        await store.refreshNow()
        #expect(store.optimisticSends(for: store.currentSpace).isEmpty)

        // 2) Failed send (409 conflict): rolls back optimistic bubble immediately.
        state.shouldFailSend = true
        let failed = await store.sendPrompt(text: "Should roll back")
        #expect(!failed)
        #expect(store.optimisticSends(for: store.currentSpace).isEmpty)

        // 3) Timeout expiry cleans up lingering optimistic sends automatically.
        state.shouldFailSend = false
        let ok2 = await store.sendPrompt(text: "Will time out")
        #expect(ok2)
        #expect(store.optimisticSends(for: store.currentSpace).count == 1)
        store.reconcileOptimisticSends(now: state.currentNow.addingTimeInterval(21))
        #expect(store.optimisticSends(for: store.currentSpace).isEmpty)

        await store.snapshotStream.stop()
    }

    @Test("DeskStore sends prompts smoothly when paired and scrubs optimistic sends on unpair")
    @MainActor
    func storeOptimisticSendsCleanLifecycle() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        let serverURL = URL(string: "https://desk.example.ts.net/")!
        try await auth.savePairing(
            serverURL: serverURL,
            bearerToken: "tok",
            localUnlockSecret: nil,
            device: nil
        )

        let publicSpace = makeSpace(spaceKey: "public", label: "PUBLIC", local: false)
        let privateSpace = makeSpace(spaceKey: "tax", label: "TAX", local: true)
        let snap = makeSnapshot(spaces: [publicSpace, privateSpace], portKind: .remote)

        let transport = MockHTTPTransport()
        transport.handler = { req in
            switch req.url?.path {
            case "/api/snapshot":
                return (try JSONEncoder().encode(snap), 200)
            case "/api/prompt":
                return (Data(#"{"delivered":true,"paneId":"w1:p1"}"#.utf8), 200)
            default:
                return (Data(#"{"ok":true}"#.utf8), 200)
            }
        }

        let defaults = UserDefaults(suiteName: "OptimisticPrivacyTests-\(UUID().uuidString)")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults
        )

        await store.bootstrap()
        #expect(store.canAccessLocalSpaces)

        store.selectSpace(publicSpace)
        #expect(await store.sendPrompt(text: "Public ping"))
        store.selectSpace(privateSpace)
        #expect(await store.sendPrompt(text: "Private tax ping"))

        #expect(store.optimisticSends(for: publicSpace).count == 1)
        #expect(store.optimisticSends(for: privateSpace).count == 1)

        await store.unpair()
        #expect(store.optimisticSendsBySpace.isEmpty)
    }
}
