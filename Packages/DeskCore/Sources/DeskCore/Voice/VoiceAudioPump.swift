import Foundation

/// The Live Voice audio pump: both audio directions, off the main thread (JND-113 C2-01).
///
/// One pump exists per voice session (one per socket). It owns everything that happens per audio
/// buffer or per socket message:
///
/// - **Uplink.** The engine's tap thread calls `ingestMicFrame` directly. The pump applies Echo
///   Guard, user-speech timing, cloud-engine barge-in, DTX and packing under its lock, appends to
///   the bounded send queue (drop-oldest at 12 audio frames) and wakes its single send loop.
/// - **Downlink.** Its receive loop runs on the global executor: unpack, the post-interrupt drop
///   window, response latency, loudness and the hand-off to `AudioDuplexEngine.enqueuePlayback`.
///   Server events that only affect the pump (`level`) never leave it; the rest are decoded
///   here and forwarded to the main actor in wire order through `events`.
/// - **Playout drained.** The engine's drained callback lands here; the 250 ms debounce runs here.
///
/// The main actor (`VoiceSessionController`) only sees coarse state: forwarded server events, and a
/// coalesced `.sync` event (at most 30 a second, sooner for a state flip) after which it reads
/// `beginUISync`. Facts the main actor owns (status, engine, mute, Echo Guard settings) are mirrored
/// into the pump with `updateLink`, so a stalled main thread never stalls audio.
///
/// Thread safety: every mutable field lives in `State`, touched only inside `lock`. Socket sends,
/// event yields and continuation resumes happen after the lock is released. Playback hand-off and
/// playback flushes are made *inside* the lock, so "drop-window check + enqueue" can never interleave
/// with "interrupt + flush" (a stale frame cannot slip past an Interrupt). Lock order is pump lock ->
/// engine lock only: engines never call back into the pump while holding their own lock.
final class VoiceAudioPump: @unchecked Sendable {
    /// Session facts owned by the main actor and mirrored here.
    struct Link: Sendable, Equatable {
        var status: VoiceStatus = .connecting
        var engineKind: VoiceEngineKind = .unconfigured
        var isMuted = false
        /// The user's mute choice made before the server's `ready`. It outranks the `muted` that `ready`
        /// carries, so no microphone frame slips out before the main actor has seen the event.
        var pendingMute: Bool?
        var isAudioPaused = false
        var echoGuardEnabled = true
        var echoGuardTailInterval: TimeInterval = 0.45
        var serverSupportsDTX = false
        var voiceDTXEnabled = true
        var sessionId: String?
        var playoutDrainedDebounce: Duration = .milliseconds(250)
    }

    enum Event: Sendable {
        /// A decoded server event, in wire order.
        case server(VoiceServerEvent)
        /// The socket failed or closed, with its close code (not sent after `close()`).
        case socketClosed(code: Int)
        /// UI-visible pump state changed: call `beginUISync`.
        case sync
    }

    /// What the main actor mirrors into observed properties on each `.sync`.
    struct Telemetry: Sendable, Equatable {
        var micFramesCaptured: Int
        var micFramesSent: Int
        var lastResponseLatencyMs: Int?
        var lastSendError: String?
        var waveformBars: [Float]
        var echoGuardActive: Bool
        var isInStandby: Bool
    }

    enum Outbound: Sendable {
        case audio(Data, echoGuarded: Bool)
        case control(String)

        var isAudio: Bool {
            if case .audio = self { return true }
            return false
        }

        var isEchoGuardedAudio: Bool {
            if case .audio(_, let guarded) = self { return guarded }
            return false
        }

        var isControl: Bool {
            if case .control = self { return true }
            return false
        }
    }

    static let maxPendingAudioFrames = 12
    /// While the uplink is held for a network probe: about a second of speech, oldest dropped first.
    static let maxHeldAudioFrames = 50
    /// How long after the received audio should have ended Echo Guard still waits for the player to say so.
    static let playoutEstimateGrace: TimeInterval = 0.6

    /// Speaking over a reply interrupts it. With Echo Guard on, the microphone may hear the reply itself, so
    /// only a loud voice close by counts; with it off (headphones), ordinary speech is enough.
    struct BargeInTrigger: Sendable, Equatable {
        let rmsThreshold: Float
        let consecutiveFrames: Int

        static let echoGuarded = BargeInTrigger(rmsThreshold: 0.55, consecutiveFrames: 8)
        static let unguarded = BargeInTrigger(rmsThreshold: 0.30, consecutiveFrames: 5)
    }
    static let explicitInterruptEchoGuardBypassInterval: TimeInterval = 1.5
    static let explicitInterruptPlaybackDropInterval: TimeInterval = 0.6
    static let userSpeechStartRMSThreshold: Float = 0.045
    static let userSpeechEndSilenceInterval: TimeInterval = 0.35
    static let uiSyncInterval: TimeInterval = 1.0 / 30.0

