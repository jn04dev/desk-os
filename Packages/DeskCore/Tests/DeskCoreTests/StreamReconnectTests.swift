import Foundation
import Testing
@testable import DeskCore

@Suite("Live stream reconnect: first retry, backoff, wake and failed token requests")
struct StreamReconnectTests {
    // MARK: Backoff

    @Test("A dropped connection retries at once, repeated failures double up to the cap")
    func backoffSchedule() {
        var backoff = ReconnectBackoff(base: 1, factor: 2, cap: 15)
        #expect(backoff.delayAfterDrop(connectedSeconds: 60) <= ReconnectBackoff.dropJitterSeconds)
        for step in [1.0, 2, 4, 8, 15, 15] {
            let delay = backoff.delayAfterFailure()
            #expect(delay <= step && delay >= step * 0.8)
        }
        backoff.reset()
        #expect(backoff.delayAfterFailure() <= 1)
    }

    @Test("A server that accepts and drops at once is tried no more than once per base interval")
    func backoffSpacesShortConnections() {
        var backoff = ReconnectBackoff(base: 1, factor: 2, cap: 15)
        for lifetime in stride(from: 0.0, through: 1.0, by: 0.1) {
            #expect(lifetime + backoff.delayAfterDrop(connectedSeconds: lifetime) >= 0.999)
        }
    }

    @Test("Only failures that say nothing about access are retried")
    func retryableErrors() {
        let retried: [any Error] = [
            URLError(.networkConnectionLost), DeskAPIError.network("offline"), DeskAPIError.invalidResponse,
            DeskAPIError.rateLimited("slow down"), DeskAPIError.httpError(status: 502, message: "bad gateway"),
        ]
        let final: [any Error] = [
            DeskAPIError.notPaired, DeskAPIError.unauthorized("revoked"), DeskAPIError.forbidden("no"),
            DeskAPIError.httpError(status: 404, message: "gone"), HardwareKeyError.keyNotFound(.device), CancellationError(),
        ]
        #expect(retried.allSatisfy(ReconnectBackoff.isRetryable))
        #expect(!final.contains(where: ReconnectBackoff.isRetryable))
    }

    // MARK: Snapshot stream

    @Test("After a working connection drops, the next attempt starts at once")
    func dropReconnectsAtOnce() async throws {
        let network = ScriptedNetwork()
        let stream = try await Self.makeSnapshotStream(network: network)
        await stream.start(activeSpaceKey: "alpha") { _ in }
        try await network.waitForSockets(1)
        // Longer than the base interval, so this counts as a connection that worked.
        try await Task.sleep(for: .milliseconds(1100))

        let droppedAt = ContinuousClock.now
        network.dropNewest()
        try await network.waitForSockets(2)
        #expect(droppedAt.duration(to: .now) < .milliseconds(700))
        await stream.stop()
    }

    @Test("retryNow ends a retry wait and leaves a live connection alone")
    func retryNowEndsWait() async throws {
        let network = ScriptedNetwork()
        network.isUp = false
        let stream = try await Self.makeSnapshotStream(network: network)
        await stream.start(activeSpaceKey: "alpha") { _ in }
        // Attempts at about 0, 1 and 3 s; the wait after the third one is at least 3.2 s.
        try await network.waitForSockets(3)
        try await Task.sleep(for: .milliseconds(100))
        network.isUp = true

        let wokenAt = ContinuousClock.now
        await stream.retryNow()
        try await network.waitForSockets(4)
        #expect(wokenAt.duration(to: .now) < .milliseconds(1500))

        try await Task.sleep(for: .milliseconds(100))
        await stream.retryNow()
        try await Task.sleep(for: .milliseconds(300))
        #expect(network.socketCount == 4)
        await stream.stop()
    }

    @Test("wake keeps a connection that answers and replaces one that stays silent")
    func wakeReplacesSilentConnection() async throws {
        let network = ScriptedNetwork()
        let stream = try await Self.makeSnapshotStream(network: network)
        await stream.start(activeSpaceKey: "alpha") { _ in }
        try await network.waitForSockets(1)
        try await Task.sleep(for: .milliseconds(100))

        await stream.wake()
        try await Task.sleep(for: .milliseconds(3500))
        #expect(network.socketCount == 1)

        network.newest?.isSilent = true
        await stream.wake()
        try await network.waitForSockets(2)
        await stream.stop()
    }

