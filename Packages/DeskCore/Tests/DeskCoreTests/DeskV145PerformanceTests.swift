import Foundation
import Observation
import os
import Testing
@testable import DeskCore

@Suite("Desk v1.4.5 Performance Fix (feed-patch-tail-v1, Scroll Controller, Feed LRU, O(1) Tail Signature)")
struct DeskV145PerformanceTests {
    // MARK: - Helpers

    private static func makeFeedItem(
        id: String,
        text: String,
        role: FeedRole = .assistant,
        at: String = "2026-12-14T10:00:00Z",
        local: Bool = false,
        turnReceipt: TurnReceipt? = nil
    ) -> FeedItem {
        FeedItem(
            id: id,
            paneId: "w1:p1",
            role: role,
            text: text,
            at: at,
            local: local,
            turnReceipt: turnReceipt
        )
    }

    private static func makeFeedItems(spaceKey: String, count: Int, startIndex: Int = 1) -> [FeedItem] {
        (0..<count).map { offset in
            let n = startIndex + offset
            return makeFeedItem(
                id: "\(spaceKey)-m-\(n)",
                text: "Message \(n) in \(spaceKey)",
                role: n.isMultiple(of: 2) ? .assistant : .user
            )
        }
    }

    private static func makeSpace(
        key: String,
        number: Int,
        feed: [FeedItem],
        isAthena: Bool = false,
        local: Bool = false,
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
            summary: "Summary \(key)",
            checklist: [],
            checklistSource: .live,
            ctxPct: 30,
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
                    cwd: "/tmp/\(key)",
                    model: "gemini-4",
                    local: local,
                    focused: number == 0,
                    updatedAt: updatedAt
                ),
            ],
            feed: feed,
            artifacts: [],
            updatedAt: updatedAt,
            feedTotalCount: feedTotalCount,
            feedTruncated: feedTruncated
        )
    }

    private static func makeSnapshot(spaces: [Space], generatedAt: Double = 1_000) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-2",
            generatedAt: generatedAt,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: spaces,
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty,
            reviewQueue: .empty,
            security: .defaultPolicy
        )
    }

    private static func encodeWsSnapshot(_ snap: DeskSnapshot, seq: Int) throws -> WebSocketIncomingMessage {
        struct Envelope: Encodable {
            let type = "snapshot"
            let seq: Int
            let snapshot: DeskSnapshot
        }
        let data = try JSONEncoder().encode(Envelope(seq: seq, snapshot: snap))
        return .text(String(decoding: data, as: UTF8.self))
    }

    // MARK: - 1. feed-patch-tail-v1 Wire Contract

    @Test("FeedPatchTail round-trips JSON and applies in-place edit, sliding window, shrink, precedence, and backward compatibility")
    func feedPatchTailContractAndPrecedence() throws {
        #expect(DeskProtocolConstants.feedPatchTailCapability == "feed-patch-tail-v1")
        #expect(DeskProtocolConstants.defaultCapabilities == [
            DeskProtocolConstants.snapshotDeltaCapability,
            DeskProtocolConstants.lazyFeedsCapability,
            DeskProtocolConstants.feedPatchTailCapability,
            DeskProtocolConstants.feedSpliceCapability,
        ])

        let baseItems = Self.makeFeedItems(spaceKey: "alpha", count: 150, startIndex: 1)
        let baseSnap = Self.makeSnapshot(spaces: [
            Self.makeSpace(key: "alpha", number: 0, feed: baseItems, isAthena: true),
        ])

        // 1. In-place streaming edit of the last message (dropCount: 1, items: [updatedLast])
        let editedLast = Self.makeFeedItem(id: "alpha-m-150", text: "Message 150 streamed more tokens")
        let patch1 = FeedPatchTail(dropCount: 1, items: [editedLast], windowCap: 150)
        let delta1 = SnapshotDelta(
            baseSeq: 1,
            seq: 2,
            generatedAt: 2_000,
            updatedSpaces: [SpaceFeedDelta(spaceKey: "alpha", feedPatchTail: patch1)]
        )
        let wire1 = try JSONEncoder().encode(delta1)
        let decoded1 = try JSONDecoder().decode(SnapshotDelta.self, from: wire1)
        #expect(decoded1.updatedSpaces?.first?.feedPatchTail == patch1)

        let afterEdit = baseSnap.applying(delta: decoded1)
        #expect(afterEdit.spaces[0].feed.count == 150)
        #expect(afterEdit.spaces[0].feed.first?.id == "alpha-m-1")
        #expect(afterEdit.spaces[0].feed[148].id == "alpha-m-149")
        #expect(afterEdit.spaces[0].feed[149] == editedLast)

        // 2. Sliding window + tail edit: replace last item AND append 2 new items under cap 150 (falls back to sd.feedWindowCap)
        let new151 = Self.makeFeedItem(id: "alpha-m-151", text: "Message 151")
        let new152 = Self.makeFeedItem(id: "alpha-m-152", text: "Message 152")
        let deltaSlide = SnapshotDelta(
            baseSeq: 2,
            seq: 3,
            generatedAt: 3_000,
            updatedSpaces: [
                SpaceFeedDelta(
                    spaceKey: "alpha",
                    feedWindowCap: 150,
                    feedPatchTail: FeedPatchTail(dropCount: 1, items: [editedLast, new151, new152], windowCap: nil)
                ),
            ]
        )
        let afterSlide = afterEdit.applying(delta: deltaSlide)
        #expect(afterSlide.spaces[0].feed.count == 150)
        #expect(afterSlide.spaces[0].feed.first?.id == "alpha-m-3")
        #expect(afterSlide.spaces[0].feed.last?.id == "alpha-m-152")

        // 3. Tail shrink (dropCount: 4, items: [1 condensed item])
        let condensed = Self.makeFeedItem(id: "alpha-m-condensed", text: "Condensed tail")
        let deltaShrink = SnapshotDelta(
            baseSeq: 3,
            seq: 4,
            generatedAt: 4_000,
            updatedSpaces: [
                SpaceFeedDelta(
                    spaceKey: "alpha",
                    feedPatchTail: FeedPatchTail(dropCount: 4, items: [condensed], windowCap: 150)
                ),
            ]
        )
        let afterShrink = afterSlide.applying(delta: deltaShrink)
        #expect(afterShrink.spaces[0].feed.count == 147)
        #expect(afterShrink.spaces[0].feed.last == condensed)

        // 4. Precedence: feedReplace > feedPatchTail > feedAppend
        let replacedOnly = [Self.makeFeedItem(id: "r-1", text: "Replaced")]
        let patchedOnly = [Self.makeFeedItem(id: "p-1", text: "Patched")]
        let appendedOnly = [Self.makeFeedItem(id: "a-1", text: "Appended")]

        let deltaReplaceWins = SnapshotDelta(
            baseSeq: 4,
            seq: 5,
            generatedAt: 5_000,
            updatedSpaces: [
                SpaceFeedDelta(
                    spaceKey: "alpha",
                    feedAppend: appendedOnly,
                    feedReplace: replacedOnly,
                    feedPatchTail: FeedPatchTail(dropCount: 1, items: patchedOnly)
                ),
            ]
        )
        #expect(afterShrink.applying(delta: deltaReplaceWins).spaces[0].feed == replacedOnly)

        let deltaPatchWinsOverAppend = SnapshotDelta(
            baseSeq: 4,
            seq: 5,
            generatedAt: 5_000,
            updatedSpaces: [
                SpaceFeedDelta(
                    spaceKey: "alpha",
                    feedAppend: appendedOnly,
                    feedReplace: nil,
                    feedPatchTail: FeedPatchTail(dropCount: 1, items: patchedOnly)
                ),
            ]
        )
        #expect(afterShrink.applying(delta: deltaPatchWinsOverAppend).spaces[0].feed.last == patchedOnly[0])

        // 5. Backward compatibility when feedPatchTail is omitted in JSON
        let legacyDeltaJSON = #"{"type":"snapshot_delta","baseSeq":1,"seq":2,"generatedAt":2500,"updatedSpaces":[{"spaceKey":"alpha","feedAppend":[{"id":"alpha-m-151","paneId":"w1:p1","role":"assistant","text":"Legacy append","at":"2026-12-14T10:01:00Z","local":false}],"feedWindowCap":150}]}"#
        let decodedLegacy = try JSONDecoder().decode(DeskPushMessage.self, from: Data(legacyDeltaJSON.utf8))
        guard case .snapshotDelta(let legacyDelta) = decodedLegacy else {
            Issue.record("Expected snapshotDelta")
            return
        }
        #expect(legacyDelta.updatedSpaces?.first?.feedPatchTail == nil)
        let afterLegacy = baseSnap.applying(delta: legacyDelta)
        #expect(afterLegacy.spaces[0].feed.count == 150)
        #expect(afterLegacy.spaces[0].feed.last?.id == "alpha-m-151")
    }

    // MARK: - 2. FeedScrollController Non-Churn & Quantization

    @Test("FeedScrollController produces zero spurious UI invalidations across streaming/quantized scroll ticks and idle cancelPendingScroll no-ops")
    @MainActor
    func scrollControllerZeroSpuriousChurnAndGuardedProgrammaticScroll() async throws {
        let controller = FeedScrollController(
            nonAnimatedSettleDuration: .milliseconds(45),
            animatedSettleDuration: .milliseconds(90)
        )

        var callbackCount = 0
        controller.onUIStateChange = { _, _ in
            callbackCount += 1
        }

        // 1. Idle cancelPendingScroll() MUST be a complete no-op (no generation bump, no observation churn)
        let obsInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = controller.isFollowingBottom
            _ = controller.shouldShowJumpToLatestPill
        } onChange: {
            obsInvalidated.withLock { $0 = true }
        }

        let initialGen = controller.currentGeneration
        for _ in 0..<50 {
            controller.cancelPendingScroll()
        }
        #expect(controller.currentGeneration == initialGen)
        #expect(callbackCount == 0)
        #expect(!obsInvalidated.withLock { $0 })

        // 2. Sub-pixel quantization collapses jitter within 2pt buckets to identical metrics
        let mA = FeedScrollMetrics(contentHeight: 2000.2, visibleHeight: 600.1, visibleMinY: 1400.3, visibleMaxY: 2000.4).quantized()
        let mB = FeedScrollMetrics(contentHeight: 2000.8, visibleHeight: 600.4, visibleMinY: 1400.7, visibleMaxY: 2000.9).quantized()
        #expect(mA == mB)

        // 3. 200 streaming geometry ticks while following bottom trigger ZERO UI invalidations
        var prev = FeedScrollMetrics(contentHeight: 2000, visibleHeight: 600, visibleMinY: 1400, visibleMaxY: 2000).quantized()
        for step in 1...200 {
            let h = Double(2000 + step * 10)
            let next = FeedScrollMetrics(contentHeight: h, visibleHeight: 600, visibleMinY: h - 600, visibleMaxY: h).quantized()
            let effect = controller.handleScrollMetrics(from: prev, to: next)
            #expect(effect == .none)
            prev = next
        }
        #expect(controller.isFollowingBottom)
        #expect(!controller.shouldShowJumpToLatestPill)
        #expect(callbackCount == 0)
        #expect(!obsInvalidated.withLock { $0 })

        // 4. scheduleScrollToBottom asserts isProgrammaticScrollInFlight synchronously BEFORE yield
        //    and holds the guard across transient `.idle` callbacks during the settle window.
        var scrollExecutedCount = 0
        controller.scheduleScrollToBottom(
            animated: false,
            isExplicitUserAction: false,
            reduceMotion: false,
            isActive: { true },
            performScroll: { _ in scrollExecutedCount += 1 }
        )
        #expect(controller.isProgrammaticScrollInFlight)
        #expect(controller.hasPendingScrollTask)

        // Simulate transient AppKit `.idle` + slight upward geometry settle bounce while guarded -> MUST NOT disengage!
        _ = controller.handleScrollPhaseChange(from: .animating, to: .idle)
        #expect(controller.isProgrammaticScrollInFlight)
        let bounce = controller.handleScrollMetrics(
            from: FeedScrollMetrics(contentHeight: 4000, visibleHeight: 600, visibleMinY: 3400, visibleMaxY: 4000),
            to: FeedScrollMetrics(contentHeight: 4000, visibleHeight: 600, visibleMinY: 3388, visibleMaxY: 3988)
        )
        #expect(bounce == .none)
        #expect(controller.isFollowingBottom)
        #expect(callbackCount == 0)

        // Wait past the 45ms settle window -> programmatic guard clears cleanly. Polls (5 s ceiling)
        // rather than one fixed 80 ms sleep: a loaded mini or parallel suites can hold the main actor.
        try await Task.sleep(for: .milliseconds(80))
        let settleDeadline = ContinuousClock.now + .seconds(5)
        while controller.hasPendingScrollTask || controller.isProgrammaticScrollInFlight,
              ContinuousClock.now < settleDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(scrollExecutedCount == 1)
        #expect(!controller.isProgrammaticScrollInFlight)
        #expect(!controller.hasPendingScrollTask)
        #expect(callbackCount == 0)
        #expect(!obsInvalidated.withLock { $0 })

        // 5. Real user `.interacting` upward scroll DOES trigger exactly ONE UI state transition!
        _ = controller.handleScrollPhaseChange(from: .idle, to: .interacting)
        _ = controller.handleScrollMetrics(
            from: FeedScrollMetrics(contentHeight: 4000, visibleHeight: 600, visibleMinY: 3400, visibleMaxY: 4000),
            to: FeedScrollMetrics(contentHeight: 4000, visibleHeight: 600, visibleMinY: 3340, visibleMaxY: 3940)
        )
        #expect(!controller.isFollowingBottom)
        #expect(callbackCount == 1)
        #expect(obsInvalidated.withLock { $0 })
    }

    // MARK: - 3. Space Feed LRU Preservation & WS-First Lazy Hydration

    @Test("SpaceFeedLRUCache merges background tail previews, preserves MRU order, evicts cleanly, and scrubs private local Spaces")
    func spaceFeedLRUCacheBehavior() {
        var lru = SpaceFeedLRUCache(capacity: 3)

        let alpha150 = Self.makeFeedItems(spaceKey: "alpha", count: 150, startIndex: 1)
        lru.store(spaceKey: "alpha", feed: alpha150, totalCount: 150, updatedAt: 100, isPrivateLocal: false)
        lru.store(spaceKey: "beta", feed: Self.makeFeedItems(spaceKey: "beta", count: 20), totalCount: 20, updatedAt: 100, isPrivateLocal: true)
        lru.store(spaceKey: "gamma", feed: Self.makeFeedItems(spaceKey: "gamma", count: 15), totalCount: 15, updatedAt: 100, isPrivateLocal: false)
        #expect(lru.orderedKeys == ["alpha", "beta", "gamma"])

        // Background tail preview for alpha: item 150 edited + item 151 appended (3-item tail)
        let edited150 = Self.makeFeedItem(id: "alpha-m-150", text: "Message 150 updated in bg")
        let appended151 = Self.makeFeedItem(id: "alpha-m-151", text: "Message 151 in bg")
        let previewTail = [alpha150[148], edited150, appended151]
        let merged = lru.mergeBackgroundPreview(
            spaceKey: "alpha",
            previewTail: previewTail,
            totalCount: 151,
            updatedAt: 200,
            isPrivateLocal: false
        )
        #expect(merged?.count == 150)
        #expect(merged?.first?.id == "alpha-m-2")
        #expect(merged?[148] == edited150)
        #expect(merged?[149] == appended151)
        // Background merge MUST NOT disturb MRU order (alpha stays oldest so viewed spaces aren't evicted)
        #expect(lru.orderedKeys == ["alpha", "beta", "gamma"])

        // Touch alpha -> promotes to MRU; adding delta evicts beta (the LRU entry)
        lru.touch("alpha")
        #expect(lru.orderedKeys == ["beta", "gamma", "alpha"])
        lru.store(spaceKey: "delta", feed: Self.makeFeedItems(spaceKey: "delta", count: 5), totalCount: 5, updatedAt: 300, isPrivateLocal: false)
        #expect(lru.count == 3)
        #expect(lru.entry(for: "beta") == nil)
        #expect(lru.orderedKeys == ["gamma", "alpha", "delta"])

        // Privacy scrub removes local Spaces immediately
        lru.store(spaceKey: "secret", feed: Self.makeFeedItems(spaceKey: "secret", count: 5), totalCount: 5, updatedAt: 400, isPrivateLocal: true)
        lru.scrubPrivate(privateSpaceKeys: ["secret"])
        #expect(lru.entry(for: "secret") == nil)
    }

    @Test("DeskStore preserves hydrated feeds across lazy background truncation and uses WS-first selectSpace without duplicate immediate HTTP fetch")
    @MainActor
    func deskStoreLRUPreservationAndWSFirstSelectSpace() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-lru-ws-first-0123456789",
            localUnlockSecret: nil,
            device: nil
        )

        let alphaFull = Self.makeFeedItems(spaceKey: "alpha", count: 150, startIndex: 1)
        let betaFull = Self.makeFeedItems(spaceKey: "beta", count: 150, startIndex: 1)
        let betaTail = Array(betaFull.suffix(3))

        let snap1 = Self.makeSnapshot(
            spaces: [
                Self.makeSpace(key: "alpha", number: 0, feed: alphaFull, isAthena: true, feedTotalCount: 150, feedTruncated: false),
                Self.makeSpace(key: "beta", number: 1, feed: betaTail, feedTotalCount: 150, feedTruncated: true),
            ],
            generatedAt: 1_000
        )

        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/spaces/beta/feed" {
                let res = SpaceFeedResponse(ok: true, spaceKey: "beta", feed: betaFull, totalCount: 150, hasMore: false, updatedAt: 5_000)
                return (try JSONEncoder().encode(res), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let wsTask = MockWebSocketTask()
        wsTask.pushIncoming(try Self.encodeWsSnapshot(snap1, seq: 1))

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "V145LRUWSFirst-\(UUID().uuidString)")!,
            // Generous grace windows: the WS snapshot and select_space delta are already queued,
            // so these only bound how long a loaded CI runner may take before REST would fire.
            startupSnapshotFallbackDelay: 5,
            lazyFeedRestFallbackDelay: 5
        )

        await store.bootstrap()
        #expect(store.isSnapshotStreamConnected)
        #expect(store.snapshot.spaces[0].feed.count == 150)
        #expect(store.snapshot.spaces[1].feed.count == 3)

        // Select beta while WS is live -> sends WS select_space immediately and does NOT fire immediate HTTP fetch!
        let betaSpace = try #require(store.snapshot.spaces.first { $0.spaceKey == "beta" })
        store.selectSpace(betaSpace)

        #expect(await pollUntil {
            wsTask.sentTextsSnapshot().contains { $0.contains(#""select_space""#) && $0.contains(#""beta""#) }
        })
        let immediateBetaReqs = transport.recordedRequests.filter { $0.url?.path == "/api/spaces/beta/feed" }
        #expect(immediateBetaReqs.isEmpty)

        // Server responds over WS with beta full feed (feedTruncated: false) AND truncates background alpha to 3 items (with 1 new item!)
        let alphaNew151 = Self.makeFeedItem(id: "alpha-m-151", text: "Alpha new message while in bg")
        let alphaTruncatedTail = [alphaFull[148], alphaFull[149], alphaNew151]
        let snap2 = Self.makeSnapshot(
            spaces: [
                Self.makeSpace(key: "alpha", number: 0, feed: alphaTruncatedTail, isAthena: true, feedTotalCount: 151, feedTruncated: true, updatedAt: 2_000),
                Self.makeSpace(key: "beta", number: 1, feed: betaFull, feedTotalCount: 150, feedTruncated: false, updatedAt: 2_000),
            ],
            generatedAt: 2_000
        )
        wsTask.pushIncoming(try Self.encodeWsSnapshot(snap2, seq: 2))
        #expect(await pollUntil {
            store.snapshot.spaces.first { $0.spaceKey == "beta" }?.feed.count == 150
                && store.snapshot.spaces.first { $0.spaceKey == "alpha" }?.feed.last?.id == "alpha-m-151"
        })

        // Beta hydrated purely via WS with ZERO HTTP calls!
        let liveBeta = try #require(store.snapshot.spaces.first { $0.spaceKey == "beta" })
        #expect(liveBeta.feed.count == 150)
        #expect(!liveBeta.isFeedTruncated)
        let afterWsBetaReqs = transport.recordedRequests.filter { $0.url?.path == "/api/spaces/beta/feed" }
        #expect(afterWsBetaReqs.isEmpty)

        // Alpha was NEVER wiped to 3 items: LRU preserved all 150 items AND merged alpha-m-151!
        let liveAlpha = try #require(store.snapshot.spaces.first { $0.spaceKey == "alpha" })
        #expect(liveAlpha.feed.count == 150)
        #expect(liveAlpha.feed.first?.id == "alpha-m-2")
        #expect(liveAlpha.feed.last?.id == "alpha-m-151")
        let alphaSlice = store.feedSlice(for: "alpha")
        #expect(alphaSlice.items.count == 150)
        #expect(alphaSlice.items.last?.id == "alpha-m-151")

        // Verify spaceKeys & bookmarkedEntryIDs do NOT invalidate on unrelated feed updates
        let spaceKeysInvalidated = OSAllocatedUnfairLock(initialState: false)
        let bookmarksInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            _ = store.spaceKeys
        } onChange: {
            spaceKeysInvalidated.withLock { $0 = true }
        }
        withObservationTracking {
            _ = store.bookmarkedEntryIDs(for: "beta")
        } onChange: {
            bookmarksInvalidated.withLock { $0 = true }
        }

        let betaPlusOne = Array(betaFull.dropFirst()) + [Self.makeFeedItem(id: "beta-m-151", text: "New beta item")]
        let snap3 = Self.makeSnapshot(
            spaces: [
                Self.makeSpace(key: "alpha", number: 0, feed: alphaTruncatedTail, isAthena: true, feedTotalCount: 151, feedTruncated: true, updatedAt: 3_000),
                Self.makeSpace(key: "beta", number: 1, feed: betaPlusOne, feedTotalCount: 151, feedTruncated: false, updatedAt: 3_000),
            ],
            generatedAt: 3_000
        )
        wsTask.pushIncoming(try Self.encodeWsSnapshot(snap3, seq: 3))
        // Wait until snap3 has actually landed, so the no-invalidation checks below are meaningful.
        #expect(await pollUntil {
            store.snapshot.spaces.first { $0.spaceKey == "beta" }?.feed.last?.id == "beta-m-151"
        })

        #expect(!spaceKeysInvalidated.withLock { $0 })
        #expect(!bookmarksInvalidated.withLock { $0 })

        await store.snapshotStream.stop()
    }

    @Test("DeskStore falls back to HTTP GET /api/spaces/:key/feed after grace timeout if WS does not hydrate selected truncated Space")
    @MainActor
    func deskStoreWSSelectSpaceFallsBackToHTTPOnSilence() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-lru-fallback-0123456789",
            localUnlockSecret: nil,
            device: nil
        )

        let alphaFull = Self.makeFeedItems(spaceKey: "alpha", count: 10, startIndex: 1)
        let betaFull = Self.makeFeedItems(spaceKey: "beta", count: 80, startIndex: 1)
        let snap1 = Self.makeSnapshot(
            spaces: [
                Self.makeSpace(key: "alpha", number: 0, feed: alphaFull, isAthena: true, feedTotalCount: 10, feedTruncated: false),
                Self.makeSpace(key: "beta", number: 1, feed: Array(betaFull.suffix(3)), feedTotalCount: 80, feedTruncated: true),
            ],
            generatedAt: 1_000
        )

        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/spaces/beta/feed" {
                let res = SpaceFeedResponse(ok: true, spaceKey: "beta", feed: betaFull, totalCount: 80, hasMore: false, updatedAt: 5_000)
                return (try JSONEncoder().encode(res), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let wsTask = MockWebSocketTask()
        wsTask.pushIncoming(try Self.encodeWsSnapshot(snap1, seq: 1))

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(task: wsTask),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "V145Fallback-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 5,
            lazyFeedRestFallbackDelay: 1
        )

        await store.bootstrap()
        let betaSpace = try #require(store.snapshot.spaces.first { $0.spaceKey == "beta" })
        store.selectSpace(betaSpace)

        // Immediately after selection, WS-first holds off HTTP fetch for the 1s grace window
        try await Task.sleep(for: .milliseconds(20))
        let earlyReqs = transport.recordedRequests.filter { $0.url?.path == "/api/spaces/beta/feed" }
        #expect(earlyReqs.isEmpty)

        // After the grace delay with silent WS, HTTP fallback hydrates beta cleanly
        #expect(await pollUntil {
            store.snapshot.spaces.first { $0.spaceKey == "beta" }?.feed.count == 80
        })
        let fallbackReqs = transport.recordedRequests.filter { $0.url?.path == "/api/spaces/beta/feed" }
        #expect(fallbackReqs.count == 1)
        let hydratedBeta = try #require(store.snapshot.spaces.first { $0.spaceKey == "beta" })
        #expect(hydratedBeta.feed.count == 80)
        #expect(!hydratedBeta.isFeedTruncated)

        await store.snapshotStream.stop()
    }

    // MARK: - 4. O(1) FeedTailSignature Correctness

    @Test("O(1) FeedTailSignature detects count, head/tail ID, large-body edits, turnReceipt, and feedRevision changes while ignoring working-only flips")
    func o1FeedTailSignatureCorrectness() {
        let largeBodyA = String(repeating: "A", count: 4000) + "MIDDLE_TOKEN_1" + String(repeating: "Z", count: 4000)
        let largeBodyB = String(repeating: "A", count: 4000) + "MIDDLE_TOKEN_2" + String(repeating: "Z", count: 4000)
        let largeBodyTail = String(repeating: "A", count: 4000) + "MIDDLE_TOKEN_1" + String(repeating: "Z", count: 3999) + "!"

        var items = Self.makeFeedItems(spaceKey: "desk", count: 150, startIndex: 1)
        items[149] = Self.makeFeedItem(id: "desk-m-150", text: largeBodyA)

        let sigBase = FeedTailSignature.make(spaceKey: "desk", items: items, optimisticSends: [], isWorking: false, feedRevision: 10)

        // Working-only flip with identical items & revision -> status-only
        let sigWorking = FeedTailSignature.make(spaceKey: "desk", items: items, optimisticSends: [], isWorking: true, feedRevision: 10)
        #expect(sigWorking.isOnlyStatusOrPhaseChange(from: sigBase))

        // Same-length middle edit in >8KB last item -> detected in O(1)!
        var midEdited = items
        midEdited[149] = Self.makeFeedItem(id: "desk-m-150", text: largeBodyB)
        let sigMidEdit = FeedTailSignature.make(spaceKey: "desk", items: midEdited, optimisticSends: [], isWorking: false)
        let sigBaseNoRev = FeedTailSignature.make(spaceKey: "desk", items: items, optimisticSends: [], isWorking: false)
        #expect(sigMidEdit.lastTextLength == sigBaseNoRev.lastTextLength)
        #expect(sigMidEdit.contentFingerprint != sigBaseNoRev.contentFingerprint)
        #expect(!sigMidEdit.isOnlyStatusOrPhaseChange(from: sigBaseNoRev))

        // Same-length tail byte edit in >8KB last item -> detected in O(1)!
        var tailEdited = items
        tailEdited[149] = Self.makeFeedItem(id: "desk-m-150", text: largeBodyTail)
        let sigTailEdit = FeedTailSignature.make(spaceKey: "desk", items: tailEdited, optimisticSends: [], isWorking: false)
        #expect(sigTailEdit.contentFingerprint != sigBaseNoRev.contentFingerprint)

        // Turn receipt update on tail item -> detected in O(1)!
        var receiptEdited = items
        receiptEdited[149] = Self.makeFeedItem(
            id: "desk-m-150",
            text: largeBodyA,
            turnReceipt: TurnReceipt(durationMs: 4200, toolCount: 3, turnKey: "t-1")
        )
        let sigReceipt = FeedTailSignature.make(spaceKey: "desk", items: receiptEdited, optimisticSends: [], isWorking: false)
        #expect(sigReceipt.contentFingerprint != sigBaseNoRev.contentFingerprint)

        // Deep mid-array edit (index 50) detected via feedRevision bump from SpaceFeedSlice in O(1)!
        let sigRevBumped = FeedTailSignature.make(spaceKey: "desk", items: items, optimisticSends: [], isWorking: false, feedRevision: 11)
        #expect(sigRevBumped.contentFingerprint != sigBase.contentFingerprint)
        #expect(!sigRevBumped.isOnlyStatusOrPhaseChange(from: sigBase))
    }
}
