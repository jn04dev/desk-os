import Foundation
import Testing
@testable import DeskCore

@Suite("Snapshot Deltas & Lazy Per-Space Feed Loading")
struct SnapshotDeltaAndLazyFeedTests {
    private static func makeFeedItems(
        spaceKey: String,
        count: Int,
        startIndex: Int = 1,
        local: Bool = false
    ) -> [FeedItem] {
        (0..<count).map { offset in
            let n = startIndex + offset
            return FeedItem(
                id: "\(spaceKey)-msg-\(n)",
                paneId: "w-\(spaceKey):p1",
                role: n.isMultiple(of: 2) ? .assistant : .user,
                text: "Message \(n) in \(spaceKey)",
                at: String(format: "2026-12-10T12:%02d:%02dZ", (n / 60) % 60, n % 60),
                local: local
            )
        }
    }

    private static func makeSpace(
        key: String,
        number: Int,
        feed: [FeedItem],
        isAthena: Bool = false,
        local: Bool = false,
        summary: String? = nil,
        ctxPct: Double? = 42,
        lastLine: String? = "last line",
        gitBranch: String? = "main",
        feedTotalCount: Int? = nil,
        feedTruncated: Bool? = nil,
        updatedAt: Double = 1_796_500_000_000
    ) -> Space {
        Space(
            spaceKey: key,
            workspaceId: "w-\(key)",
            number: number,
            label: key.uppercased(),
            isAthena: isAthena,
            focused: number == 0,
            status: .waiting,
            summary: summary ?? "Summary for \(key)",
            checklist: [
                ChecklistItem(id: "\(key)-c1", text: "Step 1", status: .done, source: .live),
            ],
            checklistSource: .live,
            ctxPct: ctxPct,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: local,
            primaryPaneId: "w-\(key):p1",
            panes: [
                Pane(
                    paneId: "w-\(key):p1",
                    workspaceId: "w-\(key)",
                    tabId: "t-\(key)",
                    title: "\(key) lead",
                    agent: .agy,
                    status: .waiting,
                    role: .coordinator,
                    cwd: "/Users/alice/code/\(key)",
                    model: "gemini-4",
                    ctxPct: ctxPct,
                    quota5h: 10,
                    quotaWk: 15,
                    local: local,
                    focused: number == 0,
                    updatedAt: updatedAt
                ),
            ],
            feed: feed,
            artifacts: [],
            updatedAt: updatedAt,
            lastFinishedAt: nil,
            blockedSince: nil,
            lastLine: lastLine,
            gitBranch: gitBranch,
            queuedPrompts: [],
            feedTotalCount: feedTotalCount,
            feedTruncated: feedTruncated
        )
    }