    @Test("One failed token request is retried; a refused one ends the stream")
    func failedTokenRequest() async throws {
        let network = ScriptedNetwork()
        let transport = TokenTransport(failure: .networkLost)
        let events = EventLog()
        let stream = try await Self.makeSnapshotStream(network: network, transport: transport, hasDeviceKey: true)
        await stream.start(activeSpaceKey: "alpha") { events.append($0) }
        try await network.waitForSockets(1)
        #expect(events.all.contains { if case .disconnected = $0 { true } else { false } })
        await stream.stop()

        let refusedNetwork = ScriptedNetwork()
        let refused = try await Self.makeSnapshotStream(
            network: refusedNetwork, transport: TokenTransport(failure: .refused), hasDeviceKey: true
        )
        await refused.start(activeSpaceKey: "alpha") { _ in }
        try await Task.sleep(for: .milliseconds(1500))
        #expect(refusedNetwork.socketCount == 0)
        await refused.stop()
    }

    // MARK: Terminal stream

    @Test("The terminal stream survives one failed token request and reconnects at once after a drop")
    func terminalStream() async throws {
        let network = ScriptedNetwork()
        let api = try await Self.makeAPI(transport: TokenTransport(failure: .networkLost), hasDeviceKey: true)
        let terminal = TerminalStreamClient(api: api, wsFactory: network)
        await terminal.connect(paneId: "w1:p1") { _ in }
        try await network.waitForSockets(1)
        try await Task.sleep(for: .milliseconds(900))

        let droppedAt = ContinuousClock.now
        network.dropNewest()
        try await network.waitForSockets(2)
        #expect(droppedAt.duration(to: .now) < .milliseconds(600))
        await terminal.disconnect()
    }

    // MARK: Expired session (close code 4408)

