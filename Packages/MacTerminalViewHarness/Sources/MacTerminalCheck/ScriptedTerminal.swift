import DeskCore
import Foundation

/// The terminal socket of a Desk Server: it sends one screen and keeps what the app sends, in order.
final class ScriptedTerminal: DeskWebSocketTaskProtocol, DeskWebSocketFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [WebSocketIncomingMessage] = []
    private var reader: CheckedContinuation<WebSocketIncomingMessage, Error>?
    private var entries: [[String: Any]] = []
    private var isClosed = false

    static let firstLine = "first line of the terminal"

    /// Every connection is this one socket, open again.
    func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol {
        lock.withLock {
            isClosed = false
            queue = []
        }
        let lines = [Self.firstLine] + (2...30).map { "line \($0)" }
        push(["type": "terminal", "paneId": "w1:p1", "format": "ansi", "source": "visible", "lines": lines.joined(separator: "\n"), "at": 1, "seq": 1])
        return self
    }

    /// What the app said about the size, such as `control 90x30`.
    var sizeMessages: [String] {
        lock.withLock {
            entries.compactMap { message in
                let size = "\(message["cols"] ?? "")x\(message["rows"] ?? "")"
                return switch message["type"] as? String {
                case "control": "control \(size)" + (message["takeover"] as? Bool == true ? " takeover" : "")
                case "resize": "resize \(size)"
                case "release_control": "release"
                case "closed": "closed"
                default: nil
                }
            }
        }
    }

    var typed: String { inputs.joined() }

    /// Every message with input, as its text and then its keys, such as `ls<enter>`.
    var inputs: [String] {
        lock.withLock {
            entries.filter { $0["type"] as? String == "input" }.map { message in
                (message["text"] as? String ?? "") + (message["keys"] as? [String] ?? []).map { "<\($0)>" }.joined()
            }
        }
    }

    func role(_ role: String, generation: Int, reason: String? = nil) {
        var message: [String: Any] = ["type": "control_state", "paneId": "w1:p1", "role": role, "generation": generation, "streaming": true]
        message["reason"] = reason
        push(message)
    }

    private func push(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        let text = WebSocketIncomingMessage.text(String(decoding: data, as: UTF8.self))
        let waiting = lock.withLock { () -> CheckedContinuation<WebSocketIncomingMessage, Error>? in
            defer { reader = nil }
            if reader == nil { queue.append(text) }
            return reader
        }
        waiting?.resume(returning: text)
    }

    func resume() {}
    func sendData(_ data: Data) async throws {}
    func sendText(_ text: String) async throws {
        guard let message = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        lock.withLock { entries.append(message) }
        // The next piece of input waits for this answer.
        if message["type"] as? String == "input" { push(["type": "input_result", "paneId": "w1:p1", "ok": true]) }
    }

    func receive() async throws -> WebSocketIncomingMessage {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<WebSocketIncomingMessage, Error>? = lock.withLock {
                if !queue.isEmpty { return .success(queue.removeFirst()) }
                if isClosed { return .failure(URLError(.cancelled)) }
                reader = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    func close(code: Int, reason: String?) {
        let waiting = lock.withLock { () -> CheckedContinuation<WebSocketIncomingMessage, Error>? in
            guard !isClosed else { return nil }
            isClosed = true
            entries.append(["type": "closed"])
            defer { reader = nil }
            return reader
        }
        waiting?.resume(throwing: URLError(.cancelled))
    }

    func abort() { close(code: 1006, reason: nil) }
    var closeCodeValue: Int { 1000 }
}