    private enum SyncState {
        case idle
        case scheduled(UInt64)
        case yielded
    }

    private struct State {
        var closed = false
        var link: Link
        var dtx: VoiceUplinkDTX
        var meter = VoiceLevelMeter()

        // Uplink
        var outbound: [Outbound] = []
        var isUplinkHeld = false
        /// Audio frames the queue may hold. Raised while the uplink is held, and until what it kept has gone
        /// out: otherwise the first frame after the release would push most of it out of the queue.
        var audioQueueLimit = VoiceAudioPump.maxPendingAudioFrames
        var sendWaiter: CheckedContinuation<Void, Never>?
        var micFramesCaptured = 0
        var micFramesSent = 0
        var lastMicFrameAt: Date?
        var lastMicFrameUptime: TimeInterval?
        var consecutiveBargeInFrames = 0
        var lastBargeInSentUptime: TimeInterval?
        var userSpeechActive = false
        var lastUserSpeechUptime: TimeInterval?
        var speechEndUptime: TimeInterval?
        var awaitingFirstResponseAudio = false
        var lastSendError: String?

        // Downlink
        var lastPlaybackReceivedAt: Date?
        var lastPlaybackReceivedUptime: TimeInterval?
        /// The last moment received audio is known to have reached the speaker: the engine released
        /// audio its jitter cushion held, or the player ran out of audio. The cushion delays playout
        /// by up to its hold limit, so Echo Guard's tail runs from the later of this and receipt.
        var lastPlayoutUptime: TimeInterval?
        /// When the audio received so far will have played, at the earliest.
        var playoutEndsUptime: TimeInterval?
        /// The newest stamp the server gave this turn's audio, sent back in `playout_drained`.
        var turn: VoiceTurnStamp?
        /// The server has sent all of this turn's audio, so an empty player means the turn has been heard.
        var isTurnAudioComplete = false
        var playbackDropUntilUptime: TimeInterval?
        var echoGuardBypassUntilUptime: TimeInterval?
        var hasUnackedPlaybackTurn = false
        var drainedDebounceToken: UInt64 = 0
        var drainedDebouncePending = false
        var playoutDrainedSentCount = 0
        var lastResponseLatencyMs: Int?

        // Main-actor sync
        var lastEchoGuardActive = false
        var wantsFrameArrivalNotice = true
        var syncState: SyncState = .idle
        var syncToken: UInt64 = 0
        var lastSyncUptime: TimeInterval = -1_000

        func echoGuardActive(nowUptime: TimeInterval) -> Bool {
            guard link.echoGuardEnabled, link.engineKind.hasEchoGuard else { return false }
            if let bypassUntil = echoGuardBypassUntilUptime, nowUptime < bypassUntil {
                return false
            }
            if link.status == .speaking {
                return true
            }
            if isReplyStillPlaying(nowUptime: nowUptime) {
                return true
            }
            if let anchor = echoGuardTailAnchor,
               (nowUptime - anchor) < link.echoGuardTailInterval
            {
                return true
            }
            return false
        }

        /// Gemini Live sends a reply faster than it plays. The server may say `listening` while this device
        /// is still speaking: an older server always does, a newer one when the network is slow.
        func isReplyStillPlaying(nowUptime: TimeInterval) -> Bool {
            guard link.engineKind == .geminiLive, hasUnackedPlaybackTurn, let endsAt = playoutEndsUptime else { return false }
            return nowUptime < endsAt + VoiceAudioPump.playoutEstimateGrace
        }

        /// Start of Echo Guard's playback tail: the later of the last frame's receipt and its known
        /// playout (`nil` when no playback is live this turn).
        var echoGuardTailAnchor: TimeInterval? {
            guard let received = lastPlaybackReceivedUptime else { return nil }
            return max(received, lastPlayoutUptime ?? received)
        }

        /// `burst` frames come at once, this one first: the words from before a standby ended. The queue
        /// takes all of them.
        mutating func enqueueAudio(_ packed: Data, echoGuarded: Bool, burst: Int = 1) {
            var audioCount = 0
            for item in outbound where item.isAudio {
                audioCount += 1
            }
            if !isUplinkHeld, audioCount < VoiceAudioPump.maxPendingAudioFrames {
                audioQueueLimit = VoiceAudioPump.maxPendingAudioFrames + (burst > 1 ? audioCount + burst : 0)
            }
            while audioCount >= audioQueueLimit,
                  let oldest = outbound.firstIndex(where: \.isAudio)
            {
                outbound.remove(at: oldest)
                audioCount -= 1
            }
            outbound.append(.audio(packed, echoGuarded: echoGuarded))
        }

