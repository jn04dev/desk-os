import Foundation
import Testing
@testable import DeskCore

@Suite("Feed prefetch: likely Spaces are loaded ahead, within strict bounds")
@MainActor
struct FeedPrefetchTests {
    @Test("Opening a Space for the first time shows its whole history when it was loaded ahead")
    func firstVisitShowsWholeHistory() async throws {
        let (store, server) = try await makeStore()
        store.handleSnapshotEvent(.snapshot(snapshot([
            space("open", number: 0, truncated: false),
            space("old", number: 1, updatedAt: 1),
            space("recent", number: 2, updatedAt: 3),
            space("private", number: 3, updatedAt: 9, local: true),
            space("middle", number: 4, updatedAt: 2),
            space("small", number: 5, updatedAt: 8, truncated: false),
            space("blocked", number: 6, updatedAt: 0, status: .blocked),
        ])))

        #expect(await pollUntil { server.requestedSpaces.count == 3 })
        try await Task.sleep(for: .milliseconds(100))
        // The one that waits for the user, then by recency; three at most, and never the private one.
        #expect(server.requestedSpaces == ["blocked", "recent", "middle"])
        // Views are left alone until somebody opens the Space.
        #expect(store.snapshot.spaces.first { $0.spaceKey == "recent" }?.feed.count == 3)

        let recent = try #require(store.snapshot.spaces.first { $0.spaceKey == "recent" })
        store.selectSpace(recent)
        #expect(store.currentFeedSlice?.space?.feed == history("recent"))

        // The opened Space makes room for the next likely one, and none is asked for twice.
        #expect(await pollUntil { server.requestedSpaces.count == 4 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(server.requestedSpaces == ["blocked", "recent", "middle", "old"])
    }

    @Test("Messages that arrive after the prefetch are part of the first view")
    func laterMessagesAreMerged() async throws {
        let (store, server) = try await makeStore()
        store.handleSnapshotEvent(.snapshot(snapshot([space("open", number: 0, truncated: false), space("next", number: 1)])))
        #expect(await pollUntil { store.prefetchedFeedKeys == ["next"] })

        let grown = history("next") + [item("next-151")]
        store.handleSnapshotEvent(.snapshot(snapshot([
            space("open", number: 0, truncated: false),
            space("next", number: 1, updatedAt: 5, feed: Array(grown.suffix(3)), total: 151),
        ])))
        let next = try #require(store.snapshot.spaces.first { $0.spaceKey == "next" })
        store.selectSpace(next)
        #expect(store.currentFeedSlice?.space?.feed == Array(grown.suffix(150)))
    }

    @Test("Nothing is loaded ahead while hidden, in Low Power Mode or offline")
    func onlyWhenVisibleConnectedAndPowered() async throws {
        let spaces = snapshot([space("open", number: 0, truncated: false), space("next", number: 1)])
        for condition in ["hidden", "low power", "offline"] {
            let (store, server) = try await makeStore(delay: 0.05)
            store.handleSnapshotEvent(.snapshot(spaces))
            // Even when it begins only during the idle wait.
            switch condition {
            case "hidden": store.setAppPresentation(.hidden)
            case "low power": store.setLowPowerMode(true)
            default: store.handleSnapshotEvent(.disconnected(error: "gone"))
            }
            try await Task.sleep(for: .milliseconds(200))
            #expect(server.requestedSpaces.isEmpty, "\(condition)")

            store.setAppPresentation(.visible)
            store.setLowPowerMode(false)
            store.handleSnapshotEvent(.snapshot(spaces))
            #expect(await pollUntil { server.requestedSpaces == ["next"] }, "after \(condition)")
        }
    }

