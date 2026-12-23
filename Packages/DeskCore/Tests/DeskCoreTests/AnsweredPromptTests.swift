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

    private nonisolated static func makePrompt(_ number: Int, text: String = "Allow Bash: npm test?", local: Bool = false) -> PermissionPrompt {
        PermissionPrompt(
            id: "perm-w\(number):p1",
            spaceKey: "space-\(number)",
            spaceLabel: "SPACE \(number)",
            paneId: "w\(number):p1",
            agent: .claude,
            promptText: text,
            kind: .approval,
            detectedAt: 1_795_900_000_000,
            local: local,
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
            telemetry: .empty,
            security: SnapshotSecurityPolicy(localLockMode: .timeout15m, requireBiometricStepUp: false)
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

    private func waitUntil(attempts: Int = 400, _ condition: () -> Bool) async {
        for _ in 0 ..< attempts where !condition() {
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

    // MARK: Locks, unpairing and reused ids

    @Test("A lock or an unpair forgets every answered prompt, and answers sent before it change nothing after", arguments: ["lock", "unpair"])
    func lockAndUnpairForgetAnswers(path: String) async throws {
        let open = Self.makePrompt(1)
        let secret = Self.makePrompt(2, text: "Allow Bash: cat notes.txt?", local: true)
        let (store, transport) = try await makeStore(showing: [open, secret])
        let typed = await tap(transport) { await store.respondToPermission(open, responseText: "use pnpm") }
        let tapped = await tap(transport) { await store.respondToPermission(secret, responseText: "allow_once") }
        #expect(shown(store) == [open.id])
        #expect(store.answeredPromptsState == (hidden: 1, timers: 1, hasRecentTap: true))

        if path == "lock" {
            await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        } else {
            await store.unpair()
        }
        #expect(store.answeredPromptsState == (hidden: 0, timers: 0, hasRecentTap: false))
        if path == "unpair" { store.setPairedForTesting(true) }
        store.handleSnapshotEvent(.snapshot(Self.makeSnapshot([open, secret])))
        #expect(shown(store) == [open.id, secret.id])

        // The typed reply would hide its card now, the tap would bring its card back.
        transport.release(Self.delivered)
        transport.release(nil)
        _ = await typed.value
        #expect(await tapped.value == false)
        #expect(shown(store) == [open.id, secret.id])
        #expect(store.answeredPromptsState == (hidden: 0, timers: 0, hasRecentTap: false))
        await store.snapshotStream.stop()
    }

    @Test("With a reused id, the outcome of the first answer never touches the second one", arguments: [nil, delivered])
    func reusedIdKeepsAnswersApart(firstReply: String?) async throws {
        let first = Self.makePrompt(1)
        let second = Self.makePrompt(1, text: "Allow Bash: npm publish?")
        let (store, transport) = try await makeStore(showing: [first], hideInterval: 2)
        let firstAnswer = await tap(transport) { await store.respondToPermission(first, responseText: "allow_once") }
        try transport.setSnapshot([second])
        await store.refreshNow()
        try await Task.sleep(for: AnsweredPrompts.doubleTapInterval)

        let secondAnswer = await tap(transport) { await store.respondToPermission(second, responseText: "allow_once") }
        #expect(shown(store).isEmpty)
        transport.release(firstReply)
        #expect(await firstAnswer.value == (firstReply != nil))
        #expect(shown(store).isEmpty)
        #expect(store.answeredPromptsState == (hidden: 1, timers: 1, hasRecentTap: true))

        // The second card's own timer still runs.
        await waitUntil(attempts: 1000) { !store.visiblePermissions.isEmpty }
        #expect(store.visiblePermissions == [second])
        transport.release(Self.delivered)
        #expect(await secondAnswer.value)
        await store.snapshotStream.stop()
    }

    @Test("A failure that comes in late does not bring back a card that was answered again")
    func lateFailureOfAnEarlierAnswer() async throws {
        let prompt = Self.makePrompt(1)
        let (store, transport) = try await makeStore(showing: [prompt])
        let first = await tap(transport) { await store.respondToPermission(prompt, responseText: "allow_once") }
        let second = await tap(transport) { await store.respondToPermission(prompt, responseText: "allow_once") }
        transport.release(nil)
        #expect(await first.value == false)
        #expect(shown(store).isEmpty)
        transport.release(Self.delivered)
        #expect(await second.value)
        #expect(shown(store).isEmpty)
        await store.snapshotStream.stop()
    }

    @Test("The second half of a double tap never answers a new prompt that took over the id")
    func doubleTapWithReusedId() async throws {
        let first = Self.makePrompt(1)
        let second = Self.makePrompt(1, text: "Allow Bash: npm publish?")
        let (store, transport) = try await makeStore(showing: [first])
        let answer = await tap(transport) { await store.respondToPermission(first, responseText: "allow_once") }
        transport.stopHolding()
        store.handleSnapshotEvent(.snapshot(Self.makeSnapshot([second])))
        #expect(await store.respondToPermission(second, responseText: "allow_once") == false)
        #expect(await store.respondToPermissionOption(second, option: second.resolvedOptions[0]) == false)
        #expect(transport.requests == [first.id])
        #expect(store.visiblePermissions == [second])

        try await Task.sleep(for: AnsweredPrompts.doubleTapInterval)
        #expect(await store.respondToPermission(second, responseText: "allow_once"))
        #expect(transport.requests == [first.id, second.id])
        transport.release(Self.delivered)
        #expect(await answer.value)
        await store.snapshotStream.stop()
    }

    @Test("The reply does not extend the time a tapped card stays hidden")
    func replyKeepsTheDeadline() async throws {
        let prompt = Self.makePrompt(1)
        let (store, transport) = try await makeStore(showing: [prompt], hideInterval: 2)
        let tappedAt = ContinuousClock.now
        let answer = await tap(transport) { await store.respondToPermission(prompt, responseText: "allow_once") }
        try await Task.sleep(for: .milliseconds(1500))
        transport.release(Self.delivered)
        #expect(await answer.value)
        #expect(shown(store).isEmpty)
        await waitUntil(attempts: 1000) { !store.visiblePermissions.isEmpty }
        #expect(shown(store) == [prompt.id])
        #expect(tappedAt.duration(to: .now) < .milliseconds(3200))
        await store.snapshotStream.stop()
    }
}
