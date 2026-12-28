import Foundation
import Testing
@testable import DeskCore

private let gigabyte = 1_073_741_824

private let statsJSON = """
{"ok":true,"enabled":true,"running":false,"lastRunAt":"2026-12-27T15:34:15.119Z","lastError":null,
 "hot":{"bytes":3221225472,"sessions":42,"capBytes":10737418240,"overCap":false,"days":14},
 "warm":{"bytes":49152,"sessions":1,"capBytes":4294967296,"overCap":false},
 "cold":{"bytes":2147483648,"sessions":7,"capBytes":53687091200,"overCap":false,"status":"unmounted",
         "root":"/Volumes/Ext/desk-memory-archive","pending":3},
 "sources":[{"provider":"claude","sessions":900,"bytes":4294967296},{"provider":"codex","sessions":200,"bytes":1024}],
 "sealedSkipped":2}
"""

private let settingsJSON = """
{"ok":true,"settings":{"enabled":true,"hotDays":14,"hotCapMb":10240,"warmCapMb":4096,"coldCapMb":51200,"coldRoot":null}}
"""

private func searchJSON(_ title: String, location: String = "original") -> Data {
    Data("""
    {"ok":true,"query":"walrus","hits":[{"id":"doc-1","provider":"claude","sessionId":"11111111-1111",
     "title":"\(title)","project":"app","startedAt":null,"updatedAt":"2026-11-17T15:34:14.530Z",
     "snippet":"build the walrus feature","summary":"We decided to ship it.","location":"\(location)"}]}
    """.utf8)
}

private func body(_ request: URLRequest) -> [String: Any] {
    (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
}

@Suite("Agent memory models (JND-149)")
struct AgentMemoryModelTests {
    @Test("Decodes the server's stats, settings and search answers")
    func contract() throws {
        let stats = try JSONDecoder().decode(AgentMemoryStats.self, from: Data(statsJSON.utf8))
        #expect(stats.hot.days == 14)
        #expect(stats.cold.status == .unmounted)
        #expect(stats.cold.pending == 3)
        #expect(stats.sources.map(\.provider) == ["claude", "codex"])
        #expect(stats.sealedSkipped == 2)
        let settings = try JSONDecoder().decode(AgentMemorySettingsResponse.self, from: Data(settingsJSON.utf8))
        #expect(settings.settings.coldRoot == nil)
        #expect(settings.settings.coldCapMb == 51_200)
        let search = try JSONDecoder().decode(AgentMemorySearchResponse.self, from: searchJSON("Walrus", location: "archive"))
        #expect(search.hits.first?.location == .archive)
    }

    @Test("A status or location this app does not know is not an error")
    func futureValues() throws {
        let stats = try JSONDecoder().decode(
            AgentMemoryStats.self,
            from: Data(statsJSON.replacingOccurrences(of: "unmounted", with: "rebuilding").utf8)
        )
        #expect(stats.cold.status == .unknown)
        let search = try JSONDecoder().decode(AgentMemorySearchResponse.self, from: searchJSON("x", location: "cloud"))
        #expect(search.hits.first?.location == .unknown)
    }

    @Test("A change sends only the fields it sets")
    func patchEncoding() throws {
        let data = try JSONEncoder().encode(AgentMemoryPatch(warmCapMb: 2048))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object.keys.sorted() == ["warmCapMb"])
    }

    @Test("Sizes read the same in every locale", arguments: [
        (0, "0 KB"), (49_152, "48 KB"), (10_276_045, "9.8 MB"), (4 * gigabyte, "4.0 GB"), (1_536 * gigabyte, "1.5 TB"),
    ])
    func sizes(bytes: Int, text: String) {
        #expect(AgentMemoryFormatter.size(bytes) == text)
    }

    @Test("A bar is never over full, even with no cap")
    func bars() {
        #expect(AgentMemoryFormatter.fraction(5, of: 10) == 0.5)
        #expect(AgentMemoryFormatter.fraction(20, of: 10) == 1)
        #expect(AgentMemoryFormatter.fraction(5, of: 0) == 0)
    }

    @Test("Sliders work in gigabytes and days, and stretch to a value set elsewhere")
    func sliders() throws {
        var settings = try JSONDecoder().decode(AgentMemorySettingsResponse.self, from: Data(settingsJSON.utf8)).settings
        #expect(AgentMemoryLimit.hotCap.value(in: settings) == 10)
        #expect(AgentMemoryLimit.warmCap.patch(for: 2.5) == AgentMemoryPatch(warmCapMb: 2560))
        #expect(AgentMemoryLimit.hotDays.patch(for: 30) == AgentMemoryPatch(hotDays: 30))
        #expect(AgentMemoryLimit.coldCap.range(for: settings) == 5...500)
        settings.coldCapMb = 2_048_000
        #expect(AgentMemoryLimit.coldCap.range(for: settings) == 5...2000)
        #expect(AgentMemoryLimit.coldCap.label(for: 50) == "50 GB")
        #expect(AgentMemoryLimit.warmCap.label(for: 2.5) == "2.5 GB")
        #expect(AgentMemoryLimit.hotDays.label(for: 1) == "1 day")
    }

    @Test("Only a cold cap below what is archived warns that archives will be removed")
    func removalWarning() throws {
        let stats = try JSONDecoder().decode(AgentMemoryStats.self, from: Data(statsJSON.utf8))
        #expect(AgentMemoryLimit.coldCap.removalWarning(for: 5, stats: stats) == nil)
        #expect(AgentMemoryLimit.coldCap.removalWarning(for: 1, stats: stats)?.contains("2.0 GB") == true)
        #expect(AgentMemoryLimit.warmCap.removalWarning(for: 0.5, stats: stats) == nil)
    }
}