        var isInStandby: Bool { dtx.standbyGate != nil && dtx.pauseReason == .silence }

        /// The send loop, if it sleeps and there is something it may send.
        mutating func takeSendWaiter() -> CheckedContinuation<Void, Never>? {
            guard closed || !isUplinkHeld else { return nil }
            let waiter = sendWaiter
            sendWaiter = nil
            return waiter
        }

        /// Moves Echo Guard's tail anchor to a playout moment. Ignored once the turn was forgotten
        /// (Interrupt, barge-in, idle reset), so a late engine signal cannot re-arm the guard.
        mutating func notePlayout(nowUptime: TimeInterval) {
            guard !closed, lastPlaybackReceivedUptime != nil else { return }
            lastPlayoutUptime = max(lastPlayoutUptime ?? nowUptime, nowUptime)
        }

        /// No audio of this turn is playing or will be acknowledged any more.
        mutating func clearPlayback() {
            lastPlaybackReceivedAt = nil
            lastPlaybackReceivedUptime = nil
            lastPlayoutUptime = nil
            playoutEndsUptime = nil
            isTurnAudioComplete = false
            drainedDebounceToken &+= 1
            drainedDebouncePending = false
            hasUnackedPlaybackTurn = false
        }

        /// The user interrupted, by button or by voice: open the mic past Echo Guard for 1.5 s, drop
        /// playback already on its way for 0.6 s, and discard queued echo-guarded audio.
        mutating func noteInterrupt(nowUptime: TimeInterval) {
            forgetPlaybackTurn()
            echoGuardBypassUntilUptime = nowUptime + VoiceAudioPump.explicitInterruptEchoGuardBypassInterval
            playbackDropUntilUptime = nowUptime + VoiceAudioPump.explicitInterruptPlaybackDropInterval
            outbound.removeAll { $0.isEchoGuardedAudio || $0.isControl }
            lastEchoGuardActive = false
        }

        /// Playback is over for this turn (barge-in, barge-in ack): forget it and its drained ack.
        mutating func forgetPlaybackTurn() {
            clearPlayback()
            consecutiveBargeInFrames = 0
            awaitingFirstResponseAudio = false
            speechEndUptime = nil
            dtx.resetPauseState()
        }
    }

    let events: AsyncStream<Event>

    private let lock = NSLock()
    private var state: State
    private let eventContinuation: AsyncStream<Event>.Continuation
    private let ws: DeskWebSocketTaskProtocol
    private let engine: AudioDuplexEngine
    private let clock: VoiceMonotonicClock
    private let uiClock: VoiceMonotonicClock
    private let sampleRate: Int
    /// Used only by the receive loop (one task), never concurrently.
    private let decoder = JSONDecoder()
    private var receiveTask: Task<Void, Never>?
    private var sendTask: Task<Void, Never>?

