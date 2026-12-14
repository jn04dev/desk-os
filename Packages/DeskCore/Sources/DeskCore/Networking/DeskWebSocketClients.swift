import Foundation

public enum WebSocketIncomingMessage: Sendable, Equatable {
    case text(String)
    case data(Data)
}

public protocol DeskWebSocketTaskProtocol: Sendable {
    func resume()
    func sendText(_ text: String) async throws
    func sendData(_ data: Data) async throws
    func receive() async throws -> WebSocketIncomingMessage
    func close(code: Int, reason: String?)
    var closeCodeValue: Int { get }
}

public protocol DeskWebSocketFactory: Sendable {
    func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol
}

public final class URLSessionWebSocketTaskAdapter: DeskWebSocketTaskProtocol, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    public init(task: URLSessionWebSocketTask) {
        self.task = task
        self.task.maximumMessageSize = DeskProtocolConstants.maxWsMessageBytes
    }

    public func resume() {
        task.resume()
    }

    public func sendText(_ text: String) async throws {
        try await task.send(.string(text))
    }

    public func sendData(_ data: Data) async throws {
        try await task.send(.data(data))
    }

    public func receive() async throws -> WebSocketIncomingMessage {
        let msg = try await task.receive()
        switch msg {
        case .string(let s):
            return .text(s)
        case .data(let d):
            return .data(d)
        @unknown default:
            return .data(Data())
        }
    }

    public func close(code: Int, reason: String?) {
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: reason?.data(using: .utf8))
    }

    public var closeCodeValue: Int {
        task.closeCode.rawValue
    }
}

public final class URLSessionWebSocketFactory: DeskWebSocketFactory, @unchecked Sendable {
    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
    }

    public func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol {
        URLSessionWebSocketTaskAdapter(task: session.webSocketTask(with: request))
    }
}

// MARK: - Live Snapshot Stream (/api/ws)

public enum SnapshotStreamEvent: Sendable, Equatable {
    case connected
    case snapshot(DeskSnapshot)
    case disconnected(error: String?)
    case deviceRevoked
    case localUnlockExpired
}

