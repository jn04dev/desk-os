import Foundation
import Testing
@testable import DeskCore

@Suite("The session and the server on this Mac (JND-207)")
@MainActor
struct DeskStoreBackendTests {
    private nonisolated static let local = "http://127.0.0.1:8765/"
    private nonisolated static let health = Data(#"{"ok":true,"service":"desk-v2","portKind":"local"}"#.utf8)

    /// A paired store whose server says that it is there and nothing else.
    private func store(pairedWith server: String) async throws -> (DeskStore, MockHTTPTransport) {
        let (store, transport) = try await SetupFixture.store(pairedWith: server) { request in
            guard request.url?.path == "/api/health" else { throw DeskAPIError.network("offline") }
            return (Self.health, 200)
        }
        await store.bootstrap()
        return (store, transport)
    }

    private func embeddedMac() -> FakeBackendMac {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        return mac
    }

    @Test("At launch a session with this Mac brings back the server that Desk runs")
    func launch() async throws {
        let (store, _) = try await store(pairedWith: Self.local)
        let mac = embeddedMac()
        let backend = EmbeddedBackendManager(system: mac, host: .arm64)
        await store.useBackend(backend)
        #expect(backend.ownsRunningServer && mac.launches.count == 1 && mac.brokenPromises.isEmpty)
        #expect(store.toast == nil)
        await store.unpair()
    }

    @Test("A session with another Mac never touches this one")
    func remote() async throws {
        let (store, _) = try await store(pairedWith: "https://office-mini.example.ts.net/")
        let mac = embeddedMac()
        let backend = EmbeddedBackendManager(system: mac, host: .arm64)
        await store.useBackend(backend)
        await store.refreshAfterWake(backend: backend)
        #expect(mac.launches.isEmpty && mac.healthLooks == 0)
        #expect(backend.status == .idle)
        await store.unpair()
    }

    @Test("The person hears about a problem that waiting does not solve")
    func toast() async throws {
        let (store, _) = try await store(pairedWith: Self.local)
        let mac = embeddedMac()
        mac.settingIsReadable = false
        await store.useBackend(EmbeddedBackendManager(system: mac, host: .arm64))
        #expect(store.toast?.message == BackendProblem.configUnreadable.localizedDescription)
        #expect(store.toast?.isError == true)
        await store.unpair()
    }

    @Test("The person hears that Desk stopped trying, also long after the launch")
    func toastLater() async throws {
        let (store, _) = try await store(pairedWith: Self.local)
        let mac = embeddedMac()
        let backend = EmbeddedBackendManager(system: mac, host: .arm64)
        await store.useBackend(backend)
        mac.launchFails = true
        mac.crash(try #require(mac.servers.first).process)
        for _ in 0..<2000 where backend.status != .unavailable(.gaveUp) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(store.toast?.message == BackendProblem.gaveUp.localizedDescription)
        await store.unpair()
    }

    @Test("Waking up asks for the health at once, and then for what is new")
    func wake() async throws {
        let (store, transport) = try await store(pairedWith: Self.local)
        let mac = embeddedMac()
        let backend = EmbeddedBackendManager(system: mac, host: .arm64)
        await store.useBackend(backend)
        let looks = mac.healthLooks
        let before = transport.recordedRequests.count
        await store.refreshAfterWake(backend: backend)
        #expect(mac.healthLooks == looks + 1)
        let paths = transport.recordedRequests.dropFirst(before).compactMap { $0.url?.path }
        let asked = try #require(paths.firstIndex(of: "/api/health"))
        let refreshed = try #require(paths.lastIndex(of: "/api/snapshot"))
        #expect(asked < refreshed)
        await store.unpair()
    }

    @Test("Waking up starts a server that ended while the Mac slept")
    func wakeStarts() async throws {
        let (store, _) = try await store(pairedWith: Self.local)
        let mac = embeddedMac()
        mac.parksRetries = true
        let backend = EmbeddedBackendManager(system: mac, host: .arm64)
        await store.useBackend(backend)
        mac.crash(try #require(mac.servers.first).process)
        await store.refreshAfterWake(backend: backend)
        #expect(backend.ownsRunningServer && mac.launches.count == 2)
        mac.parksRetries = false
        await store.unpair()
    }

    @Test("An unpaired Desk asks nobody")
    func unpaired() async throws {
        let (store, transport) = try await SetupFixture.store(pairedWith: nil) { _ in (Self.health, 200) }
        let mac = embeddedMac()
        let backend = EmbeddedBackendManager(system: mac, host: .arm64)
        await store.useBackend(backend)
        await store.refreshAfterWake(backend: backend)
        #expect(mac.healthLooks == 0 && mac.launches.isEmpty && transport.recordedRequests.isEmpty)
    }
}
