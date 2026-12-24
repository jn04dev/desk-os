import Foundation
import os
import Testing
@testable import DeskCore

private let dayMs = 86_400_000.0
private let nowMs = 1_798_140_000_000.0

private func item(
    _ name: String,
    project: String = "desk",
    kind: MasterFileKind = .html,
    ageDays: Double = 1,
    bucket: MasterFileBucket = .unknown,
    pin: MasterFilePinTarget? = nil
) -> MasterFileItem {
    MasterFileItem(
        id: name,
        path: "/Users/demo/scratch/\(project)/\(name)",
        name: name,
        project: project,
        kind: kind,
        sizeBytes: 2048,
        mtimeMs: nowMs - ageDays * dayMs,
        bucket: bucket,
        pinned: pin != nil,
        pinKind: pin,
        sourceRoot: .scratch
    )
}

@Suite("Master File Index models (JND-148)")
struct MasterFileIndexModelTests {
    @Test("Decodes the full server contract")
    func fullResponse() throws {
        let json = """
        {"ok":true,"generatedAt":1798140000000,"totalCount":1240,
         "projects":[{"name":"vitality-grove","count":42,"latestMtimeMs":1798140000000,"pinned":true}],
         "pins":[{"id":"pin-1","targetType":"project","target":"vitality-grove","label":"Vitality","createdAt":"2026-12-24T10:00:00Z"}],
         "items":[{"id":"file-1","path":"/Users/demo/scratch/vitality-grove/index.html","name":"index.html",
                   "project":"vitality-grove","kind":"html","sizeBytes":12345,"mtimeMs":1798140000000.5,
                   "bucket":"last_7d","pinned":true,"pinKind":"project","sourceRoot":"scratch","previewable":false}],
         "rootsScanned":["/Users/demo/scratch"],"devDriveMounted":true,"omittedCount":3,"partialRoots":["/Volumes/Dev"]}
        """
        let index = try JSONDecoder().decode(MasterFileIndexResponse.self, from: Data(json.utf8))
        #expect(index.totalCount == 1240)
        #expect(index.projects == [MasterFileProject(name: "vitality-grove", count: 42, latestMtimeMs: nowMs, pinned: true)])
        #expect(index.pins.first?.targetType == .project)
        #expect(index.devDriveMounted)
        #expect(index.omittedCount == 3)
        #expect(index.partialRoots == ["/Volumes/Dev"])
        let file = try #require(index.items.first)
        #expect(file.kind == .html)
        #expect(file.bucket == .last7Days)
        #expect(file.pinned && file.pinKind == .project && !file.isFilePinned)
        #expect(file.sourceRoot == .scratch)
        #expect(!file.previewable)
    }

