import Foundation
import Observation
import Testing
@testable import DeskCore

/// Deferred Approvals (JND-167): what the app reads from the server, what may be ticked for a bulk
/// approval, what a locked device may see, and that the Approvals stack never re-runs the rail around it.
@Suite("Deferred approvals (JND-167)")
@MainActor
struct DeferredApprovalsTests {
    typealias F = DeskChromeStateTests

    // MARK: - Fixtures

    static func item(
        _ id: String,
        status: DeferredApprovalStatus = .pending,
        category: DeferredApprovalCategory = .cleanup,
        bulk: Bool = true,
        drift: String? = nil,
        replayable: Bool = true,
        queuedForRun: Bool = false,
        spaceId: String = "w-alpha",
        updatedAt: Double = 1,
        local: Bool = false
    ) -> DeferredApproval {
        DeferredApproval(
            id: id,
            status: status,
            category: category,
            bulkEligible: bulk,
            title: "rm \(id)",
            command: "rm -rf \(id)",
            cwd: "/Users/alice/Code/garage",
            driftWarning: drift,
            replayable: replayable,
            queuedForRun: queuedForRun,
            spaceId: spaceId,
            spaceLabel: "Garage",
            updatedAt: updatedAt,
            local: local
        )
    }

    static func fleet(_ items: [DeferredApproval]?, betaLocal: Bool = false, alphaTail: String = "a0", generatedAt: Double = 1_000) -> DeskSnapshot {
        let base = F.snapshot(
            [
                F.space("alpha", number: 1, feed: F.feed("alpha", tail: alphaTail), updatedAt: generatedAt),
                F.space("beta", number: 2, feed: F.feed("beta"), local: betaLocal, updatedAt: generatedAt),
            ],
            generatedAt: generatedAt
        )
        return items.map { base.replacingApprovals(ApprovalsSummary(items: $0)) } ?? base
    }