    /// - Parameters:
    ///   - clock: session clock for Echo Guard, speech timing, latency and DTX (injected by tests).
    ///   - uiClock: real monotonic clock for the meter and UI-sync throttles.
    init(
        ws: DeskWebSocketTaskProtocol,
        engine: AudioDuplexEngine,
        link: Link,
        dtx: VoiceUplinkDTX,
        sampleRate: Int,
        clock: @escaping VoiceMonotonicClock,
        uiClock: @escaping VoiceMonotonicClock = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.ws = ws
        self.engine = engine
        self.clock = clock
        self.uiClock = uiClock
        self.sampleRate = sampleRate
        self.state = State(link: link, dtx: dtx)
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self, bufferingPolicy: .unbounded)
        self.events = stream
        self.eventContinuation = continuation
    }

    deinit {
        eventContinuation.finish()
    }

    // MARK: - Lifecycle

    func startReceiveLoop() {
        let task = Task.detached(priority: .userInitiated) { [self] in
            await self.runReceiveLoop()
        }
        let cancelNow: Bool = lock.withLock {
            receiveTask = task
            return state.closed
        }
        if cancelNow { task.cancel() }
    }

    func startSendLoop() {
        let task = Task.detached(priority: .userInitiated) { [self] in
            await self.runSendLoop()
        }
        let cancelNow: Bool = lock.withLock {
            sendTask = task
            return state.closed
        }
        if cancelNow { task.cancel() }
    }

    /// Ends the session: drops queued audio, stops both loops and finishes `events`. Idempotent.
    func close() {
        let (waiter, tasks): (CheckedContinuation<Void, Never>?, [Task<Void, Never>]) = lock.withLock {
            state.closed = true
            state.outbound.removeAll()
            state.syncState = .idle
            let tasks = [receiveTask, sendTask].compactMap { $0 }
            receiveTask = nil
            sendTask = nil
            return (state.takeSendWaiter(), tasks)
        }
        waiter?.resume()
        tasks.forEach { $0.cancel() }
        eventContinuation.finish()
    }

    // MARK: - Main-actor interface

    func updateLink(_ change: (inout Link) -> Void) {
        lock.withLock { change(&state.link) }
    }

    func updateDTXParameters(threshold: Float, hangover: TimeInterval, preRollFrames: Int) {
        lock.withLock {
            state.dtx.silenceThreshold = threshold
            state.dtx.silenceHangoverInterval = hangover
            state.dtx.preRollFrameCount = preRollFrames
        }
    }

    func setStandbyGate(_ gate: VoiceStandbyGate?) {
        lock.withLock { state.dtx.standbyGate = gate }
    }

    /// The main actor wants to hear about the next microphone frame at once (mic not live, paused,
    /// recovering or warning), rather than at the throttled sync rate.
    func setWantsFrameArrivalNotice(_ wants: Bool) {
        lock.withLock { state.wantsFrameArrivalNotice = wants }
    }

    /// Called by the main actor on `.sync`: re-arms sync requests and returns the state to mirror.
    func beginUISync(nowUptime: TimeInterval) -> Telemetry {
        let uiNow = uiClock()
        return lock.withLock {
            state.syncState = .idle
            state.lastSyncUptime = uiNow
            let guardActive = state.echoGuardActive(nowUptime: nowUptime)
            state.lastEchoGuardActive = guardActive
            return Telemetry(
                micFramesCaptured: state.micFramesCaptured,
                micFramesSent: state.micFramesSent,
                lastResponseLatencyMs: state.lastResponseLatencyMs,
                lastSendError: state.lastSendError,
                waveformBars: state.meter.bars,
                echoGuardActive: guardActive,
                isInStandby: state.isInStandby
            )
        }
    }

    func echoGuardActive(nowUptime: TimeInterval) -> Bool {
        lock.withLock { state.echoGuardActive(nowUptime: nowUptime) }
    }

    /// When Echo Guard's playback tail ends (`nil` when no playback was received).
    func echoGuardTailDeadline() -> TimeInterval? {
        lock.withLock {
            state.echoGuardTailAnchor.map { $0 + state.link.echoGuardTailInterval }
        }
    }

    var micFramesCaptured: Int { lock.withLock { state.micFramesCaptured } }
    var lastMicFrameUptime: TimeInterval? { lock.withLock { state.lastMicFrameUptime } }
    var lastMicFrameAt: Date? { lock.withLock { state.lastMicFrameAt } }
    var lastPlaybackReceivedAt: Date? { lock.withLock { state.lastPlaybackReceivedAt } }
    var playoutDrainedSentCount: Int { lock.withLock { state.playoutDrainedSentCount } }
    var currentLevel: Float { lock.withLock { state.meter.currentLevel } }
    var dtxSnapshot: VoiceUplinkDTX { lock.withLock { state.dtx } }

    func resetDTXPauseState() {
        lock.withLock { state.dtx.resetPauseState() }
    }

    func resetDTXPauseIfEchoGuard() {
        lock.withLock {
            if state.dtx.pauseReason == .echoGuard {
                state.dtx.resetPauseState()
            }
        }
    }

    func resetBargeInCounter() {
        lock.withLock { state.consecutiveBargeInFrames = 0 }
    }

    /// The user pressed Interrupt: stop treating playback as live, open the mic past Echo Guard for
    /// 1.5 s, drop in-flight playback for 0.6 s, and discard queued echo-guarded audio and controls.
    func applyExplicitInterrupt(nowUptime: TimeInterval) {
        lock.withLock {
            guard !state.closed else { return }
            engine.flushPlaybackForBargeIn()
            state.noteInterrupt(nowUptime: nowUptime)
        }
    }

    /// Keeps new microphone audio in a bounded buffer while the connection is being checked. Releasing
    /// sends what was kept; closing the pump discards it.
    func setUplinkHeld(_ held: Bool) {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            state.isUplinkHeld = held
            if held { state.audioQueueLimit = Self.maxHeldAudioFrames }
            return held ? nil : state.takeSendWaiter()
        }
        waiter?.resume()
    }

    // MARK: - Uplink (engine tap thread)

    func ingestMicFrame(pcm16: Data, rms: Float) {
        guard !pcm16.isEmpty else { return }
        DeskSignpost.interval(DeskSignpost.audioPump) {
            ingestMicFrameUnsignposted(pcm16: pcm16, rms: rms)
        }
    }

    private struct UplinkEffects {
        var waiter: CheckedContinuation<Void, Never>?
        var sendBargeIn = false
        var urgentSync = false
        var accepted = false
    }

    private func ingestMicFrameUnsignposted(pcm16: Data, rms: Float) {
        let now = Date()
        let nowUptime = clock()
        let uiNow = uiClock()
        let sampleRate = self.sampleRate

        let effects: UplinkEffects = lock.withLock {
            var fx = UplinkEffects()
            let status = state.link.status
            guard !state.closed, !state.link.isMuted,
                  status != .idleReset, status != .off, status != .error
            else { return fx }
            fx.accepted = true

            state.micFramesCaptured += 1
            state.lastMicFrameAt = now
            state.lastMicFrameUptime = nowUptime
            if state.wantsFrameArrivalNotice {
                state.wantsFrameArrivalNotice = false
                fx.urgentSync = true
            }

            let echoGuardActive = state.echoGuardActive(nowUptime: nowUptime)
            if echoGuardActive != state.lastEchoGuardActive {
                state.lastEchoGuardActive = echoGuardActive
                fx.urgentSync = true
            }

            if !echoGuardActive {
                state.meter.ingest(rms, nowUptime: uiNow)
                if status == .listening || status == .ready {
                    if rms >= Self.userSpeechStartRMSThreshold {
                        state.userSpeechActive = true
                        state.lastUserSpeechUptime = nowUptime
                        state.speechEndUptime = nil
                        state.awaitingFirstResponseAudio = false
                    } else if state.userSpeechActive,
                              let lastSpeech = state.lastUserSpeechUptime,
                              (nowUptime - lastSpeech) >= Self.userSpeechEndSilenceInterval
                    {
                        state.userSpeechActive = false
                        state.speechEndUptime = lastSpeech
                        state.awaitingFirstResponseAudio = true
                    }
                }
            }

            // Barge-in: `native_cli` never auto-interrupts from mic level (speaker echo and room noise
            // would wipe replies); other engines need several loud frames in a row (`BargeInTrigger`).
            let trigger: BargeInTrigger = state.link.echoGuardEnabled ? .echoGuarded : .unguarded
            if state.link.engineKind == .nativeCli {
                state.consecutiveBargeInFrames = 0
            } else if status == .speaking || state.isReplyStillPlaying(nowUptime: nowUptime), rms > trigger.rmsThreshold {
                state.consecutiveBargeInFrames += 1
                let canSend = state.lastBargeInSentUptime.map { (nowUptime - $0) > 0.6 } ?? true
                if state.consecutiveBargeInFrames >= trigger.consecutiveFrames, canSend {
                    state.lastBargeInSentUptime = nowUptime
                    engine.flushPlaybackForBargeIn()
                    state.noteInterrupt(nowUptime: nowUptime)
                    fx.sendBargeIn = true
                }
            } else {
                state.consecutiveBargeInFrames = 0
            }

            if state.link.serverSupportsDTX && state.link.voiceDTXEnabled {
                let wasInStandby = state.isInStandby
                let decision = state.dtx.processFrame(
                    pcm16: pcm16,
                    rms: rms,
                    sampleRate: sampleRate,
                    nowUptime: nowUptime,
                    echoGuardActive: echoGuardActive
                )
                if state.isInStandby != wasInStandby { fx.urgentSync = true }
                var enqueued = false
                if let command = decision.controlCommand {
                    if case .dtxPause(let reason, _) = command, reason == .echoGuard {
                        state.outbound.removeAll(where: \.isEchoGuardedAudio)
                    }
                    if let data = try? command.encodeJSON(), let json = String(data: data, encoding: .utf8) {
                        state.outbound.append(.control(json))
                        enqueued = true
                    }
                }
                for (index, raw) in decision.framesToSend.enumerated() {
                    guard let packed = try? AudioFrameCodec.pack(pcm16: raw, sampleRate: sampleRate) else { continue }
                    state.enqueueAudio(packed, echoGuarded: false, burst: decision.framesToSend.count - index)
                    enqueued = true
                }
                if enqueued { fx.waiter = state.takeSendWaiter() }
                return fx
            }

            // Legacy path (Desk Server <= 1.4.3, no `voice-dtx-v1`): while Echo Guard is active, send digital silence of the same length so the server's frame count stays
            // healthy and BlackHole never receives speaker echo or room noise.
            let outboundPCM16 = echoGuardActive ? Data(count: pcm16.count) : pcm16
            if let packed = try? AudioFrameCodec.pack(pcm16: outboundPCM16, sampleRate: sampleRate) {
                state.enqueueAudio(packed, echoGuarded: echoGuardActive)
                fx.waiter = state.takeSendWaiter()
            }
            return fx
        }

        guard effects.accepted else { return }
        effects.waiter?.resume()
        if effects.sendBargeIn {
            sendControlNow(.bargeIn)
        }
        requestUISync(urgent: effects.urgentSync)
    }

    // MARK: - Send loop

    private func runSendLoop() async {
        while let item = await nextOutbound() {
            switch item {
            case .audio(let data, _):
                do {
                    try await ws.sendData(data)
                    noteSendResult(audioSent: true, error: nil)
                } catch {
                    noteSendResult(audioSent: false, error: error)
                }
            case .control(let json):
                do {
                    try await ws.sendText(json)
                    noteSendResult(audioSent: false, error: nil)
                } catch {
                    noteSendResult(audioSent: false, error: error)
                }
            }
        }
    }

    private enum NextOutbound {
        case closed
        case item(Outbound)
        case wait
    }

    private func nextOutbound() async -> Outbound? {
        while true {
            let next: NextOutbound = lock.withLock {
                if state.closed || Task.isCancelled { return .closed }
                if !state.isUplinkHeld, !state.outbound.isEmpty { return .item(state.outbound.removeFirst()) }
                return .wait
            }
            switch next {
            case .closed:
                return nil
            case .item(let item):
                return item
            case .wait:
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    let resumeNow: Bool = lock.withLock {
                        if state.closed || (!state.isUplinkHeld && !state.outbound.isEmpty) { return true }
                        state.sendWaiter = cont
                        return false
                    }
                    if resumeNow { cont.resume() }
                }
            }
        }
    }

    private func noteSendResult(audioSent: Bool, error: Error?) {
        let message = error?.localizedDescription
        let changed: Bool = lock.withLock {
            guard !state.closed else { return false }
            if audioSent {
                state.micFramesSent += 1
            }
            if let message {
                let changed = state.lastSendError != message
                state.lastSendError = message
                return changed
            }
            if state.lastSendError != nil {
                state.lastSendError = nil
                return true
            }
            return false
        }
        requestUISync(urgent: changed)
    }

    /// Fire-and-forget control message, sent beside the audio queue (as `sendCommand` does).
    private func sendControlNow(_ command: VoiceCommand) {
        guard let data = try? command.encodeJSON(), let json = String(data: data, encoding: .utf8) else { return }
        let ws = self.ws
        Task.detached(priority: .userInitiated) {
            try? await ws.sendText(json)
        }
    }

    // MARK: - Downlink (receive loop)

    private func runReceiveLoop() async {
        while !Task.isCancelled {
            do {
                let message = try await ws.receive()
                guard !Task.isCancelled else { return }
                handleIncoming(message)
            } catch {
                guard !Task.isCancelled else { return }
                let isOpen: Bool = lock.withLock { !state.closed }
                if isOpen {
                    eventContinuation.yield(.socketClosed(code: ws.closeCodeValue))
                }
                return
            }
        }
    }

    func handleIncoming(_ message: WebSocketIncomingMessage) {
        DeskSignpost.interval(DeskSignpost.audioPump) {
            switch message {
            case .data(let frameData):
                handleDownlinkAudio(frameData)
            case .text(let json):
                handleServerText(json)
            }
        }
    }

    private func handleDownlinkAudio(_ frameData: Data) {
        guard let frame = try? AudioFrameCodec.unpack(frameData) else { return }
        let now = Date()
        let nowUptime = clock()
        let uiNow = uiClock()
        let rms = AudioFrameCodec.normalizedRMS(pcm16: frame.pcm16)

        let (accepted, urgent): (Bool, Bool) = lock.withLock {
            guard !state.closed else { return (false, false) }
            if let dropUntil = state.playbackDropUntilUptime, nowUptime < dropUntil {
                // Right after Interrupt: drop stale in-flight playback so old speaker audio never bleeds into the mic.
                return (false, false)
            }
            if state.awaitingFirstResponseAudio, let endUptime = state.speechEndUptime {
                let elapsed = max(0.0, nowUptime - endUptime)
                state.lastResponseLatencyMs = Int((elapsed * 1000.0).rounded())
                state.awaitingFirstResponseAudio = false
                state.speechEndUptime = nil
                state.userSpeechActive = false
                state.lastUserSpeechUptime = nil
            }
            state.drainedDebounceToken &+= 1
            state.drainedDebouncePending = false
            state.hasUnackedPlaybackTurn = true
            state.lastPlaybackReceivedAt = now
            state.lastPlaybackReceivedUptime = nowUptime
            let frameSeconds = Double(frame.pcm16.count / 2) / Double(max(1, frame.sampleRate))
            state.playoutEndsUptime = max(state.playoutEndsUptime ?? nowUptime, nowUptime) + frameSeconds
            var urgent = false
            let guardActive = state.echoGuardActive(nowUptime: nowUptime)
            if guardActive != state.lastEchoGuardActive {
                state.lastEchoGuardActive = guardActive
                urgent = true
            }
            state.meter.ingest(rms, nowUptime: uiNow)
            engine.enqueuePlayback(pcm16: frame.pcm16, sampleRate: frame.sampleRate)
            return (true, urgent)
        }
        guard accepted else { return }
        requestUISync(urgent: urgent)
    }

    private func handleServerText(_ json: String) {
        guard let data = json.data(using: .utf8),
              let event = try? decoder.decode(VoiceServerEvent.self, from: data)
        else { return }
        let nowUptime = clock()

        switch event {
        case .level(let level, _):
            let uiNow = uiClock()
            let published: Bool = lock.withLock {
                guard !state.closed else { return false }
                return state.meter.ingest(Float(max(0, min(1, level))), nowUptime: uiNow)
            }
            if published { requestUISync(urgent: false) }
            return

        case .ready(let sessionId, _, let muted, _, _, _, _, let engineStatus, _, let capabilities):
            lock.withLock {
                guard !state.closed else { return }
                if !sessionId.isEmpty { state.link.sessionId = sessionId }
                let effectiveMuted = state.link.pendingMute ?? muted
                state.link.isMuted = effectiveMuted
                state.link.status = effectiveMuted ? .muted : .listening
                state.link.engineKind = engineStatus.engine
                state.link.serverSupportsDTX = capabilities.contains(DeskProtocolConstants.voiceDTXCapability)
                state.dtx.resetPauseState()
            }

        case .target:
            lock.withLock { state.dtx.resetPauseState() }

        case .mute(let muted):
            lock.withLock {
                guard !state.closed else { return }
                state.link.isMuted = muted
                state.link.status = muted ? .muted : .listening
            }

        case .echoGuard(let enabled):
            lock.withLock {
                guard !state.closed else { return }
                state.link.echoGuardEnabled = enabled
            }

        case .state(let next, _, let turn):
            if let drainedJSON = applyServerState(next, turn: turn, nowUptime: nowUptime) {
                sendPlayoutDrained(drainedJSON)
            }

        case .bargeInAck:
            lock.withLock {
                guard !state.closed else { return }
                engine.flushPlaybackForBargeIn()
                state.forgetPlaybackTurn()
                state.lastEchoGuardActive = false
                if state.link.status == .speaking {
                    state.link.status = .listening
                }
            }

        default:
            break
        }

        guard lock.withLock({ !state.closed }) else { return }
        eventContinuation.yield(.server(event))
    }

    /// Pump-owned effects of a server `state` event, applied in wire order (before any later audio).
    /// Returns a `playout_drained` ack to send now when the server moved to `listening`/`ready` while
    /// a drained ack was waiting on its debounce, or reported a turn complete that has already played.
    private func applyServerState(_ next: VoiceStatus, turn: VoiceTurnStamp?, nowUptime: TimeInterval) -> String? {
        lock.withLock {
            guard !state.closed else { return nil }
            state.link.status = next
            if let turn, next == .speaking, turn != state.turn {
                // Same turn, newer stamp: its last audio frame came before this message.
                state.isTurnAudioComplete = turn.turnId == state.turn?.turnId
                state.turn = turn
                if state.isTurnAudioComplete {
                    engine.markPlaybackStreamEnded()
                    if !state.hasUnackedPlaybackTurn || state.drainedDebouncePending {
                        return takePlayoutDrainedLocked()
                    }
                }
            }
            if next == .idleReset {
                engine.flushPlaybackForBargeIn()
            }
            if next != .speaking {
                engine.markPlaybackStreamEnded()
            }
            if next == .thinking && !state.awaitingFirstResponseAudio {
                state.speechEndUptime = state.lastUserSpeechUptime ?? nowUptime
                state.awaitingFirstResponseAudio = true
                state.userSpeechActive = false
            }
            if next != .speaking {
                state.consecutiveBargeInFrames = 0
            }
            if next == .idleReset || next == .off || next == .error {
                state.clearPlayback()
                state.userSpeechActive = false
                state.lastUserSpeechUptime = nil
                state.speechEndUptime = nil
                state.awaitingFirstResponseAudio = false
                state.echoGuardBypassUntilUptime = nil
                state.playbackDropUntilUptime = nil
                state.lastEchoGuardActive = false
                state.dtx.resetPauseState()
                return nil
            }
            if (next == .listening || next == .ready),
               !state.link.isMuted, !state.link.isAudioPaused,
               state.drainedDebouncePending, state.hasUnackedPlaybackTurn
            {
                return takePlayoutDrainedLocked()
            }
            return nil
        }
    }

    // MARK: - Playback released

    /// The engine handed audio its jitter cushion was holding to the player. Echo Guard's tail now
    /// runs from this moment, so protection after real playout stays the full tail interval.
    /// Ignored once the turn was forgotten (Interrupt, barge-in ack, idle reset).
    func handlePlaybackReleased() {
        let nowUptime = clock()
        lock.withLock { state.notePlayout(nowUptime: nowUptime) }
    }

    // MARK: - Playout drained

    /// The engine's player ran out of scheduled audio. Acknowledge the turn to the server
    /// (`playout_drained`) at once, or after the debounce while more of the turn's audio may still come.
    func handlePlayoutDrained() {
        enum Action {
            case none
            case emit(String)
            case debounce(UInt64, Duration)
        }
        let nowUptime = clock()
        let action: Action = lock.withLock {
            // The player just finished the turn's audio: Echo Guard's tail runs from here.
            state.notePlayout(nowUptime: nowUptime)
            guard !state.closed, state.hasUnackedPlaybackTurn else { return .none }
            state.drainedDebounceToken &+= 1
            if state.link.status != .speaking || state.isTurnAudioComplete {
                return takePlayoutDrainedLocked().map(Action.emit) ?? .none
            }
            state.drainedDebouncePending = true
            return .debounce(state.drainedDebounceToken, state.link.playoutDrainedDebounce)
        }
        switch action {
        case .none:
            return
        case .emit(let json):
            sendPlayoutDrained(json)
        case .debounce(let token, let delay):
            Task.detached(priority: .userInitiated) { [weak self] in
                try? await Task.sleep(for: delay)
                self?.fireDrainedDebounce(token: token)
            }
        }
    }

    private func fireDrainedDebounce(token: UInt64) {
        let json: String? = lock.withLock {
            guard !state.closed,
                  state.drainedDebouncePending,
                  state.drainedDebounceToken == token,
                  state.hasUnackedPlaybackTurn
            else { return nil }
            return takePlayoutDrainedLocked()
        }
        if let json { sendPlayoutDrained(json) }
    }

    /// Must be called inside `lock`. Marks the turn acknowledged and returns the message to send.
    private func takePlayoutDrainedLocked() -> String? {
        state.hasUnackedPlaybackTurn = false
        state.playoutEndsUptime = nil
        state.drainedDebouncePending = false
        state.drainedDebounceToken &+= 1
        let ack = VoiceCommand.playoutDrained(sessionId: state.link.sessionId, turn: state.turn)
        guard let data = try? ack.encodeJSON() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Counts the ack once the socket accepted it, so the count never runs ahead of the wire.
    private func sendPlayoutDrained(_ json: String) {
        let ws = self.ws
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await ws.sendText(json)
                self?.notePlayoutDrainedSent()
            } catch {}
        }
    }

    private func notePlayoutDrainedSent() {
        lock.withLock {
            guard !state.closed else { return }
            state.playoutDrainedSentCount += 1
        }
    }

    // MARK: - Main-actor sync

    /// Asks the main actor to mirror pump state. Coalesced: at most one request outstanding, and at
    /// most one per `uiSyncInterval` unless `urgent` (a state flip the UI must show now).
    private func requestUISync(urgent: Bool) {
        enum Action {
            case none
            case yieldNow
            case yieldAfter(UInt64, TimeInterval)
        }
        let uiNow = uiClock()
        let action: Action = lock.withLock {
            guard !state.closed else { return .none }
            switch state.syncState {
            case .yielded:
                return .none
            case .scheduled:
                guard urgent else { return .none }
                state.syncState = .yielded
                return .yieldNow
            case .idle:
                let wait = state.lastSyncUptime + Self.uiSyncInterval - uiNow
                if urgent || wait <= 0 {
                    state.syncState = .yielded
                    return .yieldNow
                }
                state.syncToken &+= 1
                state.syncState = .scheduled(state.syncToken)
                return .yieldAfter(state.syncToken, wait)
            }
        }
        switch action {
        case .none:
            return
        case .yieldNow:
            eventContinuation.yield(.sync)
        case .yieldAfter(let token, let wait):
            Task.detached(priority: .userInitiated) { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                self?.fireScheduledSync(token: token)
            }
        }
    }

    private func fireScheduledSync(token: UInt64) {
        let shouldYield: Bool = lock.withLock {
            guard !state.closed, case .scheduled(let pending) = state.syncState, pending == token else { return false }
            state.syncState = .yielded
            return true
        }
        if shouldYield {
            eventContinuation.yield(.sync)
        }
    }
}