    @Test("Decodes a minimal response, unknown future values, and skips only the unreadable rows")
    func minimalAndFutureResponse() throws {
        let minimal = try JSONDecoder().decode(MasterFileIndexResponse.self, from: Data(#"{"ok":true,"items":[]}"#.utf8))
        #expect(minimal.items.isEmpty && minimal.totalCount == 0 && !minimal.devDriveMounted)

        let json = """
        {"ok":true,"generatedAt":1798140000000,"pins":[{"id":"p","targetType":"galaxy","target":"x"}],
         "items":[{"path":"/Users/demo/a.usdz","kind":"hologram","bucket":"last_century","sourceRoot":"moon","pinKind":"galaxy"},
                  {"name":"no path"}, 7]}
        """
        let future = try JSONDecoder().decode(MasterFileIndexResponse.self, from: Data(json.utf8))
        #expect(future.items.count == 1)
        #expect(future.pins.isEmpty)
        let file = try #require(future.items.first)
        #expect(file.name == "a.usdz")
        #expect(file.kind == .other)
        #expect(file.bucket == .unknown)
        #expect(file.sourceRoot == .other)
        #expect(file.pinKind == nil)
    }

    @Test("Another JSON answer is not read as an empty index")
    func unrelatedJSON() {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(MasterFileIndexResponse.self, from: Data(#"{"ok":true}"#.utf8))
        }
    }

    @Test("Groups into Pinned, Last 7 Days, Last 30 Days, Last 6 Months and Older, newest first")
    func grouping() {
        let items = [
            item("old.html", ageDays: 400),
            item("month.html", ageDays: 20, bucket: .last30Days),
            item("week-b.html", ageDays: 3, bucket: .last7Days),
            item("week-a.html", ageDays: 1),
            item("half.html", ageDays: 90),
            item("project-pin.html", ageDays: 1, bucket: .last7Days, pin: .project),
            item("file-pin.html", ageDays: 200, bucket: .pinned, pin: .file),
        ]
        let sections = MasterFileIndexFormatter.sections(items: items, nowMs: nowMs)
        #expect(sections.map(\.title) == ["Pinned", "Last 7 Days", "Last 30 Days", "Last 6 Months", "Older"])
        #expect(sections.map { $0.items.map(\.name) } == [
            ["file-pin.html", "project-pin.html"],
            ["week-a.html", "week-b.html"],
            ["month.html"],
            ["half.html"],
            ["old.html"],
        ])
        #expect(MasterFileIndexFormatter.sections(items: [], nowMs: nowMs).isEmpty)
    }

    @Test("Search needs every word, ignores case and accents, and never matches the scanned folder")
    func searchFiltering() {
        let items = [
            item("Résumé Q4.pdf", project: "hiring", kind: .pdf),
            item("index.html", project: "vitality-grove"),
        ]
        func names(_ search: String) -> [String] {
            MasterFileIndexFormatter.filter(items, by: MasterFileFilter(search: search), roots: ["/Users/demo/scratch"]).map(\.name)
        }
        #expect(names("q4 RESUME") == ["Résumé Q4.pdf"])
        #expect(names("grove index") == ["index.html"])
        #expect(names("pdf") == ["Résumé Q4.pdf"])
        #expect(names("resume grove").isEmpty)
        #expect(names("users").isEmpty)
        #expect(names("  ").count == 2)
    }

    @Test("Project and kind filters combine")
    func projectAndKindFiltering() {
        let items = [
            item("a.html", project: "Desk"),
            item("b.md", project: "desk", kind: .markdown),
            item("c.md", project: "other", kind: .markdown),
        ]
        let byProject = MasterFileIndexFormatter.filter(items, by: MasterFileFilter(project: "desk"))
        #expect(byProject.map(\.name) == ["a.html", "b.md"])
        let both = MasterFileIndexFormatter.filter(items, by: MasterFileFilter(project: "desk", kind: .reports))
        #expect(both.map(\.name) == ["b.md"])
    }

    @Test("Applying pins updates files, projects and buckets, and undoing it restores them")
    func applyingPins() throws {
        let index = MasterFileIndexResponse(
            generatedAt: nowMs,
            projects: [MasterFileProject(name: "desk"), MasterFileProject(name: "other")],
            items: [item("a.html", ageDays: 20, bucket: .last30Days), item("b.html", project: "other", bucket: .last7Days)]
        )
        let pinned = index.applying(pins: [
            MasterFilePin(id: "1", targetType: .file, target: index.items[0].path),
            MasterFilePin(id: "2", targetType: .project, target: "Other"),
        ])
        #expect(pinned.items.map(\.pinKind) == [.file, .project])
        #expect(pinned.items.map(\.bucket) == [.pinned, .last7Days])
        #expect(pinned.projects.map(\.pinned) == [false, true])
        #expect(pinned.applying(pins: []) == index)
    }

    @Test("Projects list pinned first, then the most recently active")
    func projectOrder() {
        let ordered = MasterFileIndexFormatter.orderedProjects([
            MasterFileProject(name: "stale", latestMtimeMs: 1),
            MasterFileProject(name: "fresh", latestMtimeMs: 9),
            MasterFileProject(name: "pinned", latestMtimeMs: 0, pinned: true),
        ])
        #expect(ordered.map(\.name) == ["pinned", "fresh", "stale"])
    }

    @Test("Request parameters: only what is set, with an over-long search cut to the server's limit")
    func queryItems() {
        #expect(MasterFileFilter(search: "  ").queryItems(limit: 500, refresh: false) == [URLQueryItem(name: "limit", value: "500")])
        let full = MasterFileFilter(search: " a b ", project: "desk", kind: .images).queryItems(limit: 1000, refresh: true)
        #expect(full.map { "\($0.name)=\($0.value ?? "")" } == ["q=a b", "project=desk", "kind=image", "limit=1000", "refresh=1"])
        #expect(MasterFileFilter(search: String(repeating: "x", count: 300)).search.count == 200)
    }

    @Test("Row labels")
    func labels() {
        #expect(MasterFileIndexFormatter.sizeLabel(bytes: 512) == "512 B")
        #expect(MasterFileIndexFormatter.sizeLabel(bytes: 1536) == "1.5 KB")
        #expect(MasterFileIndexFormatter.sizeLabel(bytes: 25 * 1024 * 1024) == "25 MB")
        let now = Date(timeIntervalSince1970: nowMs / 1000)
        #expect(MasterFileIndexFormatter.relativeTimeLabel(mtimeMs: nowMs - 2 * 3_600_000, now: now) == "2h ago")
        #expect(MasterFileIndexFormatter.relativeTimeLabel(mtimeMs: nowMs - 3 * dayMs, now: now) == "3d ago")
        #expect(MasterFileIndexFormatter.relativeTimeLabel(mtimeMs: nowMs + 5000, now: now) == "just now")
    }

    @Test("The retired Files tab decodes to the Feed")
    func legacySpaceTab() throws {
        #expect(SpaceTab.allCases == [.feed, .terminal])
        #expect(SpaceTab(stored: "Files") == .feed)
        let tabs = try JSONDecoder().decode([SpaceTab].self, from: Data(#"["Files","Terminal","Feed"]"#.utf8))
        #expect(tabs == [.feed, .terminal, .feed])
        #expect(String(decoding: try JSONEncoder().encode([SpaceTab.terminal]), as: UTF8.self) == #"["Terminal"]"#)
    }
}

@Suite("Master File Index store (JND-148)")
@MainActor
struct MasterFileIndexStoreTests {
    private func makeStore(
        handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)
    ) async throws -> (store: MasterFileIndexStore, transport: MockHTTPTransport) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "http://127.0.0.1:8765")!,
            bearerToken: DeskProtocolConstants.localLoopbackToken,
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = handler
        let store = MasterFileIndexStore(api: DeskAPIClient(auth: auth, transport: transport), searchDebounce: .milliseconds(1))
        return (store, transport)
    }