    static func store(_ items: [DeferredApproval], transport: any HTTPTransport = MockHTTPTransport()) async throws -> DeskStore {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "desk.test.approvals.\(UUID().uuidString)")!
        )
        store.setPairedForTesting(true)
        store.handleSnapshotEvent(.snapshot(fleet(items)))
        return store
    }

    static let wireItem = """
    {"id":"DA-007","status":"pending","category":"cleanup","bulkEligible":true,"source":"timeout",
     "title":"rm prototype/node_modules","plainSummary":"Deletes prototype/node_modules. It runs in ~/Code/garage.",
     "reason":"Confirmation required: rm","command":"rm -rf prototype/node_modules","cwd":"/Users/alice/Code/garage",
     "gitHeadSha":"abc","gitBranch":"feature","driftWarning":null,"replayable":true,"queuedForRun":false,
     "confirmTag":"a1b2c3-00000001","spaceId":"w-alpha","spaceKey":"alpha","spaceLabel":"Garage","paneId":"w-alpha:p1",
     "createdAt":1796000000000,"updatedAt":1796000000001,"finishedAt":null,"exitCode":null,"outputExcerpt":null,"note":null,"local":false}
    """

    // MARK: - Reading

    @Test("Reads the server's item, and shows it as Space and title on one line")
    func decodesWireItem() throws {
        let item = try JSONDecoder().decode(DeferredApproval.self, from: Data(Self.wireItem.utf8))
        #expect(item.rowText == "Garage · rm prototype/node_modules")
        #expect(item.placeText == "In ~/Code/garage, on branch feature")
        #expect(item.isBulkSelectable)
        #expect(item.approveAction == .approve)
        #expect(!item.local)
    }

    @Test("Missing and unknown fields read as the strict case, and one bad item costs only itself")
    func decodesStrictly() throws {
        let json = """
        {"version":1,"openCount":5,"items":[
          {"id":"DA-001","status":"pending","command":"ls"},
          {"id":"DA-002","status":"paused","category":"rocket","command":"ls","bulkEligible":true,"replayable":true},
          {"id":"DA-003"},
          \(Self.wireItem)
        ]}
        """
        let summary = try JSONDecoder().decode(ApprovalsSummary.self, from: Data(json.utf8))
        #expect(summary.items.map(\.id) == ["DA-001", "DA-002", "DA-007"])
        #expect(summary.openCount == 5)
        let bare = summary.items[0]
        #expect(bare.local && !bare.bulkEligible && !bare.replayable)
        #expect(bare.approveAction == nil && !bare.isBulkSelectable)
        #expect(summary.items[1].status == .unknown)
        #expect(summary.items[1].approveAction == nil && !summary.items[1].isBulkSelectable && !summary.items[1].canDismiss)
    }

    @Test("A snapshot without approvals, or with unreadable ones, still loads")
    func snapshotToleratesApprovals() throws {
        let encoded = try JSONEncoder().encode(Self.fleet([Self.item("a")]))
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(try JSONDecoder().decode(DeskSnapshot.self, from: encoded).approvals?.items.map(\.id) == ["a"])
        object["approvals"] = "broken"
        let broken = try JSONDecoder().decode(DeskSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(broken.approvals == nil && broken.spaces.count == 2)
        object["approvals"] = nil
        #expect(try JSONDecoder().decode(DeskSnapshot.self, from: JSONSerialization.data(withJSONObject: object)).approvals == nil)
    }

    @Test("A delta changes, keeps or clears the approvals, and survives encoding")
    func deltaCarriesApprovals() throws {
        let base = Self.fleet([Self.item("a")])
        let next = ApprovalsSummary(items: [Self.item("a", status: .running, updatedAt: 2)])
        let delta = SnapshotDelta(baseSeq: 1, seq: 2, generatedAt: 2_000, approvals: .value(next))
        let decoded = try JSONDecoder().decode(SnapshotDelta.self, from: JSONEncoder().encode(delta))
        #expect(decoded == delta)
        #expect(base.applying(delta: decoded).approvals == next)
        #expect(base.applying(delta: SnapshotDelta(baseSeq: 1, seq: 2, generatedAt: 2_000)).approvals == base.approvals)
        #expect(!base.isTopLevelSemanticallyEqualIgnoringSpacesAndVolatileMetadata(to: base.applying(delta: delta)))
        #expect(base.replacingFeed(forSpaceKey: "alpha", feed: []).approvals == base.approvals)
    }

    // MARK: - What may be tapped

    @Test("Each state offers the right single button")
    func approveActions() {
        #expect(Self.item("a", category: .production, bulk: false).approveAction == .approveLive)
        #expect(Self.item("a", status: .stale).approveAction == .forceApprove)
        #expect(Self.item("a", status: .stale, replayable: false).approveAction == nil)
        #expect(Self.item("a", queuedForRun: true).approveAction == nil)
        for status in [DeferredApprovalStatus.running, .succeeded, .failed, .dismissed, .unknown] {
            #expect(Self.item("a", status: status).approveAction == nil)
        }
        #expect(Self.item("a", status: .failed).canDismiss)
        #expect(!Self.item("a", status: .running).canDismiss)
        #expect(!Self.item("a", queuedForRun: true).canDismiss)
    }

    @Test("Live, stale, changed, unrunnable and queued commands can never be ticked, not even by All safe")
    func selectionLeavesOutUnsafeItems() {
        let safe = Self.item("safe")
        let unsafe = [
            Self.item("live", category: .production, bulk: false),
            Self.item("mislabelled", category: .production, bulk: true),
            Self.item("unclear", category: .other, bulk: false),
            Self.item("unknown-category", category: .other, bulk: true),
            Self.item("stale", status: .stale),
            Self.item("drift", drift: "The folder is now on branch other."),
            Self.item("unrunnable", replayable: false),
            Self.item("next", queuedForRun: true),
            Self.item("running", status: .running),
        ]
        let summary = ApprovalsSummary(items: unsafe + [safe])
        var selection = ApprovalSelection()
        selection.toggle(safe)
        #expect(selection.ids(in: summary).isEmpty, "ticking works only in Select mode")
        selection.begin()
        for item in unsafe { selection.toggle(item) }
        #expect(selection.ids(in: summary).isEmpty)
        selection.selectAll(in: summary)
        #expect(selection.ids(in: summary) == ["safe"])
        selection.selectAll(in: summary, except: ["safe"])
        #expect(selection.ids(in: summary).isEmpty)
        selection.selectAll(in: summary)

        // The ticked command changed state meanwhile: its tick no longer counts.
        #expect(selection.ids(in: ApprovalsSummary(items: [Self.item("safe", status: .stale)])).isEmpty)
        selection.end()
        #expect(!selection.isSelecting && selection.ids(in: summary).isEmpty)
    }

    // MARK: - Privacy

    @Test("A locked device keeps only public commands of public Spaces")
    func lockedRedaction() {
        let items = [
            Self.item("public"),
            Self.item("private", local: true),
            Self.item("sealed-space", spaceId: "w-beta"),
            Self.item("unknown-space", spaceId: "w-gone"),
        ]
        let snapshot = Self.fleet(items, betaLocal: true)
        let locked = DeskStore.redactedSnapshotForLockedState(snapshot)
        #expect(locked.approvals?.items.map(\.id) == ["public"])
        #expect(locked.approvals?.openCount == 1)
        let cut = ApprovalsSummary(items: items, truncated: true)
        #expect(!cut.redacted(publicWorkspaceIds: ["w-alpha"]).truncated)
        #expect(ApprovalsSummary(items: [items[0]], truncated: true).redacted(publicWorkspaceIds: ["w-alpha"]).truncated)

        // The view's slice filters again, whatever snapshot it is given.
        let store = F.makeStore()
        store.handleSnapshotEvent(.snapshot(snapshot))
        #expect(!store.canAccessLocalSpaces)
        #expect(store.chrome.approvals.items.map(\.id) == ["public"])
        store.setPairedForTesting(true)
        store.handleSnapshotEvent(.snapshot(Self.fleet(items, betaLocal: true, generatedAt: 1_100)))
        #expect(store.chrome.approvals.items.count == (store.canAccessLocalSpaces ? 4 : 1))
    }

    // MARK: - Isolation

    @Test("Feed text re-runs neither the stack nor the rail, and an approval re-runs only the stack")
    func isolation() async throws {
        let store = try await Self.store([Self.item("a")])
        func probe(_ change: () -> Void) -> [String] {
            let probe = ObservationProbe()
            probe.track("rail") { AgendaRailIsolationTests.railBodyRead(store) }
            probe.track("stack") { _ = store.chrome.approvals }
            probe.track("badge") { _ = store.chrome.queue }
            change()
            return probe.firedNames
        }
        #expect(probe { store.handleSnapshotEvent(.snapshot(Self.fleet([Self.item("a")], alphaTail: "a1", generatedAt: 1_100))) } == [])
        let running = Self.fleet([Self.item("a", status: .running, updatedAt: 2)], alphaTail: "a1", generatedAt: 1_200)
        #expect(probe { store.handleSnapshotEvent(.snapshot(running)) } == ["stack"])
        #expect(store.chrome.approvals.openCount == 0)
    }

    // MARK: - Actions

    @Test("Approve sends one request, shows the server's answer at once, and a second tap sends nothing")
    func approveOnce() async throws {
        let transport = MockHTTPTransport()
        let store = try await Self.store([Self.item("DA-1")], transport: transport)
        let item = try #require(store.chrome.approvals.items.first)
        transport.handler = { req in
            guard req.url?.path == "/api/approvals/DA-1/approve" else { return (Data(), 500) }
            let body = #"{"ok":true,"item":{"id":"DA-1","status":"running","command":"rm -rf DA-1","spaceId":"w-alpha","updatedAt":5,"local":false}}"#
            return (Data(body.utf8), 202)
        }
        async let first = store.approveDeferred(item)
        async let second = store.approveDeferred(item)
        let results = await [first, second]
        #expect(results.filter { $0 }.count == 1)
        let sent = transport.recordedRequests.filter { $0.url?.path == "/api/approvals/DA-1/approve" }
        #expect(sent.count == 1)
        #expect(sent.first?.httpMethod == "POST")
        #expect(sent.first?.httpBody.map { String(decoding: $0, as: UTF8.self) } == #"{"allowStale":false}"#)
        #expect(store.chrome.approvals.items.first?.status == .running)
        #expect(store.approvalsInFlight.isEmpty)
    }

    @Test("A late answer never puts back an older state")
    func lateAnswer() {
        let summary = ApprovalsSummary(items: [Self.item("a", status: .succeeded, updatedAt: 9)])
        #expect(summary.replacing(Self.item("a", status: .running, updatedAt: 8)) == summary)
        #expect(summary.replacing(Self.item("b", updatedAt: 99)) == summary)
        let open = ApprovalsSummary(items: [Self.item("a"), Self.item("b")])
        let dismissed = open.replacing(Self.item("a", status: .dismissed, updatedAt: 2))
        #expect(dismissed.items.map(\.id) == ["b"] && dismissed.openCount == 1)
    }

    @Test("A stale refusal shows why, and only then can the command be forced")
    func staleThenForce() async throws {
        let transport = MockHTTPTransport()
        let store = try await Self.store([Self.item("DA-1")], transport: transport)
        transport.handler = { req in
            guard req.url?.path == "/api/approvals/DA-1/approve" else { return (Data(), 500) }
            let body = #"{"ok":false,"error":"Branch moved. Nothing was run.","reason":"stale","item":{"id":"DA-1","status":"stale","command":"rm -rf DA-1","replayable":true,"driftWarning":"Branch moved.","spaceId":"w-alpha","updatedAt":5,"local":false}}"#
            return (Data(body.utf8), 409)
        }
        let item = try #require(store.chrome.approvals.items.first)
        #expect(await store.approveDeferred(item) == false)
        #expect(store.toast?.message == "Branch moved. Nothing was run.")
        let stale = try #require(store.chrome.approvals.items.first)
        #expect(stale.approveAction == .forceApprove)
        _ = await store.approveDeferred(stale)
        // It names the state on the screen, so the server can refuse when the folder moved again.
        let bodies = transport.recordedRequests.compactMap(\.httpBody).compactMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
        #expect(bodies.contains(["allowStale": true, "reviewedAt": 5]))
    }

    @Test("A bulk approval sends safe ids only, and none at all when nothing is safe")
    func batchSendsSafeIdsOnly() async throws {
        let transport = MockHTTPTransport()
        let items = [Self.item("a"), Self.item("live", category: .production, bulk: false), Self.item("b")]
        let store = try await Self.store(items, transport: transport)
        transport.handler = { req in
            req.url?.path == "/api/approvals/batch" ? (Data(#"{"ok":true,"accepted":["a","b"]}"#.utf8), 202) : (Data(), 500)
        }
        #expect(await store.approveDeferredBatch(ids: ["a", "live", "b", "gone", "a"]))
        // Shown as approved at once, before the next snapshot.
        #expect(store.chrome.approvals.items.filter(\.queuedForRun).map(\.id) == ["a", "b"])
        #expect(await store.approveDeferredBatch(ids: ["live"]) == false)
        let sent = transport.recordedRequests.filter { $0.url?.path == "/api/approvals/batch" }
        #expect(sent.count == 1)
        #expect(sent.first?.httpBody.map { String(decoding: $0, as: UTF8.self) } == #"{"ids":["a","b"]}"#)
    }

    @Test("An answer that arrives after a new pairing or a lock changes and shows nothing", arguments: ["unpair", "lock"])
    func answerAfterChangedAccess(path: String) async throws {
        let transport = HookTransport()
        let items = [Self.item("DA-1", local: true)]
        let store = try await Self.store(items, transport: transport)
        let item = try #require(store.chrome.approvals.items.first)
        transport.onApproval = { @MainActor in
            if path == "unpair" {
                await store.unpair()
                store.setPairedForTesting(true)
            } else {
                // Another unlock session, as after a lock and Face ID.
                store.installLocalUnlockForTesting()
            }
            store.handleSnapshotEvent(.snapshot(Self.fleet(items, generatedAt: 1_100)))
            store.toast = nil
            let body = #"{"ok":false,"error":"old answer","item":{"id":"DA-1","status":"failed","command":"x","spaceId":"w-alpha","updatedAt":5,"local":false}}"#
            return (Data(body.utf8), 409)
        }
        #expect(await store.approveDeferred(item) == false)
        #expect(store.toast?.message != "old answer")
        #expect(store.chrome.approvals.items.map(\.status) == [.pending])
        #expect(store.approvalsInFlight.isEmpty)
        await store.snapshotStream.stop()
    }

    @Test("An approval is never sent under another pairing than the one it was tapped under")
    func approvalIsBoundToItsPairing() async throws {
        let transport = MockHTTPTransport()
        let store = try await Self.store([Self.item("DA-1")], transport: transport)
        let tapped = await store.auth.currentPairingGeneration()
        try await store.auth.savePairing(
            serverURL: URL(string: "https://other.example.ts.net/")!,
            bearerToken: "another-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        await #expect(throws: DeskAPIError.self) {
            _ = try await store.api.approveDeferred(id: "DA-1", expectedPairingGeneration: tapped)
        }
        #expect(!transport.recordedRequests.contains { $0.url?.path.hasPrefix("/api/approvals") == true })
    }

    @Test("A private command cannot be answered while private Spaces are locked")
    func privateNeedsAccess() async throws {
        let transport = MockHTTPTransport()
        let store = try await Self.store([Self.item("DA-1", local: true)], transport: transport)
        store.setPairedForTesting(false)
        #expect(await store.approveDeferred(Self.item("DA-1", local: true)) == false)
        #expect(store.toast?.message == "Unlock private local Spaces first.")
        #expect(!transport.recordedRequests.contains { $0.url?.path.hasPrefix("/api/approvals") == true })
    }

    @Test("Dismiss takes the command off the list, and a failure leaves it there")
    func dismiss() async throws {
        let transport = MockHTTPTransport()
        let store = try await Self.store([Self.item("DA-1")], transport: transport)
        let item = try #require(store.chrome.approvals.items.first)
        transport.handler = { _ in (Data(#"{"ok":false,"error":"Desk could not save"}"#.utf8), 500) }
        #expect(await store.dismissDeferred(item) == false)
        #expect(store.toast?.isError == true)
        #expect(store.chrome.approvals.items.count == 1)
        transport.handler = { req in
            guard req.url?.path == "/api/approvals/DA-1/dismiss" else { return (Data(), 500) }
            return (Data(#"{"ok":true,"item":{"id":"DA-1","status":"dismissed","command":"rm -rf DA-1","spaceId":"w-alpha","updatedAt":5,"local":false}}"#.utf8), 200)
        }
        #expect(await store.dismissDeferred(item))
        #expect(store.chrome.approvals.items.isEmpty)
    }
}

/// Lets a test change the store while an approval is on its way.
private final class HookTransport: HTTPTransport, @unchecked Sendable {
    var onApproval: (@Sendable () async -> (Data, Int))?

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let isApproval = request.url?.path.hasPrefix("/api/approvals") == true
        let (body, status) = isApproval ? await onApproval?() ?? (Data(), 500) : (Data("{}".utf8), 500)
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}
