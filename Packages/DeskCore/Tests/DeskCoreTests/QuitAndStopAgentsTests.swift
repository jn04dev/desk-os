import Foundation
import Testing
@testable import DeskCore

@Suite("Quit reminder (JND-203)")
struct QuitReminderTests {
    private func withStore(_ body: (QuitReminderStore, UserDefaults) throws -> Void) throws {
        let suite = "quit-reminder-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(QuitReminderStore(defaults: defaults), defaults)
    }

    @Test("It shows until the person turns it off, and can come back")
    func persistence() throws {
        try withStore { store, defaults in
            #expect(!store.isSuppressed)
            #expect(QuitReminder.isNeeded(cause: .person, isPaired: true, store: store))
            #expect(QuitReminder.finish(quits: true, doNotRemindAgain: true, store: store))
            #expect(defaults.bool(forKey: "desk.mac.suppressQuitAgentReminder"))
            // A new start of the app reads the same defaults.
            #expect(!QuitReminder.isNeeded(cause: .person, isPaired: true, store: QuitReminderStore(defaults: defaults)))
            store.isSuppressed = false
            #expect(defaults.object(forKey: "desk.mac.suppressQuitAgentReminder") == nil)
            #expect(QuitReminder.isNeeded(cause: .person, isPaired: true, store: store))
        }
    }

    @Test("Cancel and an empty checkbox change nothing")
    func cancel() throws {
        try withStore { store, _ in
            #expect(!QuitReminder.finish(quits: false, doNotRemindAgain: true, store: store))
            #expect(!store.isSuppressed)
            #expect(QuitReminder.finish(quits: true, doNotRemindAgain: false, store: store))
            #expect(!store.isSuppressed)
        }
    }

    @Test("Shutdown, an update and a stop of all agents are never held up")
    func causes() throws {
        try withStore { store, _ in
            for cause in [QuitCause.system, .update, .afterStoppingAgents] {
                #expect(!QuitReminder.isNeeded(cause: cause, isPaired: true, store: store))
            }
            #expect(!QuitReminder.isNeeded(cause: .person, isPaired: false, store: store))
        }
    }
}

