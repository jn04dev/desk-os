import Foundation
import Observation
import Testing
@testable import DeskCore

/// The inbox rail (JND-145): where each Space stands, what a locked device sees, and that settling, waking
/// and pinning are requests whose result arrives with the next snapshot.
@Suite("Space inbox (JND-145)")
@MainActor
struct SpaceInboxTests {
    typealias F = DeskChromeStateTests

    // MARK: - Fixtures

    static func settled(_ key: String, _ outcome: SpaceOutcome = .finished, at: String = "2026-12-16T10:00:00Z") -> SettledSpace {
        SettledSpace(workspaceId: "w-\(key)", spaceKey: key, outcome: outcome, settledAt: at, entryId: "e-\(key)")
    }

    static let lockPolicy = SnapshotSecurityPolicy(localLockMode: .timeout15m, requireBiometricStepUp: false)

    static func inbox(pinned: [String] = [], settled: [SettledSpace] = [], revision: Double = 1) -> SpaceInboxSummary {
        SpaceInboxSummary(pinnedWorkspaceIds: pinned.map { "w-\($0)" }, settled: settled, calendarRevision: revision)
    }

    static func fleet(_ inbox: SpaceInboxSummary?, alphaLocal: Bool = false, locks: Bool = false, generatedAt: Double = 1_000) -> DeskSnapshot {
        let base = F.snapshot(
            [
                F.space("athena", number: 0, isAthena: true, status: .idle, feed: []),
                F.space("alpha", number: 1, status: .idle, feed: [], lastFinishedAt: "2026-12-16T09:40:00Z", local: alphaLocal),
                F.space("beta", number: 2, status: .blocked, feed: [], blockedCount: 1, blockedSince: "2026-12-16T09:30:00Z"),
                F.space("gamma", number: 3, feed: []),
                F.space("delta", number: 4, status: .idle, feed: [], lastFinishedAt: "2026-12-16T09:50:00Z"),
                F.space("omega", number: 5, feed: [], openDecisionCount: 1),
            ],
            decisions: [F.decision("d1", spaceKey: "omega")],
            generatedAt: generatedAt,
            security: locks ? lockPolicy : .defaultPolicy
        )
        return inbox.map { base.replacing(inbox: $0) } ?? base
    }

