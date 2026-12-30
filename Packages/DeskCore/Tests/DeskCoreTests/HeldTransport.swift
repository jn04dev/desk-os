import Foundation
@testable import DeskCore

/// Answers requests at once unless told to hold the next one for a path, so a test can let something else
/// happen while that request is on its way.
final class HeldTransport: HTTPTransport, @unchecked Sendable {
    /// `nil` fails the request as a lost connection would.
    typealias Reply = (body: Data, status: Int)?

    private let lock = NSLock()
    private var pathsToHold: Set<String> = []
    private var held: [String: CheckedContinuation<Reply, Never>] = [:]
    private var answers: [String: (body: Data, status: Int)] = [:]
    private var recorded: [URLRequest] = []

    var requests: [URLRequest] { lock.withLock { recorded } }

    func requests(to path: String) -> [URLRequest] {
        requests.filter { $0.url?.path == path }
    }

    func setAnswer(_ body: Data, status: Int = 200, for path: String) {
        lock.withLock { answers[path] = (body, status) }
    }

    func setSnapshot(_ snapshot: DeskSnapshot) throws {
        setAnswer(try JSONEncoder().encode(snapshot), for: "/api/snapshot")
    }

    func holdNext(_ path: String) {
        lock.withLock { _ = pathsToHold.insert(path) }
    }

    /// Returns once the held request for `path` has been made.
    func waitForHeld(_ path: String, timeout: Duration = .seconds(5)) async -> Bool {
        await pollUntil(timeout: timeout) { self.lock.withLock { self.held[path] != nil } }
    }

    func release(_ path: String, with reply: Reply) {
        lock.withLock { held.removeValue(forKey: path) }?.resume(returning: reply)
    }

    func release(_ path: String, json: String, status: Int = 200) {
        release(path, with: (Data(json.utf8), status))
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path ?? ""
        let isHeld = lock.withLock {
            recorded.append(request)
            return pathsToHold.remove(path) != nil
        }
        let reply: Reply = if isHeld {
            await withCheckedContinuation { continuation in
                lock.withLock { held[path] = continuation }
            }
        } else {
            lock.withLock { answers[path] } ?? (Data(#"{"ok":true}"#.utf8), path == "/api/snapshot" ? 503 : 200)
        }
        guard let reply else { throw URLError(.networkConnectionLost) }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (reply.body, response)
    }

    /// A paired store that has applied `initial`, with its requests going to the returned transport.
    @MainActor
    static func makeStore(
        applying initial: DeskSnapshot,
        hiddenInterval: TimeInterval = DeskStore.defaultHiddenSnapshotApplyInterval,
        answeredPromptHideInterval: TimeInterval = DeskStore.defaultAnsweredPromptHideInterval
    ) async throws -> (DeskStore, HeldTransport) {
        let transport = HeldTransport()
        let socket = MockWebSocketTask()
        socket.pushIncoming(try HiddenModePrivacyTests.encodeWsSnapshot(initial))
        let store = DeskStore(
            auth: try await HiddenModePrivacyTests.makePairedAuth(),
            transport: transport,
            wsFactory: MockWebSocketFactory(task: socket),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "HeldTransport-\(UUID().uuidString)")!,
            answeredPromptHideInterval: answeredPromptHideInterval,
            startupSnapshotFallbackDelay: 0.5,
            hiddenSnapshotApplyInterval: hiddenInterval
        )
        await store.bootstrap()
        return (store, transport)
    }
}