public actor SnapshotStreamClient {
    private let api: DeskAPIClient
    private let wsFactory: DeskWebSocketFactory
    private let decoder = JSONDecoder()

    private var generation: UInt64 = 0
    private var activeTask: DeskWebSocketTaskProtocol?
    private var runLoopTask: Task<Void, Never>?
    private var isRunning = false
    private var lastSnapshot: DeskSnapshot?
    private var lastSeq: Int?
    private var activeSpaceKey: String?

    public init(api: DeskAPIClient, wsFactory: DeskWebSocketFactory = URLSessionWebSocketFactory()) {
        self.api = api
        self.wsFactory = wsFactory
    }

    public func start(
        activeSpaceKey: String? = nil,
        onEvent: @escaping @Sendable (SnapshotStreamEvent) -> Void
    ) {
        stop()
        generation &+= 1
        let myGen = generation
        if let key = activeSpaceKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            self.activeSpaceKey = key
        }
        isRunning = true
        runLoopTask = Task { [weak self] in
            await self?.connectionLoop(generation: myGen, onEvent: onEvent)
        }
    }

    /// Reconnects immediately (for example after Face ID local unlock/lock changes `X-Desk-Local-Unlock`).
    public func reconnect(
        activeSpaceKey: String? = nil,
        onEvent: @escaping @Sendable (SnapshotStreamEvent) -> Void
    ) {
        start(activeSpaceKey: activeSpaceKey, onEvent: onEvent)
    }

    public func requestRefresh() async {
        try? await activeTask?.sendText(#"{"type":"refresh"}"#)
    }

    public func requestResync() async {
        lastSnapshot = nil
        lastSeq = nil
        try? await activeTask?.sendText(#"{"type":"resync"}"#)
    }

    /// Notifies the server of the user's active Space so `lazy-feeds-v1` streams its full feed.
    public func selectSpace(_ spaceKey: String) async {
        let clean = spaceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        activeSpaceKey = clean
        guard let ws = activeTask else { return }
        let payload: [String: String] = ["type": "select_space", "spaceKey": clean]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8)
        else {
            return
        }
        try? await ws.sendText(text)
    }
    public func stop() {
        generation &+= 1
        isRunning = false
        runLoopTask?.cancel()
        runLoopTask = nil
        activeTask?.close(code: 1000, reason: "client stop")
        activeTask = nil
        lastSnapshot = nil
        lastSeq = nil
    }

    private func isCurrent(_ gen: UInt64) -> Bool {
        isRunning && generation == gen && !Task.isCancelled
    }

    private func connectionLoop(generation myGen: UInt64, onEvent: @escaping @Sendable (SnapshotStreamEvent) -> Void) async {
        var backoffSeconds: Double = 1.0

        while isCurrent(myGen) {
            lastSnapshot = nil
            lastSeq = nil
            var queryItems = [
                URLQueryItem(name: "caps", value: DeskProtocolConstants.defaultCapabilitiesHeaderValue)
            ]
            if let spaceKey = activeSpaceKey, !spaceKey.isEmpty {
                queryItems.append(URLQueryItem(name: "activeSpace", value: spaceKey))
            }

            let request: URLRequest
            do {
                request = try await api.makeWebSocketRequest(
                    path: "/api/ws",
                    queryItems: queryItems,
                    allowLocalUnlockHeader: true
                )
            } catch {
                if isCurrent(myGen) {
                    onEvent(.disconnected(error: error.localizedDescription))
                }
                return
            }

            guard isCurrent(myGen) else { return }

            let ws = wsFactory.makeTask(with: request)
            activeTask = ws
            ws.resume()

            let pingTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled else { break }
                    try? await ws.sendText(#"{"type":"ping"}"#)
                }
            }

            var receivedAtLeastOne = false
            while isCurrent(myGen) {
                do {
                    let message = try await ws.receive()
                    guard isCurrent(myGen) else { break }
                    if !receivedAtLeastOne {
                        receivedAtLeastOne = true
                        backoffSeconds = 1.0
                        onEvent(.connected)
                    }
                    if case .text(let jsonStr) = message, let data = jsonStr.data(using: .utf8) {
                        if let push = try? decoder.decode(DeskPushMessage.self, from: data) {
                            switch push {
                            case .snapshot(let snap, let seq):
                                lastSnapshot = snap
                                lastSeq = seq
                                onEvent(.snapshot(snap))
                            case .snapshotDelta(let delta):
                                if let base = lastSnapshot, let expectedSeq = lastSeq, delta.baseSeq == expectedSeq {
                                    let patched = base.applying(delta: delta)
                                    lastSnapshot = patched
                                    lastSeq = delta.seq
                                    onEvent(.snapshot(patched))
                                } else {
                                    lastSnapshot = nil
                                    lastSeq = nil
                                    try? await ws.sendText(#"{"type":"resync"}"#)
                                }
                            case .pong, .ignored:
                                break
                            case .error(let msg):
                                onEvent(.disconnected(error: msg))
                            }
                        }
                    }
                } catch {
                    pingTask.cancel()
                    guard isCurrent(myGen) else { break }
                    let code = ws.closeCodeValue
                    if code == 4401 {
                        isRunning = false
                        activeTask = nil
                        lastSnapshot = nil
                        lastSeq = nil
                        onEvent(.deviceRevoked)
                        return
                    }
                    if code == 4403 {
                        onEvent(.localUnlockExpired)
                        backoffSeconds = 0.25
                        break
                    }
                    onEvent(.disconnected(error: error.localizedDescription))
                    break
                }
            }

            pingTask.cancel()
            ws.close(code: 1000, reason: "reconnecting")
            if generation == myGen {
                activeTask = nil
                lastSnapshot = nil
                lastSeq = nil
            }

            guard isCurrent(myGen) else { break }
            try? await Task.sleep(for: .seconds(backoffSeconds))
            backoffSeconds = min(15.0, max(1.0, backoffSeconds * 2.0))
        }
    }
}

// MARK: - Live Terminal Stream (/api/terminal/:paneId/ws)

public enum TerminalStreamEvent: Sendable, Equatable {
    case connected(paneId: String)
    case frame(paneId: String, lines: String, at: Double)
    case inputResult(ok: Bool, error: String?)
    case localUnlockRequired
    case disconnected(error: String?)
}