    static func store(_ snapshot: DeskSnapshot, transport: any HTTPTransport = MockHTTPTransport(), defaults: UserDefaults? = nil) async throws -> DeskStore {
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
            defaults: defaults ?? UserDefaults(suiteName: "desk.test.inbox.\(UUID().uuidString)")!
        )
        store.setPairedForTesting(true)
        store.handleSnapshotEvent(.snapshot(snapshot))
        return store
    }

    /// The requests to `path`, as method and JSON body.
    static func requests(_ transport: MockHTTPTransport, _ path: String) -> [String] {
        transport.recordedRequests.filter { $0.url?.path == path }.map {
            "\($0.httpMethod ?? "") \($0.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "")"
        }
    }

    // MARK: - Reading

    @Test("Reads the server's inbox, and one settled Space of a kind it does not know costs only itself")
    func decodes() throws {
        let json = """
        {"pinnedWorkspaceIds":["w1"],"calendarRevision":7,"settled":[
          {"workspaceId":"w2","spaceKey":"a","outcome":"paused","settledAt":"2026-12-16T10:00:00Z","entryId":"e1"},
          {"workspaceId":"w3","spaceKey":"b","outcome":"parked","settledAt":"2026-12-16T10:00:00Z","entryId":"e2"}]}
        """
        let inbox = try JSONDecoder().decode(SpaceInboxSummary.self, from: Data(json.utf8))
        #expect(inbox.settled.map(\.outcome) == [.paused])
        #expect(inbox.pinnedWorkspaceIds == ["w1"] && inbox.calendarRevision == 7)
        let entry = try JSONDecoder().decode(CalendarEntry.self, from: Data("""
        {"id":"e1","workspaceId":"w1","spaceKey":"a","label":"A","outcome":"finished","startAt":"2026-12-01T10:00:00Z","endAt":"2026-12-02T10:00:00Z"}
        """.utf8))
        #expect(entry.local, "an entry that does not say it is public is private")
    }

    @Test("A delta changes, keeps and clears the inbox and the threads, and survives encoding")
    func delta() throws {
        let threads = DecisionThreads([DecisionThread(decisionId: "d1")])
        let base = Self.fleet(Self.inbox(pinned: ["alpha"]))
        let delta = SnapshotDelta(baseSeq: 1, seq: 2, generatedAt: 2, inbox: .value(Self.inbox(revision: 2)), decisionThreads: .value(threads))
        let decoded = try JSONDecoder().decode(SnapshotDelta.self, from: JSONEncoder().encode(delta))
        #expect(decoded == delta)
        let next = base.applying(delta: decoded)
        #expect(next.inbox?.calendarRevision == 2 && next.decisionThreads == threads)
        #expect(!base.isTopLevelSemanticallyEqualIgnoringSpacesAndVolatileMetadata(to: next))
        #expect(next.applying(delta: SnapshotDelta(baseSeq: 2, seq: 3, generatedAt: 3)).inbox == next.inbox)
        #expect(next.applying(delta: SnapshotDelta(baseSeq: 2, seq: 3, generatedAt: 3, inbox: .value(nil))).inbox == nil)
        #expect(next.replacingFeed(forSpaceKey: "alpha", feed: []).decisionThreads == threads)
    }

    // MARK: - Sections

    @Test("Every Space stands in exactly one section, with what waits longest on top")
    func sections() async throws {
        let store = try await Self.store(Self.fleet(Self.inbox(pinned: ["athena"])))
        #expect(store.chrome.inboxSections == SpaceInboxSections(
            pinned: ["athena"],
            needsYou: ["beta", "omega", "delta", "alpha"],
            working: ["gamma"]
        ))
    }

    @Test("A settled Space leaves the inbox, the waiting list and the counts, even when it is pinned")
    func settledLeaves() async throws {
        let inbox = Self.inbox(
            pinned: ["alpha"],
            settled: [Self.settled("alpha", .paused), Self.settled("beta", .dropped, at: "2026-12-16T11:00:00Z")]
        )
        let store = try await Self.store(Self.fleet(inbox))
        let sections = try #require(store.chrome.inboxSections)
        #expect(sections.settled.map(\.spaceKey) == ["beta", "alpha"])
        #expect(sections.outcome(ofSettled: "alpha") == .paused)
        #expect(sections.pinned.isEmpty && !sections.needsYou.contains("beta"))
        #expect(store.chrome.summary(for: "beta")?.settledOutcome == .dropped)
        #expect(!store.chrome.waitingSpaces.map(\.spaceKey).contains("beta"))
        #expect(store.chrome.waitingSpaces.map(\.spaceKey) == store.waitingSpaces.map(\.space.spaceKey))
        #expect(store.chrome.fleetRollup == store.fleetRollup && store.chrome.fleetRollup.blockedCount == 0)

        // The server brought it back.
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.inbox(), generatedAt: 1_100)))
        #expect(store.chrome.inboxSections?.needsYou.first == "beta")
        #expect(store.chrome.summary(for: "beta")?.settledOutcome == nil)
    }

    @Test("Without an inbox from the server there is only the flat list")
    func oldServer() async throws {
        let store = try await Self.store(Self.fleet(nil))
        #expect(store.chrome.inboxSections == nil && !store.hasSpaceInbox)
    }

    @Test("A lock takes the state of private Spaces away")
    func lock() async throws {
        let inbox = Self.inbox(settled: [Self.settled("alpha"), Self.settled("gamma")])
        let store = try await Self.store(Self.fleet(inbox, locks: true))
        store.installLocalUnlockForTesting()
        store.handleSnapshotEvent(.snapshot(Self.fleet(inbox, alphaLocal: true, locks: true, generatedAt: 1_100)))
        #expect(store.chrome.inboxSections?.settled.count == 2)
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        #expect(store.chrome.inboxSections?.settled.map(\.spaceKey) == ["gamma"])
        #expect(store.chrome.summary(for: "alpha")?.settledOutcome == nil)
        await store.snapshotStream.stop()
    }

    @Test("A snapshot that moves no Space does not run the rail again")
    func quietUpdates() async throws {
        let store = try await Self.store(Self.fleet(Self.inbox(pinned: ["athena"])))
        let probe = ObservationProbe()
        probe.track("sections") { _ = store.chrome.inboxSections }
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.inbox(pinned: ["athena"], revision: 2), generatedAt: 1_100)))
        #expect(probe.firedNames.isEmpty)
        #expect(store.chrome.calendarRevision == 2)
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.inbox(pinned: ["gamma"], revision: 2), generatedAt: 1_200)))
        #expect(probe.firedNames == ["sections"])
    }

    // MARK: - Actions

    @Test("Settle, bring back and pin each send one request")
    func actions() async throws {
        let transport = MockHTTPTransport()
        let store = try await Self.store(Self.fleet(Self.inbox()), transport: transport)
        transport.handler = { _ in (Data(#"{"ok":true}"#.utf8), 200) }
        let alpha = try #require(store.chrome.summary(for: "alpha"))
        #expect(await store.settleSpace(alpha, as: .paused))
        #expect(await store.wakeSpace(alpha))
        #expect(await store.setPinned(alpha, true))
        #expect(Self.requests(transport, "/api/spaces/alpha/settle") == [#"POST {"outcome":"paused"}"#])
        #expect(Self.requests(transport, "/api/spaces/alpha/wake") == ["POST {}"])
        #expect(Self.requests(transport, "/api/spaces/alpha/pin") == [#"POST {"pinned":true}"#])
        #expect(store.toast == nil && store.inboxInFlight.isEmpty)
    }

    @Test("A refusal shows the server's reason and changes nothing")
    func refusal() async throws {
        let transport = MockHTTPTransport()
        let store = try await Self.store(Self.fleet(Self.inbox()), transport: transport)
        transport.handler = { _ in (Data(#"{"ok":false,"error":"Herdr is offline."}"#.utf8), 503) }
        #expect(await store.settleSpace(try #require(store.chrome.summary(for: "alpha")), as: .finished) == false)
        #expect(store.toast == DeskToast(id: store.toast?.id ?? "", message: "Herdr is offline.", isError: true))
        #expect(store.chrome.inboxSections?.settled.isEmpty == true)
    }

    @Test("A private Space cannot be settled without access to it")
    func privateSettle() async throws {
        let transport = MockHTTPTransport()
        let store = try await Self.store(Self.fleet(Self.inbox(), alphaLocal: true), transport: transport)
        let alpha = try #require(store.chrome.summary(for: "alpha"))
        store.setPairedForTesting(false)
        #expect(await store.settleSpace(alpha, as: .finished) == false)
        #expect(Self.requests(transport, "/api/spaces/alpha/settle").isEmpty)
        #expect(store.toast?.isError == true)
    }

    @Test("The rail remembers how it was left on this device")
    func railPreferences() async throws {
        let name = "desk.test.rail.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = try await Self.store(Self.fleet(nil), defaults: defaults)
        #expect(store.railPreferences == SpaceRailPreferences(isFlat: false, isWorkingCollapsed: false, isSettledCollapsed: true))
        let changed = SpaceRailPreferences(isFlat: true, isWorkingCollapsed: true, isSettledCollapsed: false)
        store.setRailPreferences(changed)
        store.setShowNeedsYouOverlay(false)
        let again = try await Self.store(Self.fleet(nil), defaults: defaults)
        #expect(again.railPreferences == changed && !again.showNeedsYouOverlay)
    }
}