    private nonisolated static func row(_ name: String, project: String = "desk", pinKind: String? = nil) -> String {
        let pin = pinKind.map { #","pinned":true,"pinKind":"\#($0)""# } ?? ""
        return #"{"path":"/Users/demo/scratch/\#(project)/\#(name)","project":"\#(project)","kind":"html","bucket":"last_7d","mtimeMs":1798139000000\#(pin)}"#
    }

    private nonisolated static func index(_ rows: [String], total: Int? = nil, pins: String = "[]") -> Data {
        Data("""
        {"ok":true,"generatedAt":1798140000000,"totalCount":\(total ?? rows.count),"projects":[{"name":"desk"}],
         "pins":\(pins),"items":[\(rows.joined(separator: ","))],"rootsScanned":["/Users/demo/scratch"]}
        """.utf8)
    }

    private nonisolated static func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
    }

    @Test("A server without the route shows the update message and never fails", arguments: [404, 405])
    func unsupportedServer(statusCode: Int) async throws {
        let (store, _) = try await makeStore { _ in (Data("Not Found".utf8), statusCode) }
        await store.load().value
        #expect(store.status == .unsupportedServer)
        #expect(store.status.notice?.detail == "Update Desk Server to enable Master File Index")
        #expect(store.sections.isEmpty && !store.isLoading)
    }