    @Test("After a failed request nothing more is tried before the next Space switch")
    func failureStopsUntilNextSwitch() async throws {
        let (store, server) = try await makeStore()
        server.fails = true
        let spaces = snapshot([
            space("open", number: 0, truncated: false),
            space("a", number: 1, updatedAt: 2),
            space("b", number: 2, updatedAt: 1),
        ])
        store.handleSnapshotEvent(.snapshot(spaces))
        #expect(await pollUntil { !server.requestedSpaces.isEmpty })
        for _ in 0..<5 {
            store.handleSnapshotEvent(.snapshot(spaces))
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(server.requestedSpaces == ["a"])
        #expect(store.prefetchedFeedKeys.isEmpty)

        server.fails = false
        store.selectSpace(try #require(store.snapshot.spaces.first { $0.spaceKey == "b" }))
        #expect(await pollUntil { server.requestedSpaces == ["a", "a"] })
    }

    @Test("Private content is never kept: not when the server says so, nor when the Space turned private meanwhile")
    func privateContentIsNotKept() async throws {
        let open = space("open", number: 0, truncated: false)
        for turnsPrivateMeanwhile in [false, true] {
            let (store, server) = try await makeStore()
            if turnsPrivateMeanwhile {
                server.holdsAnswers = true
            } else {
                server.answersWithPrivateItem = true
            }
            store.handleSnapshotEvent(.snapshot(snapshot([open, space("next", number: 1)])))
            #expect(await pollUntil { server.requestedSpaces == ["next"] })
            if turnsPrivateMeanwhile {
                store.handleSnapshotEvent(.snapshot(snapshot([open, space("next", number: 1, updatedAt: 5, local: true)])))
                server.holdsAnswers = false
            }
            #expect(await pollUntil { store.prefetchedFeedKeys == ["next"] })
            store.selectSpace(try #require(store.snapshot.spaces.first { $0.spaceKey == "next" }))
            #expect(store.currentFeedSlice?.space?.feed.count == 3, "turnsPrivateMeanwhile \(turnsPrivateMeanwhile)")
        }
    }

    @Test("A prefetched feed never pushes a viewed Space out of the cache and is the first to go")
    func cacheKeepsViewedSpaces() {
        var cache = SpaceFeedLRUCache(capacity: 2)
        cache.store(spaceKey: "viewed", feed: history("viewed"), totalCount: 150, updatedAt: 1, isPrivateLocal: false)
        cache.storePrefetched(spaceKey: "ahead", feed: history("ahead"), totalCount: 150, updatedAt: 1)
        #expect(cache.orderedKeys == ["ahead", "viewed"])
        cache.storePrefetched(spaceKey: "more", feed: history("more"), totalCount: 150, updatedAt: 1)
        #expect(cache.orderedKeys == ["ahead", "viewed"])
        cache.store(spaceKey: "opened", feed: history("opened"), totalCount: 150, updatedAt: 1, isPrivateLocal: false)
        #expect(cache.orderedKeys == ["viewed", "opened"])
    }

    // MARK: - Fixtures

    private func makeStore(delay: TimeInterval = 0) async throws -> (DeskStore, FeedServer) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-feed-prefetch-0123456789",
            localUnlockSecret: nil,
            device: nil
        )
        let server = FeedServer()
        let store = DeskStore(
            auth: auth,
            transport: server,
            wsFactory: MockWebSocketFactory(task: MockWebSocketTask()),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "FeedPrefetch-\(UUID().uuidString)")!,
            // The request of a Space that is opened must not mix with those made ahead.
            lazyFeedRestFallbackDelay: 60,
            feedPrefetchDelay: delay
        )
        store.setPairedForTesting(true)
        return (store, server)
    }

    private func snapshot(_ spaces: [Space]) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-2",
            generatedAt: 1_000,
            port: 8766,
            portKind: .remote,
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

    /// A Space as the server sends it: its last three messages, or all of them when not `truncated`.
    private func space(
        _ key: String,
        number: Int,
        updatedAt: Double = 1,
        status: PaneStatus = .working,
        local: Bool = false,
        truncated: Bool = true,
        feed: [FeedItem]? = nil,
        total: Int = 150
    ) -> Space {
        Space(
            spaceKey: key,
            workspaceId: "w-\(key)",
            number: number,
            label: key,
            isAthena: number == 0,
            focused: false,
            status: status,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: nil,
            activeOffload: nil,
            paneCount: 0,
            tabCount: 0,
            openDecisionCount: 0,
            blockedCount: 0,
            local: local,
            primaryPaneId: nil,
            panes: [],
            feed: feed ?? (truncated ? Array(history(key).suffix(3)) : history(key)),
            artifacts: [],
            updatedAt: updatedAt,
            feedTotalCount: total,
            feedTruncated: truncated
        )
    }
}

private func item(_ id: String, local: Bool = false) -> FeedItem {
    FeedItem(id: id, paneId: nil, role: .assistant, text: "Message \(id)", at: "2026-01-01T10:00:00Z", local: local)
}

private func history(_ key: String) -> [FeedItem] {
    (1...150).map { item("\(key)-\($0)") }
}

/// Answers `GET /api/spaces/:key/feed` with 150 messages and records which Spaces were asked for.
private final class FeedServer: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requestedSpaces: [String] = []
    private var _fails = false
    private var _holdsAnswers = false
    private var _answersWithPrivateItem = false

    var requestedSpaces: [String] { lock.withLock { _requestedSpaces } }
    var fails: Bool {
        get { lock.withLock { _fails } }
        set { lock.withLock { _fails = newValue } }
    }
    var holdsAnswers: Bool {
        get { lock.withLock { _holdsAnswers } }
        set { lock.withLock { _holdsAnswers = newValue } }
    }
    var answersWithPrivateItem: Bool {
        get { lock.withLock { _answersWithPrivateItem } }
        set { lock.withLock { _answersWithPrivateItem = newValue } }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        var body = Data(#"{"ok":true}"#.utf8)
        if url.lastPathComponent == "feed" {
            let key = url.pathComponents.dropLast().last!
            let isRefused = lock.withLock {
                _requestedSpaces.append(key)
                return _fails
            }
            if isRefused { throw URLError(.dataNotAllowed) }
            while holdsAnswers { try await Task.sleep(for: .milliseconds(5)) }
            var feed = history(key)
            if answersWithPrivateItem { feed[10] = item("\(key)-11", local: true) }
            body = try JSONEncoder().encode(
                SpaceFeedResponse(ok: true, spaceKey: key, feed: feed, totalCount: 150, hasMore: false, updatedAt: 1)
            )
        }
        return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }
}