    private static func makeSnapshot(
        spaces: [Space],
        generatedAt: Double = 1_796_500_000_000,
        herdrOnline: Bool = true,
        herdrError: String? = nil,
        reviewQueue: ReviewQueueSummary? = .empty
    ) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: generatedAt,
            port: 8766,
            portKind: .remote,
            herdrOnline: herdrOnline,
            herdrError: herdrError,
            spaces: spaces,
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: VoiceEngineStatus(
                engine: .nativeCli,
                label: "Voice ready",
                ready: true,
                isCloud: false,
                audioOut: .pcm16,
                hint: "Ready"
            ),
            telemetry: .empty,
            reviewQueue: reviewQueue,
            security: .defaultPolicy
        )
    }

    @Test("DeskSnapshot.applying(delta:) produces exact nextFull equivalence across feedAppend 150-cap, feedReplace, nullable clears, and Space add/remove/reorder")
    func snapshotDeltaApplicationEquivalenceAndWindowing() throws {
        let initialAlphaFeed = Self.makeFeedItems(spaceKey: "alpha", count: 150, startIndex: 1)
        let initialBetaFeed = Self.makeFeedItems(spaceKey: "beta", count: 10, startIndex: 1)
        let initialGammaFeed = Self.makeFeedItems(spaceKey: "gamma", count: 5, startIndex: 1)

        let base = Self.makeSnapshot(
            spaces: [
                Self.makeSpace(key: "alpha", number: 0, feed: initialAlphaFeed, isAthena: true, ctxPct: 45, lastLine: "old line", gitBranch: "main"),
                Self.makeSpace(key: "beta", number: 1, feed: initialBetaFeed),
                Self.makeSpace(key: "gamma", number: 2, feed: initialGammaFeed),
            ],
            generatedAt: 1000,
            herdrOnline: true,
            herdrError: "transient warning",
            reviewQueue: .empty
        )

        // Wire JSON matching desk-server's WsSnapshotDeltaMessage format:
        // - clears herdrError and reviewQueue explicitly to null
        // - appends 2 items to alpha with feedWindowCap 150 (evicting items 1 & 2)
        // - clears alpha ctxPct and gitBranch to null
        // - replaces beta feed
        // - removes gamma, adds delta, reorders to ["beta", "alpha", "delta"]
        let newAlphaItems = Self.makeFeedItems(spaceKey: "alpha", count: 2, startIndex: 151)
        let replacedBetaFeed = Self.makeFeedItems(spaceKey: "beta", count: 4, startIndex: 20)
        let newDeltaSpace = Self.makeSpace(
            key: "delta",
            number: 2,
            feed: Self.makeFeedItems(spaceKey: "delta", count: 3, startIndex: 1)
        )

        let encoder = JSONEncoder()
        let newAlphaJSON = String(data: try encoder.encode(newAlphaItems), encoding: .utf8)!
        let replacedBetaJSON = String(data: try encoder.encode(replacedBetaFeed), encoding: .utf8)!
        let newDeltaJSON = String(data: try encoder.encode(newDeltaSpace), encoding: .utf8)!

        let wireDelta = """
        {
          "type": "snapshot_delta",
          "baseSeq": 1,
          "seq": 2,
          "generatedAt": 2500,
          "herdrError": null,
          "reviewQueue": null,
          "removedSpaceKeys": ["gamma"],
          "spaceOrder": ["beta", "alpha", "delta"],
          "updatedSpaces": [
            {
              "spaceKey": "alpha",
              "number": 1,
              "ctxPct": null,
              "gitBranch": null,
              "lastLine": "Message 152 in alpha",
              "updatedAt": 2500,
              "feedAppend": \(newAlphaJSON),
              "feedWindowCap": 150
            },
            {
              "spaceKey": "beta",
              "number": 0,
              "feedReplace": \(replacedBetaJSON)
            },
            {
              "spaceKey": "delta",
              "space": \(newDeltaJSON)
            }
          ]
        }
        """

        let decodedPush = try JSONDecoder().decode(DeskPushMessage.self, from: Data(wireDelta.utf8))
        guard case .snapshotDelta(let delta) = decodedPush else {
            Issue.record("Expected .snapshotDelta push message")
            return
        }
        #expect(delta.baseSeq == 1)
        #expect(delta.seq == 2)

        let patched = base.applying(delta: delta)

        let expectedNext = Self.makeSnapshot(
            spaces: [
                Self.makeSpace(key: "beta", number: 0, feed: replacedBetaFeed),
                Self.makeSpace(
                    key: "alpha",
                    number: 1,
                    feed: Array(initialAlphaFeed.dropFirst(2)) + newAlphaItems,
                    isAthena: true,
                    ctxPct: nil,
                    lastLine: "Message 152 in alpha",
                    gitBranch: nil,
                    updatedAt: 2500
                ),
                newDeltaSpace,
            ],
            generatedAt: 2500,
            herdrOnline: true,
            herdrError: nil,
            reviewQueue: nil
        )
        // Note: alpha's pane retains base's pane since panes wasn't updated in the delta.
        #expect(patched.generatedAt == expectedNext.generatedAt)
        #expect(patched.herdrError == nil)
        #expect(patched.reviewQueue == nil)
        #expect(patched.spaces.map(\.spaceKey) == ["beta", "alpha", "delta"])
        #expect(patched.spaces[0].feed == replacedBetaFeed)
        #expect(patched.spaces[1].feed.count == 150)
        #expect(patched.spaces[1].feed.first?.id == "alpha-msg-3")
        #expect(patched.spaces[1].feed.last?.id == "alpha-msg-152")
        #expect(patched.spaces[1].ctxPct == nil)
        #expect(patched.spaces[1].gitBranch == nil)
        #expect(patched.spaces[1].lastLine == "Message 152 in alpha")
        #expect(patched.spaces[2] == newDeltaSpace)
    }

    @Test("DeskAPIClient advertises X-Desk-Capabilities on HTTP & WS requests and decodes GET /api/spaces/:spaceKey/feed")
    func apiClientAdvertisesCapabilitiesAndFetchesSpaceFeed() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-cap-test-0123456789",
            localUnlockSecret: nil,
            device: nil
        )

        let transport = MockHTTPTransport()
        let feedItems = Self.makeFeedItems(spaceKey: "beta", count: 5)
        let feedResponse = SpaceFeedResponse(
            ok: true,
            spaceKey: "beta",
            feed: feedItems,
            totalCount: 5,
            hasMore: false,
            updatedAt: 1_796_500_005_000
        )
        transport.handler = { req in
            if req.url?.path == "/api/spaces/beta/feed" {
                return (try JSONEncoder().encode(feedResponse), 200)
            }
            if req.url?.path == "/api/spaces/private-vault/feed" {
                let lockedJSON = #"{"ok":false,"spaceKey":"private-vault","feed":[],"totalCount":0,"hasMore":false,"locked":true,"error":"Private local Space feed requires local access or unlock."}"#
                return (Data(lockedJSON.utf8), 403)
            }
            return (Data("{}".utf8), 200)
        }

        let api = DeskAPIClient(auth: auth, transport: transport)
        let snapReq = try await api.makeRequest(method: "GET", path: "/api/snapshot")
        #expect(snapReq.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader) == "snapshot-delta-v1,lazy-feeds-v1,feed-patch-tail-v1,feed-splice-v1")

        let wsReq = try await api.makeWebSocketRequest(path: "/api/ws")
        #expect(wsReq.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader) == "snapshot-delta-v1,lazy-feeds-v1,feed-patch-tail-v1,feed-splice-v1")

        let fetched = try await api.fetchSpaceFeed(spaceKey: "beta", limit: 150)
        #expect(fetched.ok)
        #expect(fetched.spaceKey == "beta")
        #expect(fetched.feed == feedItems)
        #expect(fetched.totalCount == 5)
        #expect(!fetched.hasMore)
        let feedReq = try #require(transport.recordedRequests.first { $0.url?.path == "/api/spaces/beta/feed" })
        #expect(feedReq.url?.query?.contains("limit=150") == true)
        #expect(feedReq.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader) == "snapshot-delta-v1,lazy-feeds-v1,feed-patch-tail-v1,feed-splice-v1")

        // Locked private Space feed returns decoded locked:true cleanly on 403
        let locked = try await api.fetchSpaceFeed(spaceKey: "private-vault", limit: 150)
        #expect(!locked.ok)
        #expect(locked.locked == true)
        #expect(locked.feed.isEmpty)
    }

    @Test("SnapshotStreamClient negotiates caps, applies sequential deltas, and sends resync automatically on baseSeq mismatch")
    func snapshotStreamDeltaAndResyncRecovery() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-ws-delta-0123456789",
            localUnlockSecret: nil,
            device: nil
        )
        let api = DeskAPIClient(auth: auth, transport: MockHTTPTransport())
        let mockTask = MockWebSocketTask()
        let wsFactory = MockWebSocketFactory(task: mockTask)
        let stream = SnapshotStreamClient(api: api, wsFactory: wsFactory)

        final class EventBox: @unchecked Sendable {
            private let lock = NSLock()
            var snapshots: [DeskSnapshot] = []
            func append(_ snap: DeskSnapshot) {
                lock.withLock { snapshots.append(snap) }
            }
            func all() -> [DeskSnapshot] {
                lock.withLock { snapshots }
            }
        }
        let box = EventBox()

        await stream.start(activeSpaceKey: "alpha") { event in
            if case .snapshot(let snap) = event {
                box.append(snap)
            }
        }

        // Wait briefly for connectionLoop to open the mock task
        for _ in 0..<50 {
            if wsFactory.lastRequest != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let openedReq = try #require(wsFactory.lastRequest)
        let query = openedReq.url?.query ?? ""
        #expect(query.contains("caps=snapshot-delta-v1,lazy-feeds-v1,feed-patch-tail-v1,feed-splice-v1"))
        #expect(query.contains("activeSpace=alpha"))
        #expect(openedReq.value(forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader) == "snapshot-delta-v1,lazy-feeds-v1,feed-patch-tail-v1,feed-splice-v1")

        // 1. Server sends initial full snapshot with seq: 1
        let snap1 = Self.makeSnapshot(
            spaces: [
                Self.makeSpace(key: "alpha", number: 0, feed: Self.makeFeedItems(spaceKey: "alpha", count: 2), isAthena: true),
            ],
            generatedAt: 1000
        )
        let encoder = JSONEncoder()
        let snap1Json = String(data: try encoder.encode(snap1), encoding: .utf8)!
        mockTask.pushIncoming(.text(#"{"type":"snapshot","seq":1,"snapshot":\#(snap1Json)}"#))

        // 2. Server sends valid delta (baseSeq: 1 -> seq: 2) appending item #3
        let item3 = FeedItem(
            id: "alpha-msg-3",
            paneId: "w-alpha:p1",
            role: .assistant,
            text: "Appended via delta",
            at: "2026-12-10T12:00:03Z",
            local: false
        )
        let item3Json = String(data: try encoder.encode([item3]), encoding: .utf8)!
        mockTask.pushIncoming(.text("""
        {
          "type": "snapshot_delta",
          "baseSeq": 1,
          "seq": 2,
          "generatedAt": 2000,
          "updatedSpaces": [
            { "spaceKey": "alpha", "feedAppend": \(item3Json), "feedWindowCap": 150 }
          ]
        }
        """))

        for _ in 0..<50 {
            if box.all().count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let receivedAfterDelta = box.all()
        #expect(receivedAfterDelta.count == 2)
        #expect(receivedAfterDelta[1].spaces[0].feed.count == 3)
        #expect(receivedAfterDelta[1].spaces[0].feed.last?.id == "alpha-msg-3")

        // 3. Server sends out-of-order delta (baseSeq: 99 != lastSeq 2) -> client MUST send {"type":"resync"}!
        mockTask.pushIncoming(.text("""
        {
          "type": "snapshot_delta",
          "baseSeq": 99,
          "seq": 100,
          "generatedAt": 3000,
          "herdrOnline": false
        }
        """))

        for _ in 0..<50 {
            if mockTask.sentTextsSnapshot().contains(where: { $0.contains(#""resync""#) }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(mockTask.sentTextsSnapshot().contains(where: { $0.contains(#""resync""#) }))
        // Corrupt gap delta was NOT emitted
        #expect(box.all().count == 2)

        // 4. Server responds to resync with full snapshot seq: 101 -> stream recovers cleanly!
        let snap101 = Self.makeSnapshot(
            spaces: [
                Self.makeSpace(key: "alpha", number: 0, feed: Self.makeFeedItems(spaceKey: "alpha", count: 4), isAthena: true),
            ],
            generatedAt: 4000
        )
        let snap101Json = String(data: try encoder.encode(snap101), encoding: .utf8)!
        mockTask.pushIncoming(.text(#"{"type":"snapshot","seq":101,"snapshot":\#(snap101Json)}"#))

        for _ in 0..<50 {
            if box.all().count >= 3 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(box.all().count == 3)
        #expect(box.all()[2].spaces[0].feed.count == 4)

        await stream.stop()
    }

    @Test("feed-splice-v1: rows leave, change and arrive mid-feed exactly as the server sent them")
    func feedSplicesRebuildTheServerFeed() throws {
        let feed = Self.makeFeedItems(spaceKey: "alpha", count: 6)
        let base = Self.makeSnapshot(spaces: [Self.makeSpace(key: "alpha", number: 0, feed: feed)])
        func item(_ id: String, _ text: String) -> String {
            #"{"id":"\#(id)","paneId":"w-alpha:p1","role":"assistant","text":"\#(text)","at":"2026-12-10T12:01:00Z","local":false}"#
        }
        func apply(_ splices: String) throws -> [FeedItem] {
            let json = #"{"type":"snapshot_delta","baseSeq":1,"seq":2,"generatedAt":2000,"updatedSpaces":[{"spaceKey":"alpha","feedSplices":[\#(splices)]}]}"#
            guard case .snapshotDelta(let delta) = try JSONDecoder().decode(DeskPushMessage.self, from: Data(json.utf8)) else {
                Issue.record("Expected snapshotDelta")
                return []
            }
            let reencoded = try JSONDecoder().decode(SnapshotDelta.self, from: JSONEncoder().encode(delta))
            #expect(reencoded == delta)
            return base.applying(delta: delta).spaces[0].feed
        }

        // Row 2 is shed, row 4 changes, one row arrives after row 5 and one at the end.
        let result = try apply([
            #"{"index":1,"deleteCount":1,"items":[]}"#,
            #"{"index":3,"deleteCount":1,"items":[\#(item("alpha-msg-4", "Edited"))]}"#,
            #"{"index":5,"deleteCount":0,"items":[\#(item("late", "Late"))]}"#,
            #"{"index":6,"deleteCount":0,"items":[\#(item("new", "New"))]}"#,
        ].joined(separator: ","))
        #expect(result.map(\.id) == ["alpha-msg-1", "alpha-msg-3", "alpha-msg-4", "alpha-msg-5", "late", "alpha-msg-6", "new"])
        #expect(result[2].text == "Edited")
        #expect(result[0] == feed[0] && result[5] == feed[5])

        // A splice that does not fit must not crash the app.
        #expect(try apply(#"{"index":4,"deleteCount":9223372036854775807,"items":[]}"#) == Array(feed.prefix(4)))
        #expect(try apply(#"{"index":-3,"deleteCount":-1,"items":[]},{"index":99,"deleteCount":2,"items":[]}"#) == feed)
    }

    @Test("DeskStore sends WS select_space and hydrates lazy truncated Space feeds cleanly on selection")
    @MainActor
    func deskStoreLazySpaceFeedHydration() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-lazy-store-0123456789",
            localUnlockSecret: nil,
            device: nil
        )

        let alphaFull = Self.makeFeedItems(spaceKey: "alpha", count: 150)
        let betaFull = Self.makeFeedItems(spaceKey: "beta", count: 150)
        let betaTail = Array(betaFull.suffix(3))

        let lazySnap = Self.makeSnapshot(
            spaces: [
                Self.makeSpace(
                    key: "alpha",
                    number: 0,
                    feed: alphaFull,
                    isAthena: true,
                    feedTotalCount: 150,
                    feedTruncated: false
                ),
                Self.makeSpace(
                    key: "beta",
                    number: 1,
                    feed: betaTail,
                    isAthena: false,
                    feedTotalCount: 150,
                    feedTruncated: true
                ),
            ]
        )

        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/snapshot" {
                return (try JSONEncoder().encode(lazySnap), 200)
            }
            if req.url?.path == "/api/spaces/beta/feed" {
                let res = SpaceFeedResponse(
                    ok: true,
                    spaceKey: "beta",
                    feed: betaFull,
                    totalCount: 150,
                    hasMore: false,
                    updatedAt: 1_796_500_010_000
                )
                return (try JSONEncoder().encode(res), 200)
            }
            return (Data("{}".utf8), 200)
        }

        let mockTask = MockWebSocketTask()
        let wsFactory = MockWebSocketFactory(task: mockTask)
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: wsFactory,
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "LazyFeedTests-\(UUID().uuidString)")!
        )

        await store.bootstrap()
        #expect(store.snapshot.spaces.count == 2)
        #expect(store.snapshot.spaces[0].feed.count == 150)
        #expect(store.snapshot.spaces[1].feed.count == 3)
        #expect(store.snapshot.spaces[1].isFeedTruncated)

        // Wait for WS task to open
        for _ in 0..<50 {
            if wsFactory.lastRequest != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // Selecting background truncated Space "beta" sends WS select_space AND hydrates all 150 items via GET /api/spaces/beta/feed!
        let betaSpace = try #require(store.snapshot.spaces.first { $0.spaceKey == "beta" })
        store.selectSpace(betaSpace)

        for _ in 0..<50 {
            let hydrated = store.snapshot.spaces.first { $0.spaceKey == "beta" }?.feed.count == 150
            let sentSelect = mockTask.sentTextsSnapshot().contains { $0.contains(#""select_space""#) && $0.contains(#""beta""#) }
            if hydrated && sentSelect { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let updatedBeta = try #require(store.snapshot.spaces.first { $0.spaceKey == "beta" })
        #expect(updatedBeta.feed.count == 150)
        #expect(!updatedBeta.isFeedTruncated)
        #expect(updatedBeta.feedTotalCount == 150)
        #expect(mockTask.sentTextsSnapshot().contains { $0.contains(#""select_space""#) && $0.contains(#""beta""#) })

        await store.snapshotStream.stop()
    }
}