    @Test("A locked device shows the unlock message and drops the files it had")
    func lockedDevice() async throws {
        let (store, transport) = try await makeStore { _ in (Self.index([Self.row("a.html")]), 200) }
        await store.load().value
        #expect(store.visibleCount == 1)
        transport.handler = { _ in (Data(#"{"ok":false,"locked":true,"error":"Unlock first"}"#.utf8), 403) }
        await store.load().value
        #expect(store.status == .locked)
        #expect(store.status.notice?.detail == "Unlock local access on your Mac to browse indexed files")
        #expect(store.sections.isEmpty && store.projects.isEmpty)
    }

    @Test("A 403 that is not a lock is an error, and a failed refresh keeps the files")
    func failures() async throws {
        let (store, transport) = try await makeStore { _ in (Data(#"{"ok":false,"error":"Origin refused"}"#.utf8), 403) }
        await store.load().value
        #expect(store.status == .failed("Origin refused"))
        transport.handler = { _ in (Self.index([Self.row("a.html")]), 200) }
        await store.load().value
        transport.handler = { _ in (Data(#"{"error":"Disk trouble"}"#.utf8), 500) }
        await store.load().value
        #expect(store.status == .ready && store.visibleCount == 1)
        #expect(store.refreshError == "Disk trouble")
    }

    @Test("Search filters the loaded files at once, then shows what the server found beyond them")
    func searchIsInstantThenComplete() async throws {
        let (store, transport) = try await makeStore { request in
            Self.query(request)["q"] == "plan"
                ? (Self.index([Self.row("plan.html"), Self.row("old-plan.html")]), 200)
                : (Self.index([Self.row("plan.html"), Self.row("other.html")], total: 900), 200)
        }
        await store.load().value
        #expect(store.visibleCount == 2 && store.totalCount == 900 && store.hasMore)

        store.searchText = "plan"
        #expect(store.sections.flatMap(\.items).map(\.name) == ["plan.html"])
        #expect(!store.hasMore)
        await store.waitForFetch()
        #expect(store.visibleCount == 2)

        store.searchText = ""
        #expect(store.sections.flatMap(\.items).map(\.name).contains("other.html"))
        await store.waitForFetch()
        #expect(store.totalCount == 900)
        #expect(transport.recordedRequests.count == 3)
    }

    @Test("Choosing a project twice shows all projects again; Load more raises the limit")
    func projectAndLimit() async throws {
        let (store, transport) = try await makeStore { _ in (Self.index([Self.row("a.html")], total: 900), 200) }
        await store.load().value
        store.toggleProject("desk")
        await store.waitForFetch()
        #expect(Self.query(transport.recordedRequests.last!)["project"] == "desk")
        store.toggleProject("desk")
        #expect(store.selectedProject == nil)
        await store.waitForFetch()
        await store.loadMore()?.value
        #expect(Self.query(transport.recordedRequests.last!) == ["limit": "1000"])

        // A failed page is asked for again, not skipped.
        transport.handler = { _ in (Data(), 500) }
        await store.loadMore()?.value
        await store.loadMore()?.value
        #expect(transport.recordedRequests.suffix(2).map { Self.query($0)["limit"] } == ["1500", "1500"])
    }

    @Test("A rescan interrupted by a search is still asked for")
    func rescanSurvivesSearch() async throws {
        let (store, transport) = try await makeStore { _ in (Self.index([]), 200) }
        store.load(rescan: true)
        store.searchText = "plan"
        await store.waitForFetch()
        #expect(Self.query(transport.recordedRequests.last!)["refresh"] == "1")
        await store.load().value
        #expect(Self.query(transport.recordedRequests.last!)["refresh"] == nil)
    }

    @Test("Pinning posts the file, unpinning deletes its pin by id")
    func pinToggle() async throws {
        let path = "/Users/demo/scratch/desk/a.html"
        let pin = #"[{"id":"pin/1","targetType":"file","target":"\#(path)"}]"#
        let pinned = OSAllocatedUnfairLock(initialState: false)
        let (store, transport) = try await makeStore { request in
            switch request.httpMethod {
            case "POST":
                pinned.withLock { $0 = true }
                return (Data(#"{"ok":true,"pins":\#(pin)}"#.utf8), 201)
            case "DELETE":
                pinned.withLock { $0 = false }
                return (Data(#"{"ok":true,"pins":[]}"#.utf8), 200)
            default:
                let isPinned = pinned.withLock { $0 }
                return (Self.index([Self.row("a.html", pinKind: isPinned ? "file" : nil)], pins: isPinned ? pin : "[]"), 200)
            }
        }
        await store.load().value
        let file = try #require(store.sections.first?.items.first)
        #expect(await store.toggleFilePin(file) == nil)
        #expect(store.sections.map(\.kind) == [.pinned])
        await store.waitForFetch()
        #expect(store.sections.map(\.kind) == [.pinned])
        let post = try #require(transport.recordedRequests.last { $0.httpMethod == "POST" })
        let body = try #require(JSONSerialization.jsonObject(with: post.httpBody ?? Data()) as? [String: String])
        #expect(body == ["targetType": "file", "target": path, "label": "a.html"])

        #expect(await store.toggleFilePin(file) == nil)
        let delete = try #require(transport.recordedRequests.last { $0.httpMethod == "DELETE" })
        #expect(delete.url?.absoluteString.hasSuffix("/api/files/pins/pin%2F1") == true)
        #expect(store.sections.map(\.kind) == [.last7Days])
        #expect(store.savingPinTargets.isEmpty)
    }

    @Test("Reset drops the files, the filters and any answer still on its way")
    func reset() async throws {
        let (store, _) = try await makeStore { _ in (Self.index([Self.row("a.html")]), 200) }
        await store.load().value
        store.searchText = "a"
        let revision = store.resetRevision
        store.reset()
        await Task.yield()
        #expect(store.sections.isEmpty && store.projects.isEmpty && store.totalCount == 0)
        #expect(store.searchText.isEmpty && store.status == .loading && !store.isLoading)
        #expect(store.resetRevision == revision &+ 1)
    }
}