    @Test("An expired session reconnects the snapshot stream at once, with a new token and without a word")
    func snapshotStreamRenewsItsSession() async throws {
        let network = ScriptedNetwork()
        let events = EventLog()
        let stream = try await Self.makeSnapshotStream(network: network, hasDeviceKey: true)
        await stream.start(activeSpaceKey: "alpha") { events.append($0) }
        try await network.waitForSockets(1)
        try await Task.sleep(for: .milliseconds(100))

        let closedAt = ContinuousClock.now
        network.closeNewest(code: 4408)
        try await network.waitForSockets(2)
        #expect(closedAt.duration(to: .now) < .milliseconds(1000))
        #expect(network.bearers == ["Bearer sess-reconnect-000001", "Bearer sess-reconnect-000002"])
        #expect(!events.all.contains { event in
            switch event {
            case .disconnected, .deviceRevoked: true
            default: false
            }
        })

        // An ordinary drop keeps the token.
        try await Task.sleep(for: .milliseconds(100))
        network.dropNewest()
        try await network.waitForSockets(3)
        #expect(network.bearers.last == "Bearer sess-reconnect-000002")
        await stream.stop()
    }

    @Test("An expired session reconnects the terminal at once, with a new token and without a word")
    func terminalStreamRenewsItsSession() async throws {
        let network = ScriptedNetwork()
        let api = try await Self.makeAPI(transport: TokenTransport(failure: nil), hasDeviceKey: true)
        let terminal = TerminalStreamClient(api: api, wsFactory: network)
        let disconnects = Counter()
        await terminal.connect(paneId: "w1:p1") { if case .disconnected = $0 { disconnects.add() } }
        try await network.waitForSockets(1)
        try await Task.sleep(for: .milliseconds(100))

        let closedAt = ContinuousClock.now
        network.closeNewest(code: 4408)
        try await network.waitForSockets(2)
        #expect(closedAt.duration(to: .now) < .milliseconds(1000))
        #expect(network.bearers == ["Bearer sess-reconnect-000001", "Bearer sess-reconnect-000002"])
        #expect(disconnects.value == 0)
        await terminal.disconnect()
    }

    @Test("If getting the new token fails, the next attempt gets one, instead of using the expired one")
    func renewalSurvivesAFailedRequest() async throws {
        let network = ScriptedNetwork()
        let transport = TokenTransport(failure: nil)
        let stream = try await Self.makeSnapshotStream(network: network, transport: transport, hasDeviceKey: true)
        await stream.start(activeSpaceKey: "alpha") { _ in }
        try await network.waitForSockets(1)
        try await Task.sleep(for: .milliseconds(100))
        transport.failNextRequest()
        network.closeNewest(code: 4408)
        try await network.waitForSockets(2)
        #expect(network.bearers == ["Bearer sess-reconnect-000001", "Bearer sess-reconnect-000002"])
        await stream.stop()
    }

    @Test("A server that ends every session at once is not asked for a new one in a tight loop")
    func renewalBacksOff() async throws {
        let network = ScriptedNetwork()
        network.closesAtOnceWith = 4408
        let stream = try await Self.makeSnapshotStream(network: network, hasDeviceKey: true)
        await stream.start(activeSpaceKey: "alpha") { _ in }
        try await network.waitForSockets(3)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(network.socketCount <= 5)
        await stream.stop()
    }

    @MainActor
    @Test("An expired session keeps the pairing; a revoked device loses it")
    func onlyRevocationUnpairs() async throws {
        let network = ScriptedNetwork()
        let store = DeskStore(
            auth: try await Self.makeAuth(hasDeviceKey: true),
            transport: TokenTransport(failure: nil),
            wsFactory: network,
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "stream-renewal-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.05
        )
        await store.bootstrap()
        try await network.waitForSockets(1)
        network.closeNewest(code: 4408)
        try await network.waitForSockets(2)
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.isPaired)

        network.closeNewest(code: 4401)
        #expect(await pollUntil { !store.isPaired })
        await store.snapshotStream.stop()
    }

    @MainActor
    @Test("A call starts with a new session token, and says so when its session expires")
    func voiceSession() async throws {
        for (code, message) in [
            (4408, "Live Voice session expired. Start Live Voice again to reconnect."),
            (1006, "Live Voice disconnected: The connection ended. Start Live Voice again to continue."),
        ] {
            let network = ScriptedNetwork()
            let api = try await Self.makeAPI(transport: TokenTransport(failure: nil), hasDeviceKey: true)
            let voice = VoiceSessionController(api: api, wsFactory: network, audioEngine: MockAudioDuplexEngine())
            // The request for the voice ticket already gets the first token.
            await voice.start(space: nil)
            #expect(voice.isOpen)
            #expect(network.bearers == ["Bearer sess-reconnect-000002"])

            network.closeNewest(code: code)
            #expect(await pollUntil { !voice.isOpen })
            #expect(voice.errorMessage == message)
            #expect(await api.auth.isPaired())
        }
    }

    // MARK: Store

    @MainActor
    @Test("Coming back on screen and a successful refresh both end the retry wait")
    func storeEndsRetryWait() async throws {
        for trigger in ["visible", "refresh"] {
            let network = ScriptedNetwork()
            network.isUp = false
            let auth = try await Self.makeAuth(hasDeviceKey: false)
            let store = DeskStore(
                auth: auth,
                transport: TokenTransport(failure: nil),
                wsFactory: network,
                audioEngine: MockAudioDuplexEngine(),
                defaults: UserDefaults(suiteName: "stream-reconnect-\(UUID().uuidString)")!
            )
            store.setAppPresentation(.hidden)
            await store.bootstrap()
            try await network.waitForSockets(3)
            try await Task.sleep(for: .milliseconds(100))
            network.isUp = true

            let triggeredAt = ContinuousClock.now
            if trigger == "visible" {
                store.setAppPresentation(.visible)
            } else {
                await store.refreshNow()
            }
            try await network.waitForSockets(4)
            #expect(triggeredAt.duration(to: .now) < .milliseconds(1500), "\(trigger)")
            await store.snapshotStream.stop()
        }
    }

    // MARK: Helpers

    private static func makeAuth(hasDeviceKey: Bool) async throws -> DeskAuthManager {
        let keys = InMemoryHardwareKeyStore()
        if hasDeviceKey { _ = try keys.generateFreshKeyBundle() }
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: keys)
        let device = try JSONDecoder().decode(PairedDeviceSummary.self, from: Data(#"""
        {"id":"dev1","label":"Phone","pairedAt":1,"lastUsedAt":1,"expiresAt":99999999999999,"hasDeviceKey":\#(hasDeviceKey)}
        """#.utf8))
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-reconnect-0123456789",
            localUnlockSecret: nil,
            device: device
        )
        return auth
    }

    private static func makeAPI(transport: any HTTPTransport, hasDeviceKey: Bool) async throws -> DeskAPIClient {
        DeskAPIClient(auth: try await makeAuth(hasDeviceKey: hasDeviceKey), transport: transport)
    }

    private static func makeSnapshotStream(
        network: ScriptedNetwork,
        transport: any HTTPTransport = TokenTransport(failure: nil),
        hasDeviceKey: Bool = false
    ) async throws -> SnapshotStreamClient {
        SnapshotStreamClient(api: try await makeAPI(transport: transport, hasDeviceKey: hasDeviceKey), wsFactory: network)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SnapshotStreamEvent] = []
    func append(_ event: SnapshotStreamEvent) { lock.withLock { events.append(event) } }
    var all: [SnapshotStreamEvent] { lock.withLock { events } }
}

/// Hands out a new socket per attempt. While up, a socket greets with one message and answers pings.
private final class ScriptedNetwork: DeskWebSocketFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var sockets: [ScriptedSocket] = []
    private var up = true
    private var recordedBearers: [String?] = []
    private var immediateCloseCode: Int?

    /// The `Authorization` header of each attempt.
    var bearers: [String?] { lock.withLock { recordedBearers } }
    /// If set, every socket is closed with this code as soon as it has connected.
    var closesAtOnceWith: Int? {
        get { lock.withLock { immediateCloseCode } }
        set { lock.withLock { immediateCloseCode = newValue } }
    }
    var isUp: Bool {
        get { lock.withLock { up } }
        set { lock.withLock { up = newValue } }
    }
    var socketCount: Int { lock.withLock { sockets.count } }
    var newest: ScriptedSocket? { lock.withLock { sockets.last } }

    func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol {
        let socket = ScriptedSocket(connects: isUp, closesAtOnceWith: closesAtOnceWith)
        lock.withLock {
            sockets.append(socket)
            recordedBearers.append(request.value(forHTTPHeaderField: "Authorization"))
        }
        return socket
    }

    func dropNewest() { closeNewest(code: 1006) }
    func closeNewest(code: Int) { newest?.close(code: code, reason: nil) }

    struct TimedOut: Error {}

    func waitForSockets(_ count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while socketCount < count {
            guard ContinuousClock.now < deadline else { throw TimedOut() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private final class ScriptedSocket: DeskWebSocketTaskProtocol, @unchecked Sendable {
    private let task = MockWebSocketTask()
    private let connects: Bool
    private let immediateCloseCode: Int?
    private let lock = NSLock()
    private var silent = false

    init(connects: Bool, closesAtOnceWith code: Int?) {
        self.connects = connects
        immediateCloseCode = code
    }

    var isSilent: Bool {
        get { lock.withLock { silent } }
        set { lock.withLock { silent = newValue } }
    }
    var closeCodeValue: Int { task.closeCodeValue }

    func resume() {
        if connects {
            task.pushIncoming(.text(#"{"type":"pong","at":1}"#))
            if let immediateCloseCode { task.close(code: immediateCloseCode, reason: nil) }
        } else {
            task.close(code: 1006, reason: nil)
        }
    }

    func sendText(_ text: String) async throws {
        if text.contains("ping"), !isSilent { task.pushIncoming(.text(#"{"type":"pong","at":2}"#)) }
    }

    func sendData(_ data: Data) async throws {}
    func receive() async throws -> WebSocketIncomingMessage { try await task.receive() }
    func close(code: Int, reason: String?) { task.close(code: code, reason: reason) }
}

/// Answers the device session handshake, with a new token each time, and the snapshot and voice requests;
/// can fail one request.
private final class TokenTransport: HTTPTransport, @unchecked Sendable {
    enum Failure { case networkLost, refused }

    private let lock = NSLock()
    private var failure: Failure?
    private var tokenCount = 0

    init(failure: Failure?) { self.failure = failure }

    func failNextRequest() { lock.withLock { failure = .networkLost } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let failure = lock.withLock { () -> Failure? in
            defer { if self.failure == .networkLost { self.failure = nil } }
            return self.failure
        }
        let path = request.url!.path
        var status = 200
        var body = #"{"ok":true}"#
        switch failure {
        case .networkLost: throw URLError(.networkConnectionLost)
        case .refused: (status, body) = (401, #"{"error":"refused"}"#)
        case nil: break
        }
        if path.hasSuffix("/challenge") {
            body = failure == nil ? #"{"ok":true,"challengeId":"c1","nonce":"n1","expiresAt":99999999999999}"# : body
        } else if path.hasSuffix("/session"), failure == nil {
            let number = lock.withLock { tokenCount += 1; return tokenCount }
            body = #"{"ok":true,"token":"sess-reconnect-00000\#(number)","expiresAt":99999999999999}"#
        } else if path == "/api/voice" {
            body = #"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s-start"}"#
        } else if path.hasSuffix("/snapshot") {
            body = String(decoding: try JSONEncoder().encode(DeskSnapshot.empty), as: UTF8.self)
        }
        return (
            Data(body.utf8),
            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        )
    }
}
