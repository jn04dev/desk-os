import Foundation
import Testing
@testable import DeskCore

/// The terminal sockets of a server that checks the proof of each one.
private final class GuardedSockets: DeskWebSocketFactory, @unchecked Sendable {
    private let lock = NSLock()
    private let server: RemoteShellServer
    private var made: [(socket: MockWebSocketTask, refusal: String?, request: URLRequest)] = []
    private var state = State.open
    enum State { case open, outOfReach, connecting }

    init(_ server: RemoteShellServer) { self.server = server }

    var count: Int { lock.withLock { made.count } }
    var last: MockWebSocketTask { lock.withLock { made.last!.socket } }
    /// Why each connection may not type, or nil.
    var refusals: [String?] { lock.withLock { made.map(\.refusal) } }
    var requests: [URLRequest] { lock.withLock { made.map(\.request) } }
    /// What becomes of new connections: they work, end at once, or say nothing.
    func set(_ state: State) { lock.withLock { self.state = state } }

    func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol {
        let socket = MockWebSocketTask(), refusal = server.refusal(of: request)
        lock.withLock {
            switch state {
            case .open: socket.pushIncoming(.text(#"{"type":"pong","at":1}"#))
            case .outOfReach: socket.close(code: 1006, reason: nil)
            case .connecting: break
            }
            made.append((socket, refusal, request))
        }
        return socket
    }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [TerminalStreamEvent] = []
    func add(_ event: TerminalStreamEvent) { lock.withLock { events.append(event) } }
    var unlocked: [Bool] { lock.withLock { events.compactMap { if case .unlocked(let isUnlocked) = $0 { isUnlocked } else { nil } } } }
    var connected: Int { lock.withLock { events.filter { if case .connected = $0 { true } else { false } }.count } }
    var disconnected: Int { lock.withLock { events.filter { if case .disconnected = $0 { true } else { false } }.count } }
}

@Suite("The check on the connection of a terminal (JND-218)")
struct TerminalUnlockTests {
    private struct Bench {
        let server = RemoteShellServer(), keys = InMemoryHardwareKeyStore(), log = EventLog()
        let sockets: GuardedSockets
        let auth: DeskAuthManager
        let client: TerminalStreamClient

        init(replyTimeout: Duration = .seconds(5)) async throws {
            sockets = GuardedSockets(server)
            auth = try await server.pairedAuth(keys: keys)
            let api = DeskAPIClient(auth: auth, transport: server)
            client = TerminalStreamClient(api: api, wsFactory: sockets, replyTimeout: replyTimeout)
            await client.connect(paneId: "w1:p1") { [log] in log.add($0) }
            let log = log
            #expect(await pollUntil { log.connected == 1 })
        }
    }

    @Test("The proof goes on the next connection, once, with a new session, and the switch is not reported as a loss")
    func unlock() async throws {
        let bench = try await Bench()
        #expect(bench.sockets.refusals == ["biometric_required"], "watching needs no proof")
        try await bench.client.unlockInput()
        #expect(bench.sockets.refusals == ["biometric_required", nil])
        #expect(bench.log.unlocked == [true] && bench.log.disconnected == 0)
        #expect(bench.keys.biometricPromptCount == 1 && bench.keys.lastBiometricPrompt == RemoteShellCopy.askType)
        // The connection lasts as long as its session, so that one has to be new.
        let tokens = bench.sockets.requests.map { $0.value(forHTTPHeaderField: "Authorization") }
        #expect(tokens[0] != tokens[1] && tokens[1]?.hasPrefix("Bearer session-") == true)

        bench.sockets.last.close(code: 1006, reason: nil)
        #expect(await pollUntil { bench.log.connected == 3 })
        #expect(bench.sockets.refusals.last == .some("biometric_required"), "a used proof is not sent again")
        #expect(bench.log.unlocked == [true, false])
        await bench.client.disconnect()
    }

    @Test("A check that was closed leaves the connection as it is, and typing and a second try still work")
    func cancelled() async throws {
        let bench = try await Bench()
        bench.keys.failBiometryWith = .userCancelled
        await #expect(throws: HardwareKeyError.userCancelled) { try await bench.client.unlockInput() }
        #expect(bench.sockets.count == 1 && bench.log.unlocked.isEmpty)
        // The real key store ends the session of a closed check.
        bench.keys.invalidateBiometricSession()
        bench.keys.failBiometryWith = nil
        try await bench.client.unlockInput()
        #expect(bench.log.unlocked == [true])
        try await bench.client.sendInput(text: "ls")
        #expect(bench.sockets.last.sentTexts.contains { $0.contains(#""text":"ls""#) })
        await bench.client.disconnect()
    }

    @Test("Nobody waits for ever: not when the server is out of reach, and not when the view goes")
    func ends() async throws {
        let bench = try await Bench()
        bench.sockets.set(.outOfReach)
        await #expect(throws: (any Error).self) { try await bench.client.unlockInput() }
        #expect(bench.log.unlocked.allSatisfy { !$0 })
        await bench.client.disconnect()
        await #expect(throws: CancellationError.self) { try await bench.client.unlockInput() }
        await #expect(throws: CancellationError.self) { try await bench.client.sendInput(text: "ls") }
    }

    @Test("The next piece waits for the answer to this one")
    func replies() async throws {
        let bench = try await Bench()
        let answers = [
            (#"{"type":"input_result","paneId":"w1:p1","ok":true}"#, TerminalInputReply.accepted),
            (#"{"type":"input_result","paneId":"w1:p1","ok":false,"error":"no"}"#, .refused("no")),
        ]
        for (count, (json, reply)) in answers.enumerated() {
            async let delivered = bench.client.deliver(text: "ls", keys: [.enter])
            #expect(await pollUntil { bench.sockets.last.sentTexts.filter { $0.contains(#""type":"input""#) }.count == count + 1 })
            bench.sockets.last.pushIncoming(.text(json))
            #expect(try await delivered == reply)
        }
        async let lost = bench.client.deliver(text: "ls", keys: [])
        #expect(await pollUntil { bench.sockets.last.sentTexts.filter { $0.contains(#""type":"input""#) }.count == 3 })
        bench.sockets.last.close(code: 1006, reason: nil)
        #expect(try await lost == .unanswered)
        await bench.client.disconnect()
    }

    @Test("An unlock after the stream has ended for good says so instead of waiting for a connection")
    func afterTheEnd() async throws {
        let bench = try await Bench()
        try await bench.auth.savePairing(serverURL: URL(string: "https://other.example.ts.net/")!, bearerToken: "other", localUnlockSecret: nil, device: nil)
        bench.sockets.last.close(code: 1006, reason: nil)
        #expect(await pollUntil { bench.log.disconnected == 2 }) // the drop, and "Pairing changed."
        await #expect(throws: URLError.self) { try await bench.client.unlockInput() }
        #expect(bench.keys.biometricPromptCount == 0)
        await bench.client.disconnect()
    }

    @Test("A second unlock takes over from one that is still connecting, and does not end with it")
    func secondUnlock() async throws {
        let bench = try await Bench()
        bench.sockets.set(.connecting)
        let first = Task { try await bench.client.unlockInput() }
        #expect(await pollUntil { bench.sockets.count == 2 })
        bench.sockets.set(.open)
        try await bench.client.unlockInput()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(bench.sockets.refusals == ["biometric_required", nil, nil])
        #expect(bench.log.unlocked.last == true)
        await bench.client.disconnect()
    }

    @Test("An answer that nobody waits for is not taken for that of the next piece")
    func lateReply() async throws {
        let bench = try await Bench(replyTimeout: .seconds(30))
        try await bench.client.sendInput(text: "one")
        async let second = bench.client.deliver(text: "two", keys: [])
        #expect(await pollUntil { bench.sockets.last.sentTexts.contains { $0.contains(#""text":"two""#) } })
        bench.sockets.last.pushIncoming(.text(#"{"type":"input_result","paneId":"w1:p1","ok":false,"error":"one"}"#))
        bench.sockets.last.pushIncoming(.text(#"{"type":"input_result","paneId":"w1:p1","ok":true}"#))
        #expect(try await second == .accepted)
        await bench.client.disconnect()
    }

    @Test("A server that never answers does not block the keyboard")
    func noReply() async throws {
        let bench = try await Bench(replyTimeout: .milliseconds(30))
        #expect(try await bench.client.deliver(text: "ls", keys: []) == .unanswered)
        await bench.client.disconnect()
    }
}