@Suite("Quit and Stop All Agents (JND-203)")
@MainActor
struct StopAllAgentsTests {
    private func store(
        server: String = "http://127.0.0.1:8765/",
        _ handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)
    ) async throws -> (DeskStore, MockHTTPTransport) {
        try await SetupFixture.store(pairedWith: server, handler)
    }

    private func outcome(status: Int, body: String) async throws -> StopAllAgentsOutcome {
        let (store, _) = try await store { _ in (Data(body.utf8), status) }
        do {
            return StopAllAgentsOutcome(try await store.api.stopAllAgents())
        } catch {
            return StopAllAgentsOutcome(error)
        }
    }

    @Test("The request carries the confirmation the server asks for")
    func request() async throws {
        let (store, transport) = try await store { _ in (Data(#"{"ok":true,"stopped":2,"forced":0,"protected":1,"skipped":3,"errors":[]}"#.utf8), 200) }
        _ = try await store.api.stopAllAgents()
        let sent = try #require(transport.recordedRequests.last)
        #expect(sent.httpMethod == "POST")
        #expect(sent.url?.path == "/api/system/stop-all-agents")
        let payload = try #require(sent.httpBody)
        let body = try JSONSerialization.jsonObject(with: payload) as? [String: Any]
        #expect(body?["confirmed"] as? Bool == true)
        #expect((body?["requestId"] as? String)?.isEmpty == false)
    }

    @Test("Only a clear yes counts as stopped")
    func answers() async throws {
        #expect(try await outcome(status: 200, body: #"{"ok":true,"stopped":2,"forced":1,"protected":1,"skipped":3,"errors":[]}"#) == .stopped)
        #expect(try await outcome(status: 200, body: #"{"ok":true,"stopped":0,"forced":0,"protected":0,"skipped":0,"errors":[]}"#) == .stopped)
        // The server sends these with an error status.
        #expect(try await outcome(status: 500, body: #"{"ok":false,"stopped":2,"forced":0,"protected":0,"skipped":0,"errors":[{"paneId":"p1","error":"busy"}]}"#) == .partlyStopped(stopped: 2, failed: 1))
        #expect(try await outcome(status: 503, body: #"{"ok":false,"stopped":0,"forced":0,"protected":0,"skipped":0,"errors":[],"error":"Herdr is offline."}"#) == .refused("Herdr is offline."))
        #expect(try await outcome(status: 400, body: #"{"ok":false,"error":"confirmed: true and a requestId are required"}"#) == .refused("confirmed: true and a requestId are required"))
        #expect(try await outcome(status: 503, body: #"{"error":"Desk Server is stopping"}"#) == .refused("Desk Server is stopping"))
        // A yes with an error status is no yes.
        #expect(try await outcome(status: 500, body: #"{"ok":true,"stopped":2,"errors":[]}"#) != .stopped)
        #expect(try await outcome(status: 404, body: #"{"ok":true,"stopped":0,"errors":[]}"#) == .serverTooOld)
        #expect(try await outcome(status: 200, body: "{}") == .unconfirmed)
        #expect(try await outcome(status: 200, body: "<html></html>") == .unconfirmed)
    }

    @Test("A server without the endpoint is named as too old, never as done", arguments: [404, 405, 501])
    func olderServer(status: Int) async throws {
        let outcome = try await outcome(status: status, body: #"{"error":"Not Found"}"#)
        #expect(outcome == .serverTooOld)
        #expect(QuitCopy.StopFailure(outcome)?.body.hasPrefix("No agent was stopped.") == true)
    }

    @Test("A lost answer leaves it open")
    func lostAnswer() async throws {
        let (store, _) = try await store { _ in throw DeskAPIError.network("The request timed out.") }
        do {
            _ = try await store.api.stopAllAgents()
            Issue.record("must throw")
        } catch {
            #expect(StopAllAgentsOutcome(error) == .unconfirmed)
        }
    }

    @Test("Without a connection nothing is sent")
    func notConnected() async throws {
        let (store, transport) = try await store { _ in (Data(), 200) }
        #expect(await store.stopAllAgents() == .notConnected)
        #expect(transport.recordedRequests.isEmpty)
    }

    @Test("Every outcome but stopped has something to say, and names the numbers and the reason")
    func copy() {
        #expect(QuitCopy.StopFailure(.stopped) == nil)
        for outcome in [StopAllAgentsOutcome.notConnected, .serverTooOld, .unconfirmed, .partlyStopped(stopped: 4, failed: 1), .refused("No.")] {
            let failure = QuitCopy.StopFailure(outcome)
            #expect(failure?.title.isEmpty == false && failure?.body.isEmpty == false)
        }
        #expect(QuitCopy.StopFailure(.partlyStopped(stopped: 4, failed: 1))?.body.contains("Stopped: 4. Did not stop: 1.") == true)
        #expect(QuitCopy.StopFailure(.refused("No."))?.body.hasSuffix("No.") == true)
        #expect(QuitCopy.Stop.body(hub: "office-mini").contains("office-mini"))
        #expect(QuitCopy.Stop.body(hub: nil).contains("this Mac"))
    }

    @Test("The hub has a short name, and this Mac has none")
    func hubName() async throws {
        for (server, name) in [("https://office-mini.example.ts.net/", "office-mini"), ("https://100.64.0.7/", "100.64.0.7"), ("http://127.0.0.1:8765/", nil)] {
            let (store, _) = try await store(server: server) { _ in throw DeskAPIError.network("offline") }
            await store.bootstrap()
            #expect(store.remoteHubName == name)
            await store.unpair()
            #expect(store.remoteHubName == nil)
        }
    }
}