@Suite("Agent memory store (JND-149)")
@MainActor
struct AgentMemoryStoreTests {
    private func makeStore(
        handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)
    ) async throws -> (store: AgentMemoryStore, transport: MockHTTPTransport) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "http://127.0.0.1:8765")!,
            bearerToken: DeskProtocolConstants.localLoopbackToken,
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = handler
        let store = AgentMemoryStore(api: DeskAPIClient(auth: auth, transport: transport), searchDebounce: .milliseconds(1))
        return (store, transport)
    }

    private nonisolated static func healthy(_ request: URLRequest) throws -> (Data, Int) {
        switch request.url!.path {
        case "/api/memory/stats": return (Data(statsJSON.utf8), 200)
        case "/api/memory/settings": return (Data(settingsJSON.utf8), 200)
        default: return (searchJSON("Walrus"), 200)
        }
    }

    @Test("Loads the stats and the settings")
    func load() async throws {
        let (store, _) = try await makeStore(handler: Self.healthy)
        await store.refresh()
        #expect(store.status == .ready)
        #expect(store.stats?.cold.sessions == 7)
        #expect(store.settings?.hotDays == 14)
    }

    @Test("An older server and a locked device are explained, not failed", arguments: [
        (404, "Not Found", AgentMemoryStatus.unsupportedServer),
        (403, #"{"ok":false,"locked":true,"error":"Unlock"}"#, AgentMemoryStatus.locked),
    ])
    func refusals(code: Int, answer: String, expected: AgentMemoryStatus) async throws {
        let (store, _) = try await makeStore { _ in (Data(answer.utf8), code) }
        await store.refresh()
        #expect(store.status == expected)
        #expect(store.stats == nil && store.settings == nil)
        #expect(store.status.notice != nil)
    }

    @Test("Saving sends the change and shows what the server kept")
    func save() async throws {
        // The fake server keeps the change it accepted, because the store reads the settings back.
        final class Server: @unchecked Sendable { var saved = false }
        let server = Server()
        let (store, transport) = try await makeStore { request in
            if request.httpMethod == "PATCH" { server.saved = true }
            if server.saved, request.url!.path == "/api/memory/settings" {
                return (Data(settingsJSON.replacingOccurrences(of: "\"hotDays\":14", with: "\"hotDays\":30").utf8), 200)
            }
            return try Self.healthy(request)
        }
        await store.refresh()
        #expect(await store.save(AgentMemoryPatch(hotDays: 30)))
        #expect(store.settings?.hotDays == 30)
        let sent = try #require(transport.recordedRequests.first { $0.httpMethod == "PATCH" })
        #expect(sent.url?.path == "/api/memory/settings")
        #expect(body(sent)["hotDays"] as? Int == 30)
        #expect(body(sent).count == 1)
        #expect(store.saveError == nil)
    }

    @Test("A refused change keeps the old settings and says why")
    func refusedSave() async throws {
        let (store, _) = try await makeStore { request in
            if request.httpMethod == "PATCH" {
                return (Data(#"{"ok":false,"error":"That drive is not mounted."}"#.utf8), 409)
            }
            return try Self.healthy(request)
        }
        await store.refresh()
        #expect(await store.save(AgentMemoryPatch(coldRoot: "/Volumes/Ext/a")) == false)
        #expect(store.saveError?.contains("not mounted") == true)
        #expect(store.settings?.coldRoot == nil)
    }

    @Test("Typing searches, and clearing the field clears the results")
    func search() async throws {
        let (store, transport) = try await makeStore(handler: Self.healthy)
        store.query = "walrus feature"
        await store.waitForSearch()
        #expect(store.hits.map(\.title) == ["Walrus"])
        #expect(store.hasSearched && !store.isSearching)
        let sent = try #require(transport.recordedRequests.last)
        let items = URLComponents(url: sent.url!, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first { $0.name == "q" }?.value == "walrus feature")
        store.query = "   "
        await store.waitForSearch()
        #expect(store.hits.isEmpty && !store.hasSearched)
    }

    @Test("Reset drops private history, so a locked or unpaired device keeps none")
    func reset() async throws {
        let (store, _) = try await makeStore(handler: Self.healthy)
        await store.refresh()
        store.query = "walrus"
        await store.waitForSearch()
        let revision = store.resetRevision
        store.reset()
        await store.waitForSearch()
        #expect(store.stats == nil && store.settings == nil && store.hits.isEmpty && store.query.isEmpty)
        #expect(store.status == .loading)
        #expect(store.resetRevision == revision + 1)
    }
}
