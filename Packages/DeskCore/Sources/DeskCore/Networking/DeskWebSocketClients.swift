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
    /// Drops the connection without a closing handshake, for a peer that no longer answers.
    func abort()
    var closeCodeValue: Int { get }
}

public extension DeskWebSocketTaskProtocol {
    func abort() {
        close(code: 1001, reason: nil)
    }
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

    public func abort() {
        task.cancel()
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

/// Close codes `desk-server` ends a socket with.
enum DeskCloseCode {
    /// The pairing itself is gone.
    static let deviceRevoked = 4401
    /// Private Spaces were locked.
    static let localUnlockExpired = 4403
    /// The session token that opened the socket has expired. The pairing stands: a new token is enough.
    static let sessionExpired = 4408
}

/// What a stream does about `DeskCloseCode.sessionExpired`: connect again at once, with a new token.
struct SessionRenewal {
    static let retrySeconds = 0.25
    /// A new token lasts 15 minutes. One that is refused this soon will not be helped by yet another.
    static let minimumLifetime: Duration = .seconds(30)

    /// Whether the next request has to get a new session token. Stays set until one has been obtained.
    private(set) var isDue = false
    private var renewedAt: ContinuousClock.Instant?

    /// The request that was due has been made.
    mutating func didPrepareRequest() {
        guard isDue else { return }
        isDue = false
        renewedAt = .now
    }

    /// Returns whether to connect again at once; if not, the usual backoff applies.
    mutating func sessionExpired() -> Bool {
        isDue = true
        return renewedAt.map { $0.duration(to: .now) >= Self.minimumLifetime } ?? true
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
    /// How long a connection may stay silent after `wake()` before it is given up. A connection still
    /// being set up gets longer: its first message is the full snapshot, slow to arrive on a weak link.
    private static let wakeReplyTimeout: Duration = .seconds(3)
    private static let wakeConnectTimeout: Duration = .seconds(8)

    private let api: DeskAPIClient
    private let wsFactory: DeskWebSocketFactory
    private let decoder = JSONDecoder()

    private var generation: UInt64 = 0
    private var activeTask: DeskWebSocketTaskProtocol?
    private var runLoopTask: Task<Void, Never>?
    private var retryWait: Task<Void, Never>?
    private var backoff = ReconnectBackoff(base: 1, factor: 2, cap: 15)
    /// Arrival of the newest message on `activeTask`; nil until its first one.
    private var lastMessageAt: ContinuousClock.Instant?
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
        backoff.reset()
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

    /// Ends the wait before the next connect attempt. Never disturbs a connection or an attempt under way.
    public func retryNow() {
        backoff.reset()
        retryWait?.cancel()
    }

    /// The app came to the foreground, the Mac woke or the network returned. Reconnects now if the loop is
    /// waiting, and makes a connection from before prove itself: after a sleep or a network change it can
    /// look open for minutes although nothing arrives any more.
    public func wake() {
        retryNow()
        guard let ws = activeTask else { return }
        let wokenAt = ContinuousClock.now
        let timeout = lastMessageAt == nil ? Self.wakeConnectTimeout : Self.wakeReplyTimeout
        // Not awaited: on a dead connection the send itself can hang.
        Task { try? await ws.sendText(#"{"type":"ping"}"#) }
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.abort(ws, ifSilentSince: wokenAt)
        }
    }

    private func abort(_ ws: DeskWebSocketTaskProtocol, ifSilentSince instant: ContinuousClock.Instant) {
        guard let activeTask, (activeTask as AnyObject) === (ws as AnyObject) else { return }
        if let lastMessageAt, lastMessageAt >= instant { return }
        ws.abort()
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

    private func waitBeforeRetry(seconds: Double) async {
        let wait = Task<Void, Never> { try? await Task.sleep(for: .seconds(seconds)) }
        retryWait = wait
        await withTaskCancellationHandler {
            await wait.value
        } onCancel: {
            wait.cancel()
        }
    }

    private func connectionLoop(generation myGen: UInt64, onEvent: @escaping @Sendable (SnapshotStreamEvent) -> Void) async {
        var renewal = SessionRenewal()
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
                    allowLocalUnlockHeader: true,
                    forceRefreshSession: renewal.isDue
                )
                renewal.didPrepareRequest()
            } catch {
                guard isCurrent(myGen) else { return }
                onEvent(.disconnected(error: error.localizedDescription))
                guard ReconnectBackoff.isRetryable(error) else { return }
                await waitBeforeRetry(seconds: backoff.delayAfterFailure())
                continue
            }

            guard isCurrent(myGen) else { return }

            let ws = wsFactory.makeTask(with: request)
            activeTask = ws
            lastMessageAt = nil
            ws.resume()

            let pingTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(20))
                    guard !Task.isCancelled else { break }
                    try? await ws.sendText(#"{"type":"ping"}"#)
                }
            }

            var connectedAt: ContinuousClock.Instant?
            var retriesAtOnce = false
            while isCurrent(myGen) {
                do {
                    let message = try await ws.receive()
                    guard isCurrent(myGen) else { break }
                    lastMessageAt = .now
                    if connectedAt == nil {
                        connectedAt = .now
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
                    if code == DeskCloseCode.deviceRevoked {
                        isRunning = false
                        activeTask = nil
                        lastSnapshot = nil
                        lastSeq = nil
                        onEvent(.deviceRevoked)
                        return
                    }
                    if code == DeskCloseCode.localUnlockExpired {
                        onEvent(.localUnlockExpired)
                        backoff.reset()
                        retriesAtOnce = true
                        break
                    }
                    if code == DeskCloseCode.sessionExpired, renewal.sessionExpired() {
                        // Happens every 15 minutes and is over in a moment, so it is not reported as a
                        // disconnect. A new connection that fails is.
                        backoff.reset()
                        retriesAtOnce = true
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
            let retryDelay = if retriesAtOnce {
                SessionRenewal.retrySeconds
            } else if renewal.isDue {
                backoff.delayAfterFailure()
            } else if let connectedAt {
                backoff.delayAfterDrop(connectedSeconds: connectedAt.duration(to: .now) / .seconds(1))
            } else {
                backoff.delayAfterFailure()
            }
            await waitBeforeRetry(seconds: retryDelay)
        }
    }
}

// MARK: - Live Terminal Stream (/api/terminal/:paneId/ws)

public enum TerminalStreamEvent: Sendable, Equatable {
    case connected(paneId: String)
    case frame(paneId: String, lines: String, at: Double)
    case inputResult(ok: Bool, error: String?)
    /// Only when it is another one than before.
    case size(TerminalSizeStatus)
    /// Whether this connection was opened with a biometric proof (JND-218). False when such a connection has ended.
    case unlocked(Bool)
    case localUnlockRequired
    case disconnected(error: String?)
}

/// What became of one piece of input.
public enum TerminalInputReply: Sendable, Equatable {
    case accepted
    case refused(String?)
    /// Nothing came back. It may have been typed.
    case unanswered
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

public actor TerminalStreamClient: TerminalInputChannel {
    private let api: DeskAPIClient
    private let wsFactory: DeskWebSocketFactory
    private let decoder = JSONDecoder()

    private var generation: UInt64 = 0
    private var activePaneId: String?
    private var activeTask: DeskWebSocketTaskProtocol?
    private var streamTask: Task<Void, Never>?
    private var lastInputTask: Task<Void, Never>?
    private var activeInputTasks: [UUID: Task<Bool, Error>] = [:]
    private var activeBiometricSessionEpoch: UInt64?
    private var activePairingGeneration: UInt64?
    private var size = TerminalSizeNegotiator()
    private var reportSize: (@Sendable (TerminalSizeStatus) -> Void)?
    private var lastSizeTask: Task<Void, Never>?
    /// For the next connection, which it unlocks.
    private var nextProof: BiometricProof?
    private var unlockWaiter: CheckedContinuation<Void, any Error>?
    /// The challenge of the proof that `unlockWaiter` waits for. An earlier one that fails late must not end it.
    private var unlockChallenge: String?
    /// The stream gave up. No connection follows that an unlock could wait for.
    private var hasEnded = false
    /// The current socket was closed to make room for an unlocked one.
    private var isReplacingSocket = false
    /// The input that went out on the current socket and has no answer yet, in order. The server names no input in its
    /// answers, but it answers each once. Input that `deliver` gave up on stays here, so its late answer is not taken
    /// for that of the next one.
    private var unansweredInputs: [UUID] = []
    /// Whose answer `deliver` wants, and the answers that came before it waited for them.
    private var wantedReplies: Set<UUID> = []
    private var earlyReplies: [UUID: TerminalInputReply] = [:]
    private var replyWaiters: [UUID: CheckedContinuation<TerminalInputReply, Never>] = [:]
    private let replyTimeout: Duration

    public init(
        api: DeskAPIClient,
        wsFactory: DeskWebSocketFactory = URLSessionWebSocketFactory(),
        replyTimeout: Duration = .seconds(3)
    ) {
        self.api = api
        self.wsFactory = wsFactory
        self.replyTimeout = replyTimeout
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
        hasEnded = false
        activeBiometricSessionEpoch = api.auth.currentBiometricSessionEpoch()
        reportSize = { onEvent(.size($0)) }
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
        endUnlock(CancellationError())
        leaveInputsUnanswered()
        reportSize = nil
        if let goodbye = size.leave(), let ws = activeTask {
            releaseAndClose(ws, goodbye, stream: streamTask)
        } else {
            streamTask?.cancel()
            activeTask?.close(code: 1000, reason: "terminal view closed")
        }
        lastSizeTask = nil
        streamTask = nil
        activeTask = nil
        activePaneId = nil
        activeBiometricSessionEpoch = nil
        activePairingGeneration = nil
        api.auth.invalidateBiometricSession()
    }

    /// Gives the size back before the socket closes. A connection that hangs is closed after a second all the same,
    /// and the server then takes the size back by itself. `stream` reads the socket and would close it when cancelled.
    private func releaseAndClose(_ ws: DeskWebSocketTaskProtocol, _ goodbye: TerminalSizeNegotiator.Command, stream: Task<Void, Never>?) {
        let earlier = lastSizeTask
        let close = { @Sendable in
            stream?.cancel()
            ws.close(code: 1000, reason: "terminal view closed")
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { close() }
        }
        Task {
            await earlier?.value
            try? await ws.sendText(goodbye.json)
            limit.cancel()
            close()
        }
    }

    // MARK: - Size

    /// What the view of `paneId` says about the size of the terminal. Ignored when the stream shows another pane.
    public func handle(_ request: TerminalSizeRequest, paneId: String) {
        guard activePaneId == paneId else { return }
        updateSize {
            switch request {
            case .viewChanged(let new): $0.viewChanged(to: new)
            case .activate: $0.activate()
            case .switchOn(let takeover): $0.switchOn(takeover: takeover)
            case .switchOff: $0.switchOff()
            }
        }
    }

    private func updateSize(_ change: (inout TerminalSizeNegotiator) -> TerminalSizeNegotiator.Command?) {
        let before = size.status
        let command = change(&size)
        if size.status != before { reportSize?(size.status) }
        guard let command, let ws = activeTask else { return }
        // One after the other: two sends at once may arrive in the wrong order.
        let earlier = lastSizeTask
        lastSizeTask = Task {
            await earlier?.value
            try? await ws.sendText(command.json)
        }
    }

    // MARK: - Biometric unlock (JND-218)

    /// Asks the person for Face ID or Touch ID, and connects again with the proof. Input is then allowed for as long as
    /// that connection lasts. The screen stays as it is, and nothing is reported as disconnected.
    public func unlockInput() async throws {
        guard let paneId = activePaneId else { throw CancellationError() }
        guard !hasEnded else { throw URLError(.networkConnectionLost) }
        let myGen = generation
        let proof: BiometricProof
        do {
            proof = try await api.biometricProof(
                method: "GET",
                path: Self.socketPath(paneId),
                reason: RemoteShellCopy.askType,
                expectedPairingGeneration: activePairingGeneration,
                // `disconnect` moves it on, so a view that is left takes its question with it.
                expectedBiometricSessionEpoch: api.auth.currentBiometricSessionEpoch()
            )
        } catch {
            // A check that was closed moves it on too, and must not stop what is sent on this connection later.
            if generation == myGen { activeBiometricSessionEpoch = api.auth.currentBiometricSessionEpoch() }
            throw error
        }
        guard generation == myGen else { throw CancellationError() }
        guard !hasEnded else { throw URLError(.networkConnectionLost) }
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, any Error>) in
            endUnlock(CancellationError())
            unlockWaiter = waiter
            unlockChallenge = proof.challengeId
            nextProof = proof
            if let ws = activeTask {
                isReplacingSocket = true
                ws.close(code: 1000, reason: "terminal unlock")
            }
        }
    }

    /// - Parameter proof: Ends the unlock only if it is the one with this proof. Nil ends any.
    private func endUnlock(_ error: (any Error)?, with proof: BiometricProof? = nil) {
        if let proof, proof.challengeId != unlockChallenge { return }
        let waiter = unlockWaiter
        unlockWaiter = nil
        unlockChallenge = nil
        nextProof = nil
        if let error { waiter?.resume(throwing: error) } else { waiter?.resume() }
    }

    private static func socketPath(_ paneId: String) -> String {
        "/api/terminal/\(DeskURLPolicy.encodePathSegment(paneId))/ws"
    }

    // MARK: - Input

    /// Sends one piece of input and waits for what the server says about it. The server types pieces that arrive close
    /// together side by side, so the next one may only go out after this.
    public func deliver(text: String?, keys: [TerminalAllowedKey]) async throws -> TerminalInputReply {
        let id = UUID()
        wantedReplies.insert(id)
        defer {
            wantedReplies.remove(id)
            earlyReplies[id] = nil
        }
        guard try await sendInput(id: id, text: text, keys: keys.isEmpty ? nil : keys) else { return .accepted }
        if let early = earlyReplies[id] { return early }
        let limit = Task { [replyTimeout] in
            try? await Task.sleep(for: replyTimeout)
            if !Task.isCancelled { self.settle(id, .unanswered) }
        }
        defer { limit.cancel() }
        return await withCheckedContinuation { replyWaiters[id] = $0 }
    }

    /// The answer to the oldest input without one.
    private func received(_ reply: TerminalInputReply) {
        guard !unansweredInputs.isEmpty else { return }
        settle(unansweredInputs.removeFirst(), reply)
    }

    /// The socket is gone, and with it the answers.
    private func leaveInputsUnanswered() {
        let left = unansweredInputs
        unansweredInputs = []
        for id in left { settle(id, .unanswered) }
    }

    private func settle(_ id: UUID, _ reply: TerminalInputReply) {
        if let waiter = replyWaiters.removeValue(forKey: id) {
            waiter.resume(returning: reply)
        } else if wantedReplies.contains(id) {
            earlyReplies[id] = reply
        }
    }

    /// - Returns: Whether the answer comes later, as an `inputResult`. Over HTTP the server has already taken the input.
    @discardableResult
    public func sendInput(text: String? = nil, keys: [TerminalAllowedKey]? = nil) async throws -> Bool {
        try await sendInput(id: UUID(), text: text, keys: keys)
    }

    private func sendInput(id: UUID, text: String?, keys: [TerminalAllowedKey]?) async throws -> Bool {
        guard let paneId = activePaneId else { throw CancellationError() }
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
        // Strictly FIFO-serialize rapid keystrokes across async challenge/sign hops so key order is preserved,
        // and bind every enqueued input to `enqueuedGen`, `enqueuedPairingGen`, and `enqueuedEpoch` so
        // disconnect/reconnect or pairing switches cancel & discard stale sends.
        let previous = lastInputTask
        let sendTask = Task { [weak self] () throws -> Bool in
            if let previous {
                _ = await previous.value
            }
            try Task.checkCancellation()
            guard let self else { throw CancellationError() }
            return try await self.performOrderedSendInput(
                id: id,
                enqueuedGeneration: enqueuedGen,
                enqueuedPairingGeneration: enqueuedPairingGen,
                enqueuedBiometricEpoch: enqueuedEpoch,
                paneId: paneId,
                text: text,
                keys: keys
            )
        }
        activeInputTasks[id] = sendTask
        lastInputTask = Task {
            _ = try? await sendTask.value
        }
        defer {
            activeInputTasks.removeValue(forKey: id)
        }
        return try await sendTask.value
    }

    private func performOrderedSendInput(
        id: UUID,
        enqueuedGeneration: UInt64,
        enqueuedPairingGeneration: UInt64,
        enqueuedBiometricEpoch: UInt64?,
        paneId: String,
        text: String?,
        keys: [TerminalAllowedKey]?
    ) async throws -> Bool {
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
                // Before it goes out: the answer can be here before `sendText` is back.
                unansweredInputs.append(id)
                do {
                    try await currentWS.sendText(str)
                } catch {
                    unansweredInputs.removeAll { $0 == id }
                    throw error
                }
                return true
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
            return false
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
        var backoff = ReconnectBackoff(base: 0.8, factor: 1.8, cap: 8)
        var renewal = SessionRenewal()
        // Whatever ends the stream for good, nobody may wait for an unlocked connection that never comes.
        defer {
            if generation == myGen {
                hasEnded = true
                endUnlock(URLError(.networkConnectionLost))
            }
        }
        let streamPairingGen = await api.auth.currentPairingGeneration()
        guard isCurrent(myGen, paneId: paneId) else { return }
        activePairingGeneration = streamPairingGen

        while isCurrent(myGen, paneId: paneId) {
            guard await api.auth.currentPairingGeneration() == streamPairingGen else {
                onEvent(.disconnected(error: "Pairing changed."))
                return
            }
            var request: URLRequest
            isReplacingSocket = false
            let proof = nextProof
            nextProof = nil
            do {
                request = try await api.makeWebSocketRequest(
                    path: Self.socketPath(paneId),
                    queryItems: [
                        URLQueryItem(name: "format", value: format.rawValue),
                        URLQueryItem(name: "source", value: source.rawValue),
                        URLQueryItem(name: "lines", value: String(lines)),
                        URLQueryItem(name: "caps", value: DeskProtocolConstants.terminalDiffCapability),
                    ],
                    allowLocalUnlockHeader: true,
                    expectedPairingGeneration: streamPairingGen,
                    extraHeaders: proof?.headers ?? [:],
                    // The connection, and with it the unlock, lasts as long as this token.
                    forceRefreshSession: renewal.isDue || proof != nil
                )
                renewal.didPrepareRequest()
                request.setValue(
                    DeskProtocolConstants.terminalDiffCapability,
                    forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader
                )
            } catch {
                guard isCurrent(myGen, paneId: paneId) else { return }
                if let proof { endUnlock(error, with: proof) }
                onEvent(.disconnected(error: error.localizedDescription))
                guard ReconnectBackoff.isRetryable(error) else { return }
                try? await Task.sleep(for: .seconds(backoff.delayAfterFailure()))
                continue
            }

            let currentPairingGen = await api.auth.currentPairingGeneration()
            guard currentPairingGen == streamPairingGen,
                  isCurrent(myGen, paneId: paneId)
            else {
                return
            }
            // Unlocked while this request was being made: make another one, with the proof.
            if nextProof != nil { continue }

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

            var connectedAt: ContinuousClock.Instant?
            var diffBuffer = TerminalLineDiffBuffer()
            var resyncInFlight = false
            var retriesAtOnce = false
            while isCurrent(myGen, paneId: paneId) {
                do {
                    let msg = try await ws.receive()
                    guard isCurrent(myGen, paneId: paneId) else { break }
                    if connectedAt == nil {
                        connectedAt = .now
                        onEvent(.connected(paneId: paneId))
                        updateSize {
                            if proof != nil { $0.unlocked() }
                            return $0.connected()
                        }
                        if let proof {
                            onEvent(.unlocked(true))
                            endUnlock(nil, with: proof)
                        }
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
                                received(ok ? .accepted : .refused(err))
                                onEvent(.inputResult(ok: ok, error: err))
                            case .controlState(let state):
                                if state.paneId == paneId { updateSize { $0.received(state) } }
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
                    if isReplacingSocket {
                        // Not worth reporting either: an unlocked connection follows at once.
                        backoff.reset()
                        retriesAtOnce = true
                        break
                    }
                    if code == DeskCloseCode.localUnlockExpired {
                        activeTask = nil
                        activePaneId = nil
                        ws.close(code: 1000, reason: "local unlock required")
                        onEvent(.localUnlockRequired)
                        return
                    }
                    if code == DeskCloseCode.deviceRevoked {
                        activeTask = nil
                        activePaneId = nil
                        ws.close(code: 1000, reason: "device revoked")
                        onEvent(.disconnected(error: "Device revoked or expired"))
                        return
                    }
                    if code == DeskCloseCode.sessionExpired, renewal.sessionExpired() {
                        // As for the snapshot stream: not worth reporting.
                        backoff.reset()
                        retriesAtOnce = true
                        break
                    }
                    onEvent(.disconnected(error: error.localizedDescription))
                    break
                }
            }

            pingTask.cancel()
            // Otherwise `disconnect` closes the socket, after it gave the size back.
            guard isCurrent(myGen, paneId: paneId) else { break }
            ws.close(code: 1000, reason: "terminal reconnect")
            activeTask = nil
            lastSizeTask = nil
            updateSize {
                $0.disconnected()
                return nil
            }
            leaveInputsUnanswered()
            if let proof {
                if connectedAt == nil { endUnlock(URLError(.networkConnectionLost), with: proof) }
                onEvent(.unlocked(false))
            }

            let retryDelay = if retriesAtOnce {
                SessionRenewal.retrySeconds
            } else if renewal.isDue {
                backoff.delayAfterFailure()
            } else if let connectedAt {
                backoff.delayAfterDrop(connectedSeconds: connectedAt.duration(to: .now) / .seconds(1))
            } else {
                backoff.delayAfterFailure()
            }
            try? await Task.sleep(for: .seconds(retryDelay))
        }
    }
}
