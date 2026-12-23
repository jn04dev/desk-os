import Foundation
import Testing
@testable import DeskCore

/// Answering a permission prompt hides its card at once, and brings it back unless it was really answered.
@Suite("AnsweredPrompts", .timeLimit(.minutes(1)))
@MainActor
struct AnsweredPromptTests {
    /// Holds permission answers until the test releases them, and serves whatever snapshot is set.
    private final class HeldAnswerTransport: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var snapshot = Data()
        private var answers: [CheckedContinuation<String?, Never>] = []
        private var answeredIds: [String] = []
        private var holding = true

        func setSnapshot(_ permissions: [PermissionPrompt]) throws {
            let data = try JSONEncoder().encode(AnsweredPromptTests.makeSnapshot(permissions))
            lock.withLock { snapshot = data }
        }

        var requests: [String] { lock.withLock { answeredIds } }

        /// Answers further requests at once, so that one the test does not expect fails it instead of hanging.
        func stopHolding() { lock.withLock { holding = false } }

        /// `nil` fails the request as a lost connection would.
        func release(_ body: String?) {
            let next = lock.withLock { answers.isEmpty ? nil : answers.removeFirst() }
            next?.resume(returning: body)
        }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            var body = lock.withLock { snapshot }
            let path = request.url?.path ?? ""
            if path.hasPrefix("/api/permissions/") {
                let reply = await withCheckedContinuation { continuation in
                    let held = lock.withLock {
                        answeredIds.append(request.url!.pathComponents[3])
                        if holding { answers.append(continuation) }
                        return holding
                    }
                    if !held { continuation.resume(returning: AnsweredPromptTests.delivered) }
                }
                guard let reply else { throw URLError(.networkConnectionLost) }
                body = Data(reply.utf8)
            } else if path != "/api/snapshot" {
                body = Data(#"{"ok":true}"#.utf8)
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (body, response)
        }
    }

    private nonisolated static func makePrompt(_ number: Int, text: String = "Allow Bash: npm test?") -> PermissionPrompt {
        PermissionPrompt(
            id: "perm-w\(number):p1",
            spaceKey: "space-\(number)",
            spaceLabel: "SPACE \(number)",
            paneId: "w\(number):p1",
            agent: .claude,
            promptText: text,
            kind: .approval,
            detectedAt: 1_795_900_000_000,
            local: false,
            options: [PromptOption(key: "1", label: "Allow once", selected: true)]
        )
    }

