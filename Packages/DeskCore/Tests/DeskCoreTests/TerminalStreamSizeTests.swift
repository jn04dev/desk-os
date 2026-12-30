import Foundation
import Testing
@testable import DeskCore

/// A socket that remembers in which order things happened to it.
private final class OrderedSocket: DeskWebSocketTaskProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    private var queue: [WebSocketIncomingMessage] = []
    private var reader: CheckedContinuation<WebSocketIncomingMessage, Error>?
    private var isClosed = false
    /// Sends never come back, like on a connection that hangs.
    private let hangs: Bool

    init(hangs: Bool = false) { self.hangs = hangs }

    /// The size messages and the end of the connection, in order.
    var log: [String] { lock.withLock { entries } }

    func resume() {}
    func sendText(_ text: String) async throws {
        if hangs { try await Task.sleep(for: .seconds(60)) }
        // A short way, so a wrong order would show.
        try await Task.sleep(for: .milliseconds(5))
        lock.withLock {
            guard !isClosed else { return entries.append("sent after the end") }
            for (type, short) in [("control", "control"), ("resize", "resize"), ("release_control", "release")]
            where text.contains(#""type":"\#(type)""#) {
                let numbers = text.split { !$0.isNumber }.joined(separator: "x")
                entries.append([short, numbers, text.contains("true") ? "takeover" : ""].filter { !$0.isEmpty }.joined(separator: " "))
            }
        }
    }

    func sendData(_ data: Data) async throws {}

    func receive() async throws -> WebSocketIncomingMessage {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<WebSocketIncomingMessage, Error>? = lock.withLock {
                if !queue.isEmpty { return .success(queue.removeFirst()) }
                if isClosed { return .failure(URLError(.networkConnectionLost)) }
                reader = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    func push(_ json: String) {
        let waiting = lock.withLock { () -> CheckedContinuation<WebSocketIncomingMessage, Error>? in
            defer { reader = nil }
            if reader == nil { queue.append(.text(json)) }
            return reader
        }
        waiting?.resume(returning: .text(json))
    }

    func push(role: String, generation: Int = 1, pane: String = "w1:p1", reason: String? = nil) {
        let reason = reason.map { #","reason":"\#($0)""# } ?? ""
        push(#"{"type":"control_state","paneId":"\#(pane)","role":"\#(role)","generation":\#(generation),"cols":80,"rows":24,"streaming":false\#(reason)}"#)
    }

    func close(code: Int, reason: String?) { end("closed") }
    func abort() { end("aborted") }
    func drop() { end("dropped") }

    private func end(_ how: String) {
        let waiting = lock.withLock { () -> CheckedContinuation<WebSocketIncomingMessage, Error>? in
            guard !isClosed else { return nil }
            isClosed = true
            entries.append(how)
            defer { reader = nil }
            return reader
        }
        waiting?.resume(throwing: URLError(.networkConnectionLost))
    }

    var closeCodeValue: Int { 1000 }
}

private final class SocketShelf: DeskWebSocketFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var made: [OrderedSocket] = []
    private let hangs: Bool

    init(hangs: Bool = false) { self.hangs = hangs }

    func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol {
        let socket = OrderedSocket(hangs: hangs)
        // The first message is what tells Desk that the connection works.
        socket.push(#"{"type":"pong","at":1}"#)
        lock.withLock { made.append(socket) }
        return socket
    }

    func socket(_ number: Int) async throws -> OrderedSocket {
        for _ in 0..<1500 {
            if let found = lock.withLock({ made.count >= number ? made[number - 1] : nil }) { return found }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw URLError(.timedOut)
    }
}

private final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [TerminalSizeStatus] = []
    private var connections = 0
    var all: [TerminalSizeStatus] { lock.withLock { statuses } }
    var connected: Int { lock.withLock { connections } }
    func add(_ event: TerminalStreamEvent) {
        lock.withLock {
            if case .size(let status) = event { statuses.append(status) }
            if case .connected = event { connections += 1 }
        }
    }
}

@Suite("The size of a terminal on the wire (JND-216)")
struct TerminalStreamSizeTests {
    private let pane = "w1:p1"
    private let size = TerminalGridSize(cols: 80, rows: 24)!

    private func client(_ shelf: SocketShelf) async throws -> TerminalStreamClient {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(serverURL: URL(string: "https://desk.example.ts.net/")!, bearerToken: "token", localUnlockSecret: nil, device: nil)
        return TerminalStreamClient(api: DeskAPIClient(auth: auth, transport: MockHTTPTransport()), wsFactory: shelf)
    }

    private func until(_ what: Comment, sourceLocation: SourceLocation = #_sourceLocation, _ holds: () -> Bool) async throws {
        for _ in 0..<1500 where !holds() { try await Task.sleep(for: .milliseconds(2)) }
        #expect(holds(), what, sourceLocation: sourceLocation)
    }

    /// Connected and in control of the size.
    private func controlling(_ shelf: SocketShelf, _ log: StatusLog) async throws -> (TerminalStreamClient, OrderedSocket) {
        let client = try await client(shelf)
        await client.connect(paneId: pane) { log.add($0) }
        let socket = try await shelf.socket(1)
        try await until("connected") { log.connected == 1 }
        await client.handle(.viewChanged(size), paneId: pane)
        await client.handle(.activate, paneId: pane)
        try await until("asked") { socket.log == ["control 80x24"] }
        socket.push(role: "controller")
        try await until("controls") { log.all == [.controlling] }
        return (client, socket)
    }

    @Test("A view that only looks sends nothing about the size, also when it goes")
    func looking() async throws {
        let shelf = SocketShelf(), log = StatusLog()
        let client = try await client(shelf)
        await client.connect(paneId: pane) { log.add($0) }
        let socket = try await shelf.socket(1)
        try await until("connected") { log.connected == 1 }
        await client.handle(.viewChanged(size), paneId: pane)
        await client.disconnect()
        try await until("closed") { !socket.log.isEmpty }
        #expect(socket.log == ["closed"])
        #expect(log.all.isEmpty)
    }

    @Test("Use, resize and leave: asked once, resized in order, given back before the end")
    func wholeLife() async throws {
        let shelf = SocketShelf(), log = StatusLog()
        let (client, socket) = try await controlling(shelf, log)
        // Repeated by the server whenever anything about the size changes.
        for _ in 0..<3 { socket.push(role: "controller") }
        for cols in 81...85 { await client.handle(.viewChanged(TerminalGridSize(cols: cols, rows: 24)!), paneId: pane) }
        await client.disconnect()
        try await until("closed") { socket.log.last == "closed" }
        #expect(socket.log == ["control 80x24"] + (81...85).map { "resize \($0)x24" } + ["release", "closed"])
        #expect(log.all == [.controlling])
    }

    @Test("Losing the size stops the resizes; the button takes it back")
    func takenOver() async throws {
        let shelf = SocketShelf(), log = StatusLog()
        let (client, socket) = try await controlling(shelf, log)
        socket.push(role: "observer", generation: 2, reason: "taken_over")
        try await until("taken over") { log.all.last == .takenOver }
        await client.handle(.viewChanged(TerminalGridSize(cols: 90, rows: 24)!), paneId: pane)
        await client.handle(.activate, paneId: pane)
        await client.handle(.switchOn(takeover: true), paneId: pane)
        try await until("takes over") { socket.log.count == 2 }
        #expect(socket.log == ["control 80x24", "control 90x24 takeover"])
        await client.disconnect()
    }

    @Test("After a lost connection it asks again, and takes nothing over")
    func reconnect() async throws {
        let shelf = SocketShelf(), log = StatusLog()
        let (client, first) = try await controlling(shelf, log)
        first.drop()
        let second = try await shelf.socket(2)
        try await until("asks again") { !second.log.isEmpty }
        #expect(second.log == ["control 80x24"])
        #expect(first.log == ["control 80x24", "dropped"])
        #expect(log.all == [.controlling, .watching])
        await client.disconnect()
    }

    @Test("A message about another pane, and a view of another pane, change nothing")
    func otherPane() async throws {
        let shelf = SocketShelf(), log = StatusLog()
        let (client, socket) = try await controlling(shelf, log)
        socket.push(role: "observer", generation: 9, pane: "w1:p2", reason: "taken_over")
        await client.handle(.viewChanged(TerminalGridSize(cols: 200, rows: 50)!), paneId: "w1:p2")
        await client.handle(.switchOff, paneId: "w1:p2")
        await client.handle(.viewChanged(TerminalGridSize(cols: 81, rows: 24)!), paneId: pane)
        try await until("resized") { socket.log.count == 2 }
        #expect(socket.log == ["control 80x24", "resize 81x24"])
        #expect(log.all == [.controlling])
        await client.disconnect()
    }

    @Test("Going to another pane gives the first one back and starts as a viewer that only looks")
    func nextPane() async throws {
        let shelf = SocketShelf(), log = StatusLog()
        let (client, first) = try await controlling(shelf, log)
        await client.connect(paneId: "w1:p2") { log.add($0) }
        let second = try await shelf.socket(2)
        try await until("connected") { log.connected == 2 }
        await client.handle(.viewChanged(size), paneId: "w1:p2")
        try await until("given back") { first.log.last == "closed" }
        #expect(first.log == ["control 80x24", "release", "closed"])
        #expect(second.log.isEmpty)
        await client.disconnect()
    }

    @Test("A connection that hangs is closed all the same")
    func hanging() async throws {
        let shelf = SocketShelf(hangs: true), log = StatusLog()
        let client = try await client(shelf)
        await client.connect(paneId: pane) { log.add($0) }
        let socket = try await shelf.socket(1)
        try await until("connected") { log.connected == 1 }
        await client.handle(.viewChanged(size), paneId: pane)
        await client.handle(.activate, paneId: pane)
        await client.disconnect()
        #expect(socket.log.isEmpty)
        try await until("closed") { socket.log == ["closed"] }
    }
}
