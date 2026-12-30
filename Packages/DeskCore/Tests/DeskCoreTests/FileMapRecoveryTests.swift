import Foundation
import os
import Testing
@testable import DeskCore

private let firstPath = "/Users/demo/scratch/desk/a.md"
private let oldPath = "/Users/demo/scratch/desk/old.md"

/// An index of two files of which the first page holds only the newest, or all of it.
private func index(whole: Bool) -> Data {
    let rows = (whole ? [firstPath, oldPath] : [firstPath]).map {
        #"{"path":"\#($0)","project":"desk","kind":"markdown","mtimeMs":1798139000000}"#
    }
    return Data("""
    {"ok":true,"generatedAt":1798140000000,"totalCount":2,"projects":[{"name":"desk","count":2}],"pins":[],
     "items":[\(rows.joined(separator: ","))],"rootsScanned":["/Users/demo/scratch"]}
    """.utf8)
}

private func limit(of request: URLRequest) -> String? {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "limit" }?.value
}

@Suite("File Map loading and recovery (JND-210)")
@MainActor
struct FileMapRecoveryTests {
    /// What the server does with the request for the whole index.
    private enum WholeIndex { case works, timesOut, serverError }

    private struct Desk {
        let store: MasterFileIndexStore
        let transport: MockHTTPTransport
        let whole: OSAllocatedUnfairLock<WholeIndex>

        var limits: [String] { transport.recordedRequests.compactMap(limit) }

        /// The load and, after it, the request for the whole index it may have started.
        @MainActor
        func load() async {
            await store.load().value
            await store.waitForFetch()
        }
    }

    /// A device on which `oldPath` was moved on the map, so the whole index is needed to show it.
    private func desk() async throws -> Desk {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "http://127.0.0.1:8765")!, bearerToken: DeskProtocolConstants.localLoopbackToken,
            localUnlockSecret: nil, device: nil
        )
        let defaults = try #require(UserDefaults(suiteName: "FileMapRecovery-\(UUID().uuidString)"))
        var saved = FileMapSaved()
        let keys = FileMapKeys(salt: saved.salt)
        saved.edits.assignments[keys.file(oldPath)] = FileMapSpot(project: keys.project("desk"), category: "spec")
        saved.save(to: defaults)

        let whole = OSAllocatedUnfairLock(initialState: WholeIndex.works)
        let transport = MockHTTPTransport()
        transport.handler = { request in
            guard limit(of: request) == "10000" else { return (index(whole: false), 200) }
            switch whole.withLock({ $0 }) {
            case .works: return (index(whole: true), 200)
            case .timesOut: throw URLError(.timedOut)
            case .serverError: return (Data(#"{"error":"Disk trouble"}"#.utf8), 500)
            }
        }
        let store = MasterFileIndexStore(api: DeskAPIClient(auth: auth, transport: transport), defaults: defaults)
        return Desk(store: store, transport: transport, whole: whole)
    }

    @Test("A moved file that is not on the first page brings the whole index, once")
    func wholeIndex() async throws {
        let desk = try await desk()
        await desk.load()
        #expect(desk.limits == ["500", "10000"])
        #expect(desk.store.map.scene.file(oldPath)?.spot.category == "spec")
        await desk.load()
        #expect(desk.limits == ["500", "10000", "10000"])
    }

    @Test("A whole index that fails keeps the first page, and coming back asks again", arguments: [false, true])
    func failedWholeIndex(isServerError: Bool) async throws {
        let desk = try await desk()
        desk.whole.withLock { $0 = isServerError ? .serverError : .timesOut }
        await desk.load()
        #expect(desk.limits == ["500", "10000"])
        #expect(desk.store.status == .ready && !desk.store.isLoading)
        #expect(desk.store.visibleCount == 1 && desk.store.map.scene.file(firstPath) != nil, "the first page stays")
        #expect(desk.store.refreshError != nil)

        desk.whole.withLock { $0 = .works }
        await desk.load()
        #expect(desk.limits == ["500", "10000", "500", "10000"])
        #expect(desk.store.map.scene.fileCount == 2)
        #expect(desk.store.refreshError == nil && !desk.store.isLoading)
    }

    @Test("Trying again after a failed first load shows that it loads, then the files")
    func tryAgain() async throws {
        let desk = try await desk()
        let isDown = OSAllocatedUnfairLock(initialState: true)
        desk.transport.handler = { _ in
            if isDown.withLock({ $0 }) { throw URLError(.timedOut) }
            return (index(whole: true), 200)
        }
        await desk.load()
        guard case .failed = desk.store.status else {
            Issue.record("expected a failure, got \(desk.store.status)")
            return
        }
        #expect(!desk.store.isLoading)
        #expect(desk.store.status.notice?.title == "File Map could not be loaded")
        #expect(desk.store.status.notice?.detail.hasSuffix("Check that Desk Server is running, then try again.") == true)

        isDown.withLock { $0 = false }
        let retry = desk.store.load()
        #expect(desk.store.status == .loading && desk.store.status.notice == nil && desk.store.isLoading)
        await retry.value
        #expect(desk.store.status == .ready && desk.store.map.scene.fileCount == 2)
    }

    @Test("The index is given longer to answer than other requests, as the server scans the disk first")
    func timeout() async throws {
        let desk = try await desk()
        await desk.load()
        #expect(desk.transport.recordedRequests.map(\.timeoutInterval) == [60, 60])
    }
}

@Suite("File Map is called File Map (JND-210)")
struct FileMapLabelTests {
    @Test("The tour uses the new name", arguments: HelpWizardPlatform.allCases)
    func tour(platform: HelpWizardPlatform) throws {
        let step = try #require(HelpWizardContent.steps(for: platform).first { $0.id == .files })
        #expect(step.title == "File Map")
        #expect(step.summary.hasPrefix("File Map, "))
    }

    @Test("Every notice names File Map")
    func notices() {
        for status in [MasterFileIndexStatus.unsupportedServer, .locked, .failed("x")] {
            #expect(status.notice?.title.hasPrefix("File Map ") == true)
        }
    }
}