/// Optional incremental frame update delivered alongside `TerminalStreamEvent` so native
/// terminal hosts (`MacTerminalView`) can normalize only changed lines off `@MainActor` and
/// apply cursor-addressed line updates without re-tokenizing or clearing the whole screen.
public enum TerminalIncrementalUpdate: Sendable, Equatable {
    case fullFrame(paneId: String, lines: [String], rawText: String, at: Double)
    case lineDiff(
        paneId: String,
        previousLineCount: Int,
        lineCount: Int,
        changedLines: [TerminalLineDiffPatch],
        fullText: String,
        at: Double
    )
}

public actor TerminalStreamClient {
    private let api: DeskAPIClient
    private let wsFactory: DeskWebSocketFactory
    private let decoder = JSONDecoder()

    private static let terminalBiometricReuseWindowSeconds: TimeInterval = 60

    private var generation: UInt64 = 0
    private var activePaneId: String?
    private var activeTask: DeskWebSocketTaskProtocol?
    private var streamTask: Task<Void, Never>?
    private var lastInputTask: Task<Void, Never>?
    private var activeInputTasks: [UUID: Task<Void, Error>] = [:]
    private var activeBiometricSessionEpoch: UInt64?
    private var activePairingGeneration: UInt64?

    public init(api: DeskAPIClient, wsFactory: DeskWebSocketFactory = URLSessionWebSocketFactory()) {
        self.api = api
        self.wsFactory = wsFactory
    }

    public func connect(
        paneId: String,
        format: TerminalFormat = .ansi,
        source: TerminalSource = .visible,
        lines: Int = 120,
        onIncrementalUpdate: (@Sendable (TerminalIncrementalUpdate) -> Void)? = nil,
        onEvent: @escaping @Sendable (TerminalStreamEvent) -> Void
    ) {
        disconnect()
        generation &+= 1
        let myGen = generation
        activePaneId = paneId
        activeBiometricSessionEpoch = api.auth.currentBiometricSessionEpoch()
        streamTask = Task { [weak self] in
            await self?.runStream(
                generation: myGen,
                paneId: paneId,
                format: format,
                source: source,
                lines: lines,
                onIncrementalUpdate: onIncrementalUpdate,
                onEvent: onEvent
            )
        }
    }

    public func disconnect() {
        generation &+= 1
        for task in activeInputTasks.values {
            task.cancel()
        }
        activeInputTasks.removeAll()
        lastInputTask?.cancel()
        lastInputTask = nil
        streamTask?.cancel()
        streamTask = nil
        activeTask?.close(code: 1000, reason: "terminal view closed")
        activeTask = nil
        activePaneId = nil
        activeBiometricSessionEpoch = nil
        activePairingGeneration = nil
        api.auth.invalidateBiometricSession()
    }

    public func sendInput(text: String? = nil, keys: [TerminalAllowedKey]? = nil) async throws {
        guard let paneId = activePaneId else { return }
        let enqueuedGen = generation
        let enqueuedEpoch = activeBiometricSessionEpoch
        let enqueuedPairingGen: UInt64
        if let activePairingGeneration {
            enqueuedPairingGen = activePairingGeneration
        } else {
            enqueuedPairingGen = await api.auth.currentPairingGeneration()
            guard generation == enqueuedGen, activePaneId == paneId else {
                throw CancellationError()
            }
        }
        let taskId = UUID()
        // Strictly FIFO-serialize rapid keystrokes across async challenge/sign hops so key order is preserved,
        // and bind every enqueued input to `enqueuedGen`, `enqueuedPairingGen`, and `enqueuedEpoch` so
        // disconnect/reconnect or pairing switches cancel & discard stale sends.
        let previous = lastInputTask
        let sendTask = Task { [weak self] () throws -> Void in
            if let previous {
                _ = await previous.value
            }
            try Task.checkCancellation()
            guard let self else { throw CancellationError() }
            try await self.performOrderedSendInput(
                enqueuedGeneration: enqueuedGen,
                enqueuedPairingGeneration: enqueuedPairingGen,
                enqueuedBiometricEpoch: enqueuedEpoch,
                paneId: paneId,
                text: text,
                keys: keys
            )
        }
        activeInputTasks[taskId] = sendTask
        lastInputTask = Task {
            _ = try? await sendTask.value
        }
        defer {
            activeInputTasks.removeValue(forKey: taskId)
        }
        try await sendTask.value
    }

    private func performOrderedSendInput(
        enqueuedGeneration: UInt64,
        enqueuedPairingGeneration: UInt64,
        enqueuedBiometricEpoch: UInt64?,
        paneId: String,
        text: String?,
        keys: [TerminalAllowedKey]?
    ) async throws {
        try Task.checkCancellation()
        guard generation == enqueuedGeneration,
              activePaneId == paneId,
              activePairingGeneration == nil || activePairingGeneration == enqueuedPairingGeneration,
              await api.auth.currentPairingGeneration() == enqueuedPairingGeneration
        else {
            throw CancellationError()
        }
        if let ws = activeTask {
            var payload: [String: Any] = ["type": "input"]
            if let text, !text.isEmpty { payload["text"] = text }
            if let keys, !keys.isEmpty { payload["keys"] = keys.map(\.rawValue) }

            try Task.checkCancellation()
            let currentPairingGen = await api.auth.currentPairingGeneration()
            guard generation == enqueuedGeneration,
                  activePaneId == paneId,
                  activePairingGeneration == enqueuedPairingGeneration,
                  currentPairingGen == enqueuedPairingGeneration,
                  let currentWS = activeTask,
                  (currentWS as AnyObject) === (ws as AnyObject)
            else {
                throw CancellationError()
            }

            let data = try JSONSerialization.data(withJSONObject: payload)
            if let str = String(data: data, encoding: .utf8) {
                try await currentWS.sendText(str)
                return
            }
        }
        // Fallback to HTTP POST if WebSocket is momentarily reconnecting (bound to same pairing & epoch)
        try Task.checkCancellation()
        let currentPairingGen = await api.auth.currentPairingGeneration()
        guard generation == enqueuedGeneration,
              activePaneId == paneId,
              activePairingGeneration == nil || activePairingGeneration == enqueuedPairingGeneration,
              currentPairingGen == enqueuedPairingGeneration,
              enqueuedBiometricEpoch == nil || api.auth.currentBiometricSessionEpoch() == enqueuedBiometricEpoch
        else {
            throw CancellationError()
        }
        do {
            _ = try await api.sendTerminalInput(
                paneId: paneId,
                text: text,
                keys: keys,
                expectedPairingGeneration: enqueuedPairingGeneration,
                expectedBiometricSessionEpoch: enqueuedBiometricEpoch
            )
        } catch let err as HardwareKeyError where err == .userCancelled || err == .authFailed {
            // Preserve the invalidated old epoch for already-queued inputs while letting fresh retries
            // start a new biometric session on the same live stream without reconnecting.
            if generation == enqueuedGeneration,
               activePaneId == paneId,
               activePairingGeneration == nil || activePairingGeneration == enqueuedPairingGeneration
            {
                activeBiometricSessionEpoch = api.auth.currentBiometricSessionEpoch()
            }
            throw err
        }
    }

    public func requestRefresh() async {
        try? await activeTask?.sendText(#"{"type":"refresh"}"#)
    }

    public func requestResync() async {
        try? await activeTask?.sendText(#"{"type":"resync"}"#)
    }

    private func isCurrent(_ gen: UInt64, paneId: String) -> Bool {
        generation == gen && activePaneId == paneId && !Task.isCancelled
    }

    private func runStream(
        generation myGen: UInt64,
        paneId: String,
        format: TerminalFormat,
        source: TerminalSource,
        lines: Int,
        onIncrementalUpdate: (@Sendable (TerminalIncrementalUpdate) -> Void)?,
        onEvent: @escaping @Sendable (TerminalStreamEvent) -> Void
    ) async {
        var backoff: Double = 0.8
        let encodedPane = DeskURLPolicy.encodePathSegment(paneId)
        let streamPairingGen = await api.auth.currentPairingGeneration()
        guard isCurrent(myGen, paneId: paneId) else { return }
        activePairingGeneration = streamPairingGen

        while isCurrent(myGen, paneId: paneId) {
            guard await api.auth.currentPairingGeneration() == streamPairingGen else {
                onEvent(.disconnected(error: "Pairing changed."))
                return
            }
            var request: URLRequest
            do {
                request = try await api.makeWebSocketRequest(
                    path: "/api/terminal/\(encodedPane)/ws",
                    queryItems: [
                        URLQueryItem(name: "format", value: format.rawValue),
                        URLQueryItem(name: "source", value: source.rawValue),
                        URLQueryItem(name: "lines", value: String(lines)),
                        URLQueryItem(name: "caps", value: DeskProtocolConstants.terminalDiffCapability),
                    ],
                    allowLocalUnlockHeader: true,
                    expectedPairingGeneration: streamPairingGen
                )
                request.setValue(
                    DeskProtocolConstants.terminalDiffCapability,
                    forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader
                )
            } catch {
                if isCurrent(myGen, paneId: paneId) {
                    onEvent(.disconnected(error: error.localizedDescription))
                }
                return
            }

            let currentPairingGen = await api.auth.currentPairingGeneration()
            guard currentPairingGen == streamPairingGen,
                  isCurrent(myGen, paneId: paneId)
            else {
                return
            }

            let ws = wsFactory.makeTask(with: request)
            activeTask = ws
            activeBiometricSessionEpoch = api.auth.currentBiometricSessionEpoch()
            ws.resume()

            let pingTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled else { break }
                    try? await ws.sendText(#"{"type":"ping"}"#)
                }
            }

            var opened = false
            var diffBuffer = TerminalLineDiffBuffer()
            var resyncInFlight = false
            while isCurrent(myGen, paneId: paneId) {
                do {
                    let msg = try await ws.receive()
                    guard isCurrent(myGen, paneId: paneId) else { break }
                    if !opened {
                        opened = true
                        backoff = 0.8
                        onEvent(.connected(paneId: paneId))
                    }
                    if case .text(let str) = msg, let data = str.data(using: .utf8) {
                        if let parsed = try? decoder.decode(TerminalWsServerMessage.self, from: data) {
                            switch parsed {
                            case .terminal(let pid, _, _, let content, let at, let seq):
                                resyncInFlight = false
                                _ = diffBuffer.applyFullFrame(paneId: pid, lines: content, at: at, seq: seq)
                                onIncrementalUpdate?(.fullFrame(paneId: pid, lines: diffBuffer.lines, rawText: content, at: at))
                                onEvent(.frame(paneId: pid, lines: content, at: at))
                            case .frameDiff(let diff):
                                let previousLineCount = diffBuffer.lines.count
                                switch diffBuffer.applyDiff(diff) {
                                case .frame(let pid, let reconstructed, let at):
                                    onIncrementalUpdate?(
                                        .lineDiff(
                                            paneId: pid,
                                            previousLineCount: previousLineCount,
                                            lineCount: diff.lineCount,
                                            changedLines: diff.changedLines,
                                            fullText: reconstructed,
                                            at: at
                                        )
                                    )
                                    onEvent(.frame(paneId: pid, lines: reconstructed, at: at))
                                case .needsResync:
                                    if !resyncInFlight {
                                        resyncInFlight = true
                                        try? await ws.sendText(#"{"type":"resync"}"#)
                                    }
                                }
                            case .inputResult(let ok, _, let err):
                                onEvent(.inputResult(ok: ok, error: err))
                            case .pong:
                                break
                            case .error(let err):
                                onEvent(.disconnected(error: err))
                            }
                        }
                    }
                } catch {
                    pingTask.cancel()
                    guard isCurrent(myGen, paneId: paneId) else { break }
                    let code = ws.closeCodeValue
                    if code == 4403 {
                        activeTask = nil
                        activePaneId = nil
                        ws.close(code: 1000, reason: "local unlock required")
                        onEvent(.localUnlockRequired)
                        return
                    }
                    if code == 4401 {
                        activeTask = nil
                        activePaneId = nil
                        ws.close(code: 1000, reason: "device revoked")
                        onEvent(.disconnected(error: "Device revoked or expired"))
                        return
                    }
                    onEvent(.disconnected(error: error.localizedDescription))
                    break
                }
            }

            pingTask.cancel()
            ws.close(code: 1000, reason: "terminal reconnect")
            if generation == myGen {
                activeTask = nil
            }

            guard isCurrent(myGen, paneId: paneId) else { break }
            try? await Task.sleep(for: .seconds(backoff))
            backoff = min(8.0, backoff * 1.8)
        }
    }
}