    private nonisolated static func makeSnapshot(_ permissions: [PermissionPrompt]) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1_795_900_000_000,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [],
            decisions: [],
            permissions: permissions,
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
    }

    private func makeStore(
        showing permissions: [PermissionPrompt],
        hideInterval: TimeInterval = 30
    ) async throws -> (DeskStore, HeldAnswerTransport) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = HeldAnswerTransport()
        try transport.setSnapshot(permissions)
        let suite = "desk.tests.answered.\(UUID().uuidString)"
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: suite)!,
            answeredPromptHideInterval: hideInterval
        )
        await store.bootstrap()
        #expect(shown(store) == permissions.map(\.id))
        return (store, transport)
    }

    /// The prompts every surface shows; they must always agree.
    private func shown(_ store: DeskStore, sourceLocation: SourceLocation = #_sourceLocation) -> [String] {
        let ids = store.visiblePermissions.map(\.id)
        #expect(store.chrome.agenda.permissions.map(\.id) == ids, sourceLocation: sourceLocation)
        #expect(store.chrome.queue.visiblePermissionCount == ids.count, sourceLocation: sourceLocation)
        #expect(store.chrome.crossSpaceBlockers.items.compactMap(\.prompt?.id) == ids, sourceLocation: sourceLocation)
        #expect(store.crossSpaceBlockers == store.chrome.crossSpaceBlockers, sourceLocation: sourceLocation)
        return ids
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0 ..< 400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Taps an answer and returns once its request is with the server.
    private func tap(_ transport: HeldAnswerTransport, _ answer: @escaping @MainActor () async -> Bool) async -> Task<Bool, Never> {
        let before = transport.requests.count
        let task = Task { await answer() }
        await waitUntil { transport.requests.count > before }
        return task
    }

    private nonisolated static let delivered = #"{"delivered":true,"paneId":"w1:p1"}"#

    @Test("The card goes away on tap, before the server replies, and stays away once the prompt is gone")
    func hidesOnTap() async throws {
        let first = Self.makePrompt(1)
        let second = Self.makePrompt(2)
        let (store, transport) = try await makeStore(showing: [first, second])

        let answer = await tap(transport) { await store.respondToPermissionOption(first, option: first.resolvedOptions[0]) }
        #expect(shown(store) == [second.id])

        // A snapshot taken before the answer landed must not flash the card back.
        await store.refreshNow()
        #expect(shown(store) == [second.id])

        try transport.setSnapshot([second])
        transport.release(Self.delivered)
        #expect(await answer.value)
        await store.refreshNow()
        #expect(shown(store) == [second.id])
        await store.snapshotStream.stop()
    }

    @Test("The card comes back when the answer failed, was refused or left the prompt blocked", arguments: [
        nil,
        #"{"delivered":false,"paneId":"w1:p1","error":"prompt changed"}"#,
        #"{"delivered":true,"paneId":"w1:p1","stillBlocked":true}"#,
    ])
    func returnsOnFailure(reply: String?) async throws {
        let prompt = Self.makePrompt(1)
        let (store, transport) = try await makeStore(showing: [prompt])

        let answer = await tap(transport) { await store.respondToPermission(prompt, responseText: "allow_once") }
        #expect(shown(store).isEmpty)
        transport.release(reply)
        #expect(await answer.value == false)
        #expect(shown(store) == [prompt.id])
        #expect(store.toast?.isError == true)
        await store.snapshotStream.stop()
    }

    @Test("The card comes back when the server says delivered but keeps reporting the prompt")
    func returnsWhenPromptIsStillThere() async throws {
        let prompt = Self.makePrompt(1)
        let (store, transport) = try await makeStore(showing: [prompt], hideInterval: 0.3)

        let answer = await tap(transport) { await store.respondToPermission(prompt, responseText: "deny") }
        transport.release(Self.delivered)
        #expect(await answer.value)
        #expect(shown(store).isEmpty)
        await waitUntil { !store.visiblePermissions.isEmpty }
        #expect(shown(store) == [prompt.id])
        await store.snapshotStream.stop()
    }

    @Test("A new prompt in the same pane is shown even when an older server reuses the id")
    func nextPromptWithSameIdIsShown() async throws {
        let prompt = Self.makePrompt(1)
        let next = Self.makePrompt(1, text: "Allow Bash: git push?")
        let (store, transport) = try await makeStore(showing: [prompt])

        let answer = await tap(transport) { await store.respondToPermission(prompt, responseText: "allow_once") }
        try transport.setSnapshot([next])
        await store.refreshNow()
        #expect(store.visiblePermissions == [next])
        transport.release(Self.delivered)
        #expect(await answer.value)
        #expect(store.visiblePermissions == [next])
        #expect(shown(store) == [next.id])
        await store.snapshotStream.stop()
    }

    @Test("A typed reply keeps its card until it is sent, so a failure cannot lose the text")
    func typedReplyStaysUntilSent() async throws {
        let prompt = Self.makePrompt(1)
        let (store, transport) = try await makeStore(showing: [prompt])

        let answer = await tap(transport) { await store.respondToPermission(prompt, responseText: "use pnpm instead") }
        #expect(shown(store) == [prompt.id])
        transport.release(Self.delivered)
        #expect(await answer.value)
        #expect(shown(store).isEmpty)
        await store.snapshotStream.stop()
    }

    @Test("The second half of a double tap never answers the card that moved up")
    func doubleTapDoesNotAnswerTheNextCard() async throws {
        let first = Self.makePrompt(1)
        let second = Self.makePrompt(2)
        let (store, transport) = try await makeStore(showing: [first, second])

        let answer = await tap(transport) { await store.respondToPermission(first, responseText: "allow_once") }
        transport.stopHolding()
        #expect(await store.respondToPermission(second, responseText: "allow_once") == false)
        #expect(await store.respondToPermissionOption(second, option: second.resolvedOptions[0]) == false)
        #expect(transport.requests == [first.id])
        #expect(shown(store) == [second.id])

        try await Task.sleep(for: AnsweredPrompts.doubleTapInterval)
        #expect(await store.respondToPermission(second, responseText: "allow_once"))
        #expect(transport.requests == [first.id, second.id])
        #expect(shown(store).isEmpty)
        transport.release(Self.delivered)
        #expect(await answer.value)
        await store.snapshotStream.stop()
    }
}
