import Foundation
import Observation

/// Lightweight live microphone & audio graph telemetry exposed by platform audio engines.
public struct AudioDuplexDiagnostics: Equatable, Sendable {
    public var inputRouteName: String
    public var inputSampleRate: Double
    public var inputChannelCount: Int
    public var voiceProcessingEnabled: Bool
    public var capturedFrames: Int
    public var isRunning: Bool
    public var lastAudioError: String?
    public var microphoneModeName: String?

    public init(
        inputRouteName: String = "",
        inputSampleRate: Double = 0,
        inputChannelCount: Int = 0,
        voiceProcessingEnabled: Bool = false,
        capturedFrames: Int = 0,
        isRunning: Bool = false,
        lastAudioError: String? = nil,
        microphoneModeName: String? = nil
    ) {
        self.inputRouteName = inputRouteName
        self.inputSampleRate = inputSampleRate
        self.inputChannelCount = inputChannelCount
        self.voiceProcessingEnabled = voiceProcessingEnabled
        self.capturedFrames = capturedFrames
        self.isRunning = isRunning
        self.lastAudioError = lastAudioError
        self.microphoneModeName = microphoneModeName
    }
}

/// Platform-agnostic full-duplex audio interface implemented by `IOSAudioDuplexEngine` on iOS,
/// `MacAudioDuplexEngine` on macOS, and mocked in `DeskCoreTests`.
public protocol AudioDuplexEngine: AnyObject, Sendable {
    func start(
        inputSampleRate: Int,
        onMicPCM16: @escaping @Sendable (Data, Float) -> Void,
        onInterruptionChanged: @escaping @Sendable (Bool) -> Void
    ) async throws
    func setMuted(_ muted: Bool)
    func setPlaybackVolume(_ volume: Double)
    func resumeIfNeeded()
    func resumeIfNeeded(force: Bool)
    func enqueuePlayback(pcm16: Data, sampleRate: Int)
    func flushPlaybackForBargeIn()
    /// The server left `speaking`: play any audio the jitter cushion is still holding now.
    func markPlaybackStreamEnded()
    /// Stops capture and playback. Must not block the caller on audio teardown; a `start` issued
    /// right after must still work (engines order teardown before the next start on their queue).
    func stop()
    func currentDiagnostics() -> AudioDuplexDiagnostics
    func setDiagnosticsHandler(_ handler: (@Sendable (AudioDuplexDiagnostics) -> Void)?)
    func setPlayoutDrainedHandler(_ handler: (@Sendable () -> Void)?)
    /// Called (off the main thread, never under the engine's own lock) each time audio the jitter
    /// cushion was holding is handed to the player, so Echo Guard's tail can start from there.
    func setPlaybackReleasedHandler(_ handler: (@Sendable () -> Void)?)
}

public extension AudioDuplexEngine {
    func setPlaybackVolume(_ volume: Double) {}
    func resumeIfNeeded() {}
    func resumeIfNeeded(force: Bool) { resumeIfNeeded() }
    func markPlaybackStreamEnded() {}
    func currentDiagnostics() -> AudioDuplexDiagnostics { AudioDuplexDiagnostics() }
    func setDiagnosticsHandler(_ handler: (@Sendable (AudioDuplexDiagnostics) -> Void)?) {}
    func setPlayoutDrainedHandler(_ handler: (@Sendable () -> Void)?) {}
    func setPlaybackReleasedHandler(_ handler: (@Sendable () -> Void)?) {}
}

/// Monotonic uptime clock in seconds (defaulting to `ProcessInfo.processInfo.systemUptime`),
/// immune to NTP/wall-clock jumps and injectable in `DeskCore` unit tests.
public typealias VoiceMonotonicClock = @Sendable () -> TimeInterval

/// Optional Lock Screen / Control Center metadata bridge implemented by `NowPlayingVoiceController` on iOS.
@MainActor
public protocol VoiceRemoteControlBridge: AnyObject {
    func update(
        active: Bool,
        targetLabel: String,
        statusText: String,
        muted: Bool,
        onToggleMute: @escaping @MainActor () -> Void,
        onHangUp: @escaping @MainActor () -> Void
    )
}

public enum VoiceControllerError: Error, LocalizedError, Equatable, Sendable {
    case localSpaceBlocked
    case busyNeedsTakeover(String)
    case noLiveTarget
    case missingTicket

    public var errorDescription: String? {
        switch self {
        case .localSpaceBlocked:
            return "Live Voice is disabled on private local Spaces. Their audio stays on the Mac."
        case .busyNeedsTakeover(let msg):
            return msg
        case .noLiveTarget:
            return "No eligible live Space is available for voice."
        case .missingTicket:
            return "Desk v2 did not return a voice session ticket."
        }
    }
}


/// Live Voice session state for the UI (main actor).
///
/// Per-buffer audio work lives in `VoiceAudioPump` (JND-113 C2-01): the main actor sees server
/// events in order and a coalesced sync at most 30 times a second. Observed properties are written
/// only when their value changes; pump-owned diagnostics no view reads are computed reads of the
/// pump and never notify observers (C2-10).
@MainActor
@Observable
public final class VoiceSessionController {
    public private(set) var isOpen: Bool = false {
        didSet { refreshMicLiveness() }
    }
    public private(set) var status: VoiceStatus = .off {
        didSet {
            guard !isApplyingServerEvent else { return }
            let next = status
            pump?.updateLink { $0.status = next }
        }
    }
    public private(set) var mode: VoiceMode = .live
    public private(set) var isMuted: Bool = false {
        didSet {
            if !isApplyingServerEvent {
                let next = isMuted
                pump?.updateLink { $0.isMuted = next }
            }
            refreshMicLiveness()
        }
    }
    public private(set) var playbackVolume: Double = DeskFeatureSettings.defaultLiveVoiceVolume
    public private(set) var speakReplies: Bool = true
    public var autoFollowSpace: Bool = false
    public var echoGuardEnabled: Bool = true {
        didSet {
            if !isApplyingServerEvent {
                let enabled = echoGuardEnabled
                pump?.updateLink { $0.echoGuardEnabled = enabled }
            }
            if !echoGuardEnabled {
                echoGuardTailTask?.cancel()
                echoGuardTailTask = nil
                isEchoGuardActive = false
                pump?.resetDTXPauseIfEchoGuard()
            } else if isOpen {
                let guardActive = shouldApplyEchoGuard(nowUptime: monotonicClock())
                isEchoGuardActive = guardActive
                if guardActive {
                    ensureEchoGuardTailWatcher()
                }
            }
        }
    }
    public var echoGuardTailInterval: TimeInterval = 0.45 {
        didSet {
            let tail = echoGuardTailInterval
            pump?.updateLink { $0.echoGuardTailInterval = tail }
        }
    }

    /// The voice the user picked for Gemini Live, from the next call on. `nil` is the server's own choice.
    public var preferredVoiceName: String?
    /// The voices the server offers, from the newest snapshot. A call only ever asks for one of these.
    @ObservationIgnored public var offeredVoiceNames: [String] = []
    /// How fast Gemini Live should talk, from the next call on. Works like `preferredVoiceName`.
    public var preferredSpeakingRate: String?
    @ObservationIgnored public var offeredSpeakingRates: [String] = []
    /// Told when the call hands work to an agent, and when an agent finishes.
    @ObservationIgnored var workHandler: ((SpaceProgressTracker.VoiceEvent) -> Void)?

    /// The call lost its connection and is getting a new one. The microphone stays open but is not sent.
    public private(set) var isReconnecting: Bool = false

    public internal(set) var activeSessionId: String? {
        didSet {
            guard !isApplyingServerEvent else { return }
            let sid = activeSessionId
            pump?.updateLink { $0.sessionId = sid }
        }
    }
    public private(set) var targetSpaceKey: String?
    public private(set) var targetLabel: String = "ATHENA"
    public private(set) var targetPaneId: String?
    public private(set) var engineStatus: VoiceEngineStatus = .standby {
        didSet {
            guard !isApplyingServerEvent else { return }
            let kind = engineStatus.engine
            pump?.updateLink { $0.engineKind = kind }
        }
    }
    public private(set) var detail: String = ""
    public internal(set) var errorMessage: String?
    public private(set) var busyTakeoverPending: Bool = false
    public private(set) var staleAgySpaceKey: String?
    public private(set) var staleAgySpaceLabel: String?
    /// Desk Server runs on this same Mac and `agy` uses the Mac's own mic and speakers: no AVAudioEngine, no mute.
    public private(set) var isDirectLocalAudio: Bool = false

    private var confirmQueue = VoiceConfirmQueue()
    /// Every card waiting for an answer, oldest first. Only `pendingConfirm` can be answered.
    public var pendingConfirms: [VoicePendingConfirm] { confirmQueue.cards }
    public var pendingConfirm: VoicePendingConfirm? { confirmQueue.first }
    public private(set) var transcriptLines: [VoiceLine] = []
    /// Meter bars, oldest first, published at most 30 times a second (`VoiceLevelMeter`).
    public private(set) var waveformBars: [Float] = VoiceLevelMeter.idleBars
    /// Latest published meter level. Not observed: no view reads it.
    public var currentLevel: Float { pump?.currentLevel ?? 0 }

    // Live microphone capture, playout & latency diagnostics (mirrored from the pump on sync).
    public private(set) var micFramesCaptured: Int = 0
    public private(set) var micFramesSent: Int = 0
    public private(set) var serverSupportsVoiceDTX: Bool = false {
        didSet {
            guard !isApplyingServerEvent else { return }
            let supported = serverSupportsVoiceDTX
            pump?.updateLink { $0.serverSupportsDTX = supported }
        }
    }
    /// DTX state lives in the pump; these reads are live and not observed (no view reads them).
    public var isDTXPaused: Bool { pump?.dtxSnapshot.isPaused ?? false }
    public var dtxPauseReason: VoiceDTXReason? { pump?.dtxSnapshot.pauseReason }
    public var dtxElidedFrames: Int { pump?.dtxSnapshot.elidedFrames ?? 0 }
    public var dtxBytesSaved: Int { pump?.dtxSnapshot.bytesSaved ?? 0 }
    public var voiceDTXEnabled: Bool = true {
        didSet {
            let enabled = voiceDTXEnabled
            pump?.updateLink { $0.voiceDTXEnabled = enabled }
        }
    }
    public var dtxSilenceThreshold: Float = VoiceUplinkDTX.defaultSilenceThreshold {
        didSet { pushDTXParameters() }
    }
    public var dtxSilenceHangoverInterval: TimeInterval = VoiceUplinkDTX.defaultSilenceHangoverInterval {
        didSet { pushDTXParameters() }
    }
    public var dtxPreRollFrameCount: Int = VoiceUplinkDTX.defaultPreRollFrameCount {
        didSet { pushDTXParameters() }
    }
    /// Quiet Standby (JND-146): this device itself keeps silence and background sound out of the call.
    public private(set) var quietStandbyEnabled = false
    private var isStandbyPaused = false
    /// Nothing is sent now, because nobody speaks. Echo Guard and Mute have their own states.
    public var isInStandby: Bool { quietStandbyEnabled && isStandbyPaused && isOpen && !isMuted && !isEchoGuardActive }
    /// Live pump reads, not observed (no view reads them).
    public var lastMicFrameAt: Date? { pump?.lastMicFrameAt }
    public var lastPlaybackReceivedAt: Date? { pump?.lastPlaybackReceivedAt }
    public private(set) var lastResponseLatencyMs: Int?
    /// `playout_drained` acks the socket accepted this session. Live pump read, not observed.
    public var playoutDrainedSentCount: Int { pump?.playoutDrainedSentCount ?? 0 }
    public private(set) var isEchoGuardActive: Bool = false
    public private(set) var isAudioPaused: Bool = false {
        didSet {
            let paused = isAudioPaused
            pump?.updateLink { $0.isAudioPaused = paused }
            refreshMicLiveness()
        }
    }
    public private(set) var isAutoRecoveringMic: Bool = false {
        didSet { refreshMicLiveness() }
    }
    public private(set) var autoMicRecoveryAttempts: Int = 0
    public var maxAutoMicRecoveries: Int = 2
    public private(set) var lastSendError: String? {
        didSet { refreshMicLiveness() }
    }
    public private(set) var micSilenceWarning: String? {
        didSet { refreshMicLiveness() }
    }
    public private(set) var audioDiagnostics: AudioDuplexDiagnostics = AudioDuplexDiagnostics()
    public var deadMicWatchdogInterval: Duration = .seconds(3)
    public var playoutDrainedDebounce: Duration = .milliseconds(250) {
        didSet {
            let debounce = playoutDrainedDebounce
            pump?.updateLink { $0.playoutDrainedDebounce = debounce }
        }
    }

    /// True when Live Voice is capturing and uploading recent microphone frames without error.
    ///
    /// Stored and written only when it flips (C2-03): on the first frame after a gap, when a blocking
    /// state changes (mute, pause, recovery, warning, send error), and from a timer that turns it off
    /// 3.5 s (monotonic) after the last frame. Views reading it no longer re-run per buffer.
    public private(set) var isMicLive: Bool = false

    private static let micLiveWindow: TimeInterval = 3.5

    static let disconnectedMessage =
        "Live Voice disconnected: The connection ended. Start Live Voice again to continue."

    let api: DeskAPIClient
    let wsFactory: DeskWebSocketFactory
    private let audioEngine: AudioDuplexEngine
    let monotonicClock: VoiceMonotonicClock
    let handoffSleep: @Sendable (TimeInterval) async throws -> Void
    public weak var remoteControlBridge: VoiceRemoteControlBridge?

    @ObservationIgnored private var sessionGeneration: UInt64 = 0
    /// True while a forwarded server event is applied. The pump already applied that event's link
    /// fields in wire order, so the mirrors must not push the main actor's (possibly older) copies back.
    @ObservationIgnored private var isApplyingServerEvent = false
    @ObservationIgnored private var wsTask: DeskWebSocketTaskProtocol?
    @ObservationIgnored private(set) var pump: VoiceAudioPump?
    @ObservationIgnored private let pumpRelay = VoicePumpRelay()
    @ObservationIgnored var handoff: VoiceHandoff
    @ObservationIgnored var handoffTimer: Task<Void, Never>?
    @ObservationIgnored var attemptTask: Task<Void, Never>?
    /// Why the last reconnect attempt failed, for the message if none succeeds.
    @ObservationIgnored var reconnectFailure: String?
    /// The voice this call asked for. A reconnect asks for the same one.
    @ObservationIgnored private(set) var callVoiceName: String?
    @ObservationIgnored private(set) var callSpeakingRate: String?
    /// Private Spaces of the newest snapshot (`Space.isVoiceSealed`).
    @ObservationIgnored private(set) var privateSpaceKeys: Set<String> = []
    /// A Space the user moved the call to while it was reconnecting.
    @ObservationIgnored private var targetChosenWhileAway: Space?
    @ObservationIgnored private var pumpEventTask: Task<Void, Never>?
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private var deadMicWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var echoGuardTailTask: Task<Void, Never>?
    @ObservationIgnored private var micLivenessTask: Task<Void, Never>?
    @ObservationIgnored private var listeningWatchdogBaselineUptime: TimeInterval?
    @ObservationIgnored private var sampleRateIn: Int = 16_000
    /// True from the start of a call, or the loss of its connection, until the server's next `ready`.
    @ObservationIgnored private var isAwaitingFirstReady = false
    /// The user's mute choice made while `isAwaitingFirstReady`; sent to the server once `ready` arrives.
    @ObservationIgnored private var pendingMute: Bool? {
        didSet {
            let next = pendingMute
            pump?.updateLink { $0.pendingMute = next }
        }
    }

    public convenience init(
        api: DeskAPIClient,
        wsFactory: DeskWebSocketFactory = URLSessionWebSocketFactory(),
        audioEngine: AudioDuplexEngine,
        monotonicClock: @escaping VoiceMonotonicClock = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.init(
            api: api,
            wsFactory: wsFactory,
            audioEngine: audioEngine,
            monotonicClock: monotonicClock,
            handoffTiming: VoiceHandoff.Timing(),
            handoffSleep: { try await Task.sleep(for: .seconds($0)) }
        )
    }

    init(
        api: DeskAPIClient,
        wsFactory: DeskWebSocketFactory,
        audioEngine: AudioDuplexEngine,
        monotonicClock: @escaping VoiceMonotonicClock,
        handoffTiming: VoiceHandoff.Timing,
        handoffSleep: @escaping @Sendable (TimeInterval) async throws -> Void
    ) {
        self.api = api
        self.wsFactory = wsFactory
        self.audioEngine = audioEngine
        self.monotonicClock = monotonicClock
        self.handoff = VoiceHandoff(timing: handoffTiming)
        self.handoffSleep = handoffSleep
    }

    // MARK: - Space Peek vs Voice Follow Helpers

    public func shouldShowMoveVoiceBanner(viewedSpace: Space?) -> Bool {
        guard isOpen, let viewedSpace else { return false }
        // No target yet (still connecting): there is nothing to move voice away from.
        guard let targetKey = targetSpaceKey, viewedSpace.spaceKey != targetKey else { return false }
        return viewedSpace.voiceEligibility.isSupported
    }

    public func handleViewedSpaceChanged(_ space: Space?) async {
        guard isOpen, autoFollowSpace, let space else { return }
        // Hard privacy rule: Auto-Follow NEVER switches Live Voice onto a `local: true` Space.
        guard !space.isVoiceSealed else { return }
        guard space.spaceKey != targetSpaceKey else { return }
        await switchTarget(to: space)
    }

    /// Defense-in-depth check called whenever a new snapshot arrives: if the active voice Space turns `local: true`, hang up immediately.
    public func enforceLocalPrivacyGuard(snapshot: DeskSnapshot) {
        privateSpaceKeys = Set(snapshot.spaces.lazy.filter(\.isVoiceSealed).map(\.spaceKey))
        guard isOpen, let key = targetSpaceKey else { return }
        if privateSpaceKeys.contains(key) {
            hangUp()
            errorMessage = VoiceControllerError.localSpaceBlocked.localizedDescription
        }
    }

    // MARK: - Lifecycle

    public func start(space: Space?, takeover: Bool = false) async {
        errorMessage = nil
        busyTakeoverPending = false
        staleAgySpaceKey = nil
        staleAgySpaceLabel = nil

        // Rejecting a new target must never leave an older call running behind a closed UI.
        if isOpen, let space, !space.voiceEligibility.isSupported {
            hangUp()
        }

        // HARD PRIVACY BOUNDARY: Never start Live Voice on a `local: true` Space.
        if let space, space.isVoiceSealed {
            errorMessage = VoiceControllerError.localSpaceBlocked.localizedDescription
            status = .error
            return
        }

        if let space, !space.voiceEligibility.isSupported {
            let eligibility = space.voiceEligibility
            if case .staleAgyBinary(let label) = eligibility {
                staleAgySpaceKey = space.spaceKey
                staleAgySpaceLabel = label
            }
            let presentation = VoiceErrorPresentation(title: eligibility.headline, message: eligibility.explanation)
            errorMessage = "\(presentation.title): \(presentation.message)"
            status = .error
            isOpen = false
            return
        }

        if isOpen {
            hangUp()
        }

        sessionGeneration &+= 1
        let myGen = sessionGeneration

        status = .connecting
        detail = "Starting Live Voice..."
        isOpen = true
        isDirectLocalAudio = false
        activeSessionId = nil
        isMuted = false
        isAwaitingFirstReady = true
        pendingMute = nil
        isAudioPaused = false
        isAutoRecoveringMic = false
        autoMicRecoveryAttempts = 0
        micFramesCaptured = 0
        micFramesSent = 0
        serverSupportsVoiceDTX = false
        lastResponseLatencyMs = nil
        isEchoGuardActive = false
        echoGuardTailTask?.cancel()
        echoGuardTailTask = nil
        listeningWatchdogBaselineUptime = nil
        lastSendError = nil
        micSilenceWarning = nil
        audioDiagnostics = AudioDuplexDiagnostics()
        callVoiceName = preferredVoiceName.flatMap { offeredVoiceNames.contains($0) ? $0 : nil }
        callSpeakingRate = preferredSpeakingRate.flatMap { offeredSpeakingRates.contains($0) ? $0 : nil }
        syncNowPlaying()

        var openedWS: DeskWebSocketTaskProtocol?

        do {
            let resp = try await api.startVoiceSession(
                mode: mode,
                spaceKey: space?.spaceKey,
                paneId: space?.primaryPaneId,
                speakReplies: speakReplies,
                takeover: takeover ? true : nil,
                capabilities: (voiceDTXEnabled ? [DeskProtocolConstants.voiceDTXCapability] : [])
                    + [DeskProtocolConstants.voiceDirectCapability, DeskProtocolConstants.voiceCompletionsCapability],
                voiceName: callVoiceName,
                speakingRate: callSpeakingRate
            )

            // Bail out cleanly if user hung up or restarted while awaiting /api/voice.
            guard sessionGeneration == myGen, isOpen else { return }

            if !resp.ok {
                let resolvedLabel = resp.spaceLabel ?? space?.label
                if resp.busy == true {
                    busyTakeoverPending = true
                    let presentation = friendlyVoiceError(
                        from: resp.error ?? "busy",
                        errorCode: resp.errorCode,
                        foundAgent: resp.foundAgent,
                        spaceLabel: resolvedLabel
                    )
                    errorMessage = "\(presentation.title): \(presentation.message)"
                    status = .off
                    isOpen = false
                    isMuted = false
                    isAwaitingFirstReady = false
                    pendingMute = nil
                    syncNowPlaying()
                    return
                }
                hangUp()
                let isStale = resp.staleAgyBinary == true
                    || resp.errorCode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "stale_agy_binary"
                if isStale {
                    staleAgySpaceKey = space?.spaceKey
                    staleAgySpaceLabel = resolvedLabel
                }
                let presentation = friendlyVoiceError(
                    from: resp.error,
                    errorCode: resp.errorCode,
                    foundAgent: resp.foundAgent,
                    spaceLabel: resolvedLabel
                )
                errorMessage = "\(presentation.title): \(presentation.message)"
                status = .error
                syncNowPlaying()
                return
            }

            guard let ticket = resp.ticket, !ticket.isEmpty else {
                throw VoiceControllerError.missingTicket
            }

            if let sid = resp.sessionId, !sid.isEmpty {
                activeSessionId = sid
            }

            if let target = resp.target {
                targetSpaceKey = target.spaceKey
                targetLabel = target.label
                targetPaneId = target.paneId
            } else if let space {
                targetSpaceKey = space.spaceKey
                targetLabel = space.label
                targetPaneId = space.primaryPaneId
            }

            if let eng = resp.engine {
                engineStatus = eng
            }
            isDirectLocalAudio = resp.audioTransport == .direct
            if isDirectLocalAudio, isMuted {
                // Desk cannot mute the Mac's own microphone in a direct call, so a call the user already
                // muted must not go live. The voice socket is not open yet, so nothing has been captured.
                hangUp()
                errorMessage = "Live Voice stopped: You muted before it connected, and this call uses the Mac's own microphone, which Desk cannot mute. Start Live Voice again, then press f6 in agy to mute."
                status = .error
                syncNowPlaying()
                return
            }
            if isDirectLocalAudio {
                pendingMute = nil
            }

            let wsRequest = try await makeVoiceSocketRequest(ticket: ticket)
            guard sessionGeneration == myGen, isOpen else { return }

            let ws = wsFactory.makeTask(with: wsRequest)
            openedWS = ws
            let sessionPump = openLink(ws)

            if isDirectLocalAudio {
                // `agy` already hears and speaks through this Mac: keep only the control and status socket.
                startPingLoop(sessionPump)
                sessionPump.startReceiveLoop()
                syncNowPlaying()
                return
            }

            // Subscribe to live audio route / VPIO / capture diagnostics and playout drain events before starting engine.
            audioEngine.setPlaybackVolume(playbackVolume)
            audioEngine.setDiagnosticsHandler { [weak self] diag in
                Task { @MainActor [weak self] in
                    guard let self, self.isOpen, self.sessionGeneration == myGen else { return }
                    if self.audioDiagnostics != diag {
                        self.audioDiagnostics = diag
                    }
                }
            }
            pumpRelay.current = sessionPump
            audioEngine.setPlayoutDrainedHandler { [pumpRelay] in
                pumpRelay.current?.handlePlayoutDrained()
            }
            audioEngine.setPlaybackReleasedHandler { [pumpRelay] in
                pumpRelay.current?.handlePlaybackReleased()
            }

            // Start native duplex audio capture & playback. Microphone buffers go from the engine's
            // tap thread straight into the pump: no main-actor hop per buffer.
            try await audioEngine.start(
                inputSampleRate: sampleRateIn,
                onMicPCM16: { [pumpRelay] pcmData, rms in
                    pumpRelay.current?.ingestMicFrame(pcm16: pcmData, rms: rms)
                },
                onInterruptionChanged: { [weak self] interrupted in
                    Task { @MainActor [weak self] in
                        self?.handleAudioInterruption(interrupted, generation: myGen)
                    }
                }
            )

            // If user hung up while audioEngine.start() was awaiting permission/setup, tear down only if no newer session took over.
            guard sessionGeneration == myGen, isOpen else {
                ws.close(code: 1000, reason: "cancelled while connecting")
                if !isOpen {
                    audioEngine.setDiagnosticsHandler(nil)
                    audioEngine.setPlayoutDrainedHandler(nil)
                    audioEngine.setPlaybackReleasedHandler(nil)
                    audioEngine.stop()
                }
                return
            }

            // Starting the engine clears its mute flag: put back a mute chosen while it was starting.
            audioEngine.setMuted(isMuted)
            audioDiagnostics = audioEngine.currentDiagnostics()
            sessionPump.startSendLoop()
            startPingLoop(sessionPump)
            sessionPump.startReceiveLoop()
            syncNowPlaying()
        } catch {
            openedWS?.close(code: 1000, reason: "start failed")
            if sessionGeneration == myGen {
                hangUp()
                let presentation = friendlyVoiceError(from: error.localizedDescription, spaceLabel: space?.label)
                errorMessage = "\(presentation.title): \(presentation.message)"
                status = .error
            } else if !isOpen {
                audioEngine.stop()
            }
        }
    }

    public func toggleMute() {
        guard isOpen else { return }
        setMuted(!isMuted)
    }

    public func setMuted(_ muted: Bool) {
        guard isOpen, !isDirectLocalAudio else { return }
        if isAwaitingFirstReady {
            // Still connecting: mute locally now and hold the command until `ready`. Status stays
            // `.connecting`, because the call is not listening yet either way.
            pendingMute = muted
            isMuted = muted
            audioEngine.setMuted(muted)
            syncNowPlaying()
            return
        }
        isMuted = muted
        if !muted {
            audioEngine.resumeIfNeeded()
        }
        audioEngine.setMuted(muted)
        if muted {
            deadMicWatchdogTask?.cancel()
            deadMicWatchdogTask = nil
            echoGuardTailTask?.cancel()
            echoGuardTailTask = nil
            pump?.resetBargeInCounter()
            isEchoGuardActive = false
            resetDTXPauseState()
            isAutoRecoveringMic = false
            status = .muted
        } else if status == .muted {
            status = .listening
            armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
        }
        sendCommand(.setMute(muted))
        syncNowPlaying()
    }

    public func triggerBargeIn() {
        guard isOpen else { return }
        let nowUptime = monotonicClock()
        if let pump {
            // Flushes the engine under the pump's lock, so no in-flight frame slips past the interrupt.
            pump.applyExplicitInterrupt(nowUptime: nowUptime)
        } else {
            audioEngine.flushPlaybackForBargeIn()
        }
        echoGuardTailTask?.cancel()
        echoGuardTailTask = nil
        isEchoGuardActive = false
        sendCommand(.bargeIn)
        if status == .speaking {
            status = .listening
            if !isMuted && !isAudioPaused {
                armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
            }
            syncNowPlaying()
        }
    }

    public func setEchoGuardEnabled(_ enabled: Bool) {
        echoGuardEnabled = enabled
        if isOpen && engineStatus.engine.hasEchoGuard {
            sendCommand(.setEchoGuard(enabled))
        }
    }

    public func setQuietStandby(_ enabled: Bool) {
        guard quietStandbyEnabled != enabled else { return }
        quietStandbyEnabled = enabled
        isStandbyPaused = false
        pump?.setStandbyGate(enabled ? VoiceStandbyGate() : nil)
    }

    public func resumeIfPaused() {
        guard isOpen else { return }
        let shouldForceRestart = isAudioPaused || micSilenceWarning != nil || isAutoRecoveringMic
        audioEngine.resumeIfNeeded(force: shouldForceRestart)
        if !isMuted {
            audioEngine.setMuted(false)
        }
        isAudioPaused = false
        isAutoRecoveringMic = false
        micSilenceWarning = nil
        listeningWatchdogBaselineUptime = monotonicClock()
        if status == .idleReset {
            status = .connecting
            detail = "Reconnecting voice..."
            sendCommand(.resume)
        } else {
            detail = "Restarting microphone..."
            armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
        }
        syncNowPlaying()
    }

    public func switchTarget(to space: Space) async {
        guard isOpen else { return }
        guard !space.isVoiceSealed else {
            errorMessage = VoiceControllerError.localSpaceBlocked.localizedDescription
            return
        }
        errorMessage = nil
        detail = "Moving voice to \(space.label)..."
        if isReconnecting {
            // The next connection opens on this Space, or moves there if it was already being opened.
            targetChosenWhileAway = space
            targetSpaceKey = space.spaceKey
            targetLabel = space.label
            targetPaneId = space.primaryPaneId
            syncNowPlaying()
            return
        }
        sendCommand(.setTarget(spaceKey: space.spaceKey, paneId: space.primaryPaneId))
    }

    public func setSpeakReplies(_ enabled: Bool) {
        speakReplies = enabled
        if isOpen {
            sendCommand(.setSpeakReplies(enabled))
        }
    }

    public func setPlaybackVolume(_ volume: Double) {
        let clamped = DeskFeatureSettings.clampedLiveVoiceVolume(volume)
        playbackVolume = clamped
        audioEngine.setPlaybackVolume(clamped)
    }

    /// Answers the shown card. A view passes the `confirmId` it drew, so that a tap never answers another card.
    public func resolvePendingConfirm(confirmId: String? = nil, approved: Bool) async {
        guard let entry = confirmQueue.take(confirmId: confirmId, approved: approved, now: monotonicClock()) else { return }
        let confirm = entry.confirm
        if isReconnecting || handoff.phase == .probing {
            // The answer must not vanish into a dead connection: send it on its own, and ask again if that fails.
            let sent = try? await api.confirmVoiceAction(confirmId: confirm.confirmId, approved: approved)
            if sent == nil, isOpen, !confirmQueue.putBack(entry, now: monotonicClock()) {
                appendTranscriptLine(role: .desk, text: "Your answer may not have arrived. Check the Space before asking again.")
            }
        } else if isOpen {
            if confirm.kind == .decision {
                sendCommand(.confirmDecision(confirmId: confirm.confirmId, approved: approved))
            } else {
                sendCommand(.confirmSend(confirmId: confirm.confirmId, approved: approved))
            }
        } else {
            _ = try? await api.confirmVoiceAction(confirmId: confirm.confirmId, approved: approved)
        }
    }

    private func queueConfirm(_ confirm: VoicePendingConfirm) {
        confirmQueue.add(confirm, now: monotonicClock())
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(VoiceConfirmQueue.lifetime))
            self?.dropExpiredConfirms()
        }
    }

    func dropExpiredConfirms() {
        if confirmQueue.dropExpired(now: monotonicClock()) {
            appendTranscriptLine(role: .desk, text: "Confirmation expired. Nothing was sent.")
        }
    }

    public func dismissBusyTakeover() {
        busyTakeoverPending = false
    }

    public func dismissStaleAgyPrompt() {
        let hadPrompt = staleAgySpaceKey != nil || staleAgySpaceLabel != nil
        staleAgySpaceKey = nil
        staleAgySpaceLabel = nil
        if hadPrompt, !isOpen {
            errorMessage = nil
            if status == .error {
                status = .off
                syncNowPlaying()
            }
        }
    }

    public func hangUp() {
        staleAgySpaceKey = nil
        staleAgySpaceLabel = nil
        sessionGeneration &+= 1
        handoff.reset()
        handoffTimer?.cancel()
        handoffTimer = nil
        attemptTask?.cancel()
        attemptTask = nil
        reconnectFailure = nil
        targetChosenWhileAway = nil
        isReconnecting = false
        pumpRelay.current = nil
        pump?.close()
        pump = nil
        pumpEventTask?.cancel()
        pumpEventTask = nil
        pingTask?.cancel()
        pingTask = nil
        deadMicWatchdogTask?.cancel()
        deadMicWatchdogTask = nil
        echoGuardTailTask?.cancel()
        echoGuardTailTask = nil
        micLivenessTask?.cancel()
        micLivenessTask = nil

        wsTask?.close(code: 1000, reason: "user hangup")
        wsTask = nil
        isDirectLocalAudio = false

        audioEngine.setDiagnosticsHandler(nil)
        audioEngine.setPlayoutDrainedHandler(nil)
        audioEngine.setPlaybackReleasedHandler(nil)
        // Returns at once: the engine tears its graph down on its own audio queue (C2-07).
        audioEngine.stop()
        isOpen = false
        activeSessionId = nil
        status = .off
        isMuted = false
        isAwaitingFirstReady = false
        pendingMute = nil
        isAudioPaused = false
        isAutoRecoveringMic = false
        autoMicRecoveryAttempts = 0
        detail = ""
        micFramesCaptured = 0
        micFramesSent = 0
        serverSupportsVoiceDTX = false
        lastResponseLatencyMs = nil
        isEchoGuardActive = false
        listeningWatchdogBaselineUptime = nil
        lastSendError = nil
        micSilenceWarning = nil
        audioDiagnostics = AudioDuplexDiagnostics()
        confirmQueue.clear()
        if waveformBars != VoiceLevelMeter.idleBars {
            waveformBars = VoiceLevelMeter.idleBars
        }
        syncNowPlaying()
    }

    // MARK: - Connection

    /// The WS upgrade request: `Sec-WebSocket-Protocol: desk-voice-v1, desk-ticket-<hex>`, opt-in
    /// voice-dtx-v1 capability negotiation, and NO `X-Desk-Local-Unlock` header.
    func makeVoiceSocketRequest(ticket: String) async throws -> URLRequest {
        let capabilities = voiceDTXEnabled ? DeskProtocolConstants.voiceDTXCapability : nil
        return try await api.makeWebSocketRequest(
            path: "/api/voicews",
            queryItems: capabilities.map { [URLQueryItem(name: "caps", value: $0)] } ?? [],
            voiceTicket: ticket,
            allowLocalUnlockHeader: false,
            extraHeaders: capabilities.map { [DeskProtocolConstants.capabilitiesHeader: $0] } ?? [:],
            // A connection cannot renew its token on the way, so it starts with one that has just been issued.
            forceRefreshSession: true
        )
    }

    /// Makes `ws` the call's connection. The caller starts the pump's loops.
    func openLink(_ ws: DeskWebSocketTaskProtocol) -> VoiceAudioPump {
        wsTask = ws
        let newPump = makePump(ws: ws)
        pump = newPump
        startPumpEventLoop(newPump, generation: sessionGeneration)
        ws.resume()
        return newPump
    }

    /// Leaves the current connection without a goodbye, which a dead one could not deliver. Its pump goes
    /// first, so none of its audio reaches the player afterwards.
    func closeLink() {
        pumpRelay.current = nil
        pump?.close()
        pump = nil
        pumpEventTask?.cancel()
        pumpEventTask = nil
        pingTask?.cancel()
        pingTask = nil
        wsTask?.abort()
        wsTask = nil
    }

    /// The connection is lost, the call is not: the audio engine keeps running, so the audio session and the
    /// microphone stay ours. Audio from before the gap is discarded in both directions.
    func dropLink() {
        closeLink()
        audioEngine.flushPlaybackForBargeIn()
        deadMicWatchdogTask?.cancel()
        deadMicWatchdogTask = nil
        echoGuardTailTask?.cancel()
        echoGuardTailTask = nil
        isEchoGuardActive = false
        isAutoRecoveringMic = false
        micFramesCaptured = 0
        micFramesSent = 0
        lastSendError = nil
        reconnectFailure = nil
        // The new session starts unmuted; the user's choice outranks that.
        isAwaitingFirstReady = true
        pendingMute = isMuted
        isReconnecting = true
        status = .connecting
        detail = "Network changed. Reconnecting..."
        syncNowPlaying()
    }

    func finishReconnect() {
        isReconnecting = false
        reconnectFailure = nil
        attemptTask = nil
        detail = "Reconnected"
        guard let pump else { return }
        pumpRelay.current = pump
        startPingLoop(pump)
    }

    // MARK: - Pump

    private func makePump(ws: DeskWebSocketTaskProtocol) -> VoiceAudioPump {
        var dtx = VoiceUplinkDTX()
        dtx.silenceThreshold = dtxSilenceThreshold
        dtx.silenceHangoverInterval = dtxSilenceHangoverInterval
        dtx.preRollFrameCount = dtxPreRollFrameCount
        dtx.standbyGate = quietStandbyEnabled ? VoiceStandbyGate() : nil
        isStandbyPaused = false
        let link = VoiceAudioPump.Link(
            status: status,
            engineKind: engineStatus.engine,
            isMuted: isMuted,
            pendingMute: pendingMute,
            isAudioPaused: isAudioPaused,
            echoGuardEnabled: echoGuardEnabled,
            echoGuardTailInterval: echoGuardTailInterval,
            serverSupportsDTX: serverSupportsVoiceDTX,
            voiceDTXEnabled: voiceDTXEnabled,
            sessionId: activeSessionId,
            playoutDrainedDebounce: playoutDrainedDebounce
        )
        return VoiceAudioPump(
            ws: ws,
            engine: audioEngine,
            link: link,
            dtx: dtx,
            sampleRate: sampleRateIn,
            clock: monotonicClock
        )
    }

    private func startPumpEventLoop(_ sessionPump: VoiceAudioPump, generation myGen: UInt64) {
        pumpEventTask?.cancel()
        let events = sessionPump.events
        pumpEventTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                guard self.pump === sessionPump, self.isOpen, self.sessionGeneration == myGen else { return }
                switch event {
                case .server(let serverEvent):
                    if self.acceptsWhileReconnecting(serverEvent) {
                        self.applyServerEvent(serverEvent)
                    }
                case .socketClosed(let code):
                    self.handleSocketClosed(code: code)
                case .sync:
                    self.applyPumpSync()
                }
            }
        }
    }

    /// Mirrors pump state into observed properties, writing only what changed.
    private func applyPumpSync() {
        guard let pump, isOpen else { return }
        let telemetry = pump.beginUISync(nowUptime: monotonicClock())

        let framesArrived = telemetry.micFramesCaptured > micFramesCaptured
        if micFramesCaptured != telemetry.micFramesCaptured {
            micFramesCaptured = telemetry.micFramesCaptured
        }
        if micFramesSent != telemetry.micFramesSent {
            micFramesSent = telemetry.micFramesSent
        }
        if lastResponseLatencyMs != telemetry.lastResponseLatencyMs {
            lastResponseLatencyMs = telemetry.lastResponseLatencyMs
        }
        if waveformBars != telemetry.waveformBars {
            waveformBars = telemetry.waveformBars
        }
        if isEchoGuardActive != telemetry.echoGuardActive {
            isEchoGuardActive = telemetry.echoGuardActive
        }
        if isStandbyPaused != telemetry.isInStandby {
            isStandbyPaused = telemetry.isInStandby
        }
        if telemetry.echoGuardActive {
            ensureEchoGuardTailWatcher()
        }
        if framesArrived {
            handleMicFramesArrived()
        }
        if lastSendError != telemetry.lastSendError {
            let hadError = lastSendError != nil
            lastSendError = telemetry.lastSendError
            if let err = telemetry.lastSendError {
                detail = "Mic upload failed: \(err)"
            } else if hadError, detail.hasPrefix("Mic upload failed:"), micSilenceWarning == nil {
                detail = status == .listening ? "Listening" : ""
            }
        }
        refreshMicLiveness()
    }

    /// Microphone frames reached the pump since the last sync: clear paused / recovering / warning states.
    private func handleMicFramesArrived() {
        if isAudioPaused {
            isAudioPaused = false
            armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
        }
        if isAutoRecoveringMic {
            isAutoRecoveringMic = false
            if status == .listening || status == .ready {
                detail = "Listening"
            }
        }
        if micSilenceWarning != nil {
            micSilenceWarning = nil
            if status == .listening || status == .ready {
                detail = "Listening"
            }
        }
    }

    /// Recomputes `isMicLive` and writes it only when it flips. Also tells the pump whether the next
    /// microphone frame should reach the main actor at once (when the mic is not currently live).
    func refreshMicLiveness() {
        var fresh = false
        if let lastFrame = pump?.lastMicFrameUptime {
            let elapsed = monotonicClock() - lastFrame
            fresh = elapsed >= 0 && elapsed < Self.micLiveWindow
        }
        let live = isOpen && !isMuted && !isAudioPaused && !isAutoRecoveringMic
            && micSilenceWarning == nil && lastSendError == nil && fresh
        if isMicLive != live {
            isMicLive = live
        }
        pump?.setWantsFrameArrivalNotice(
            !fresh || isAudioPaused || isAutoRecoveringMic || micSilenceWarning != nil
        )
        if live {
            ensureMicLivenessTimer()
        }
    }

    /// While the mic is live, wakes when the last frame would age past the live window.
    private func ensureMicLivenessTimer() {
        guard micLivenessTask == nil else { return }
        let myGen = sessionGeneration
        var wait = Self.micLiveWindow
        if let lastFrame = pump?.lastMicFrameUptime {
            wait = lastFrame + Self.micLiveWindow - monotonicClock()
        }
        let delay = max(0.25, wait)
        micLivenessTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isOpen, self.sessionGeneration == myGen else { return }
            self.micLivenessTask = nil
            self.refreshMicLiveness()
        }
    }

    private func pushDTXParameters() {
        pump?.updateDTXParameters(
            threshold: dtxSilenceThreshold,
            hangover: dtxSilenceHangoverInterval,
            preRollFrames: dtxPreRollFrameCount
        )
    }

    private func resetDTXPauseState() {
        pump?.resetDTXPauseState()
    }

    // MARK: - Echo Guard

    private func shouldApplyEchoGuard(nowUptime: TimeInterval) -> Bool {
        pump?.echoGuardActive(nowUptime: nowUptime) ?? false
    }

    /// One long-lived watcher per active guard period (not a task per playback frame): sleeps until
    /// the playback tail would end, re-checks, and stops once the guard is off.
    private func ensureEchoGuardTailWatcher() {
        guard echoGuardTailTask == nil, isOpen else { return }
        let myGen = sessionGeneration
        echoGuardTailTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isOpen, self.sessionGeneration == myGen else { return }
                let tail = max(0.05, self.echoGuardTailInterval + 0.03)
                var wait = tail
                if let deadline = self.pump?.echoGuardTailDeadline() {
                    wait = min(tail, max(0.05, deadline - self.monotonicClock() + 0.03))
                }
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, self.isOpen, self.sessionGeneration == myGen else { return }
                let active = self.shouldApplyEchoGuard(nowUptime: self.monotonicClock())
                if self.isEchoGuardActive != active {
                    self.isEchoGuardActive = active
                }
                if !active {
                    self.echoGuardTailTask = nil
                    return
                }
            }
        }
    }

    // MARK: - Audio interruptions

    private func handleAudioInterruption(_ interrupted: Bool, generation myGen: UInt64) {
        guard isOpen, sessionGeneration == myGen else { return }
        audioDiagnostics = audioEngine.currentDiagnostics()
        if interrupted {
            isAudioPaused = true
            isAutoRecoveringMic = false
            deadMicWatchdogTask?.cancel()
            deadMicWatchdogTask = nil
            echoGuardTailTask?.cancel()
            echoGuardTailTask = nil
            isEchoGuardActive = false
            resetDTXPauseState()
            let diagErr = audioDiagnostics.lastAudioError
            let msg = (diagErr?.isEmpty == false)
                ? "Mic paused: \(diagErr!)"
                : "Audio paused (interrupted - tap Resume)"
            micSilenceWarning = msg
            detail = msg
            syncNowPlaying()
        } else {
            isAudioPaused = false
            audioEngine.setMuted(isMuted)
            micSilenceWarning = nil
            if !isMuted && status != .idleReset {
                if !isAutoRecoveringMic {
                    detail = "Listening"
                }
                listeningWatchdogBaselineUptime = monotonicClock()
                armDeadMicWatchdogIfNeeded(generation: myGen)
            }
            syncNowPlaying()
        }
    }

    // MARK: - Watchdog & ping

    private func armDeadMicWatchdogIfNeeded(generation myGen: UInt64) {
        deadMicWatchdogTask?.cancel()
        deadMicWatchdogTask = nil

        guard isOpen,
              sessionGeneration == myGen,
              !isMuted,
              !isAudioPaused,
              !isDirectLocalAudio,
              (status == .listening || status == .ready)
        else {
            return
        }

        let baseline = monotonicClock()
        listeningWatchdogBaselineUptime = baseline
        let thresholdDuration = deadMicWatchdogInterval
        let thresholdSeconds = Double(thresholdDuration.components.seconds)
            + Double(thresholdDuration.components.attoseconds) / 1e18
        let pollInterval = thresholdDuration / 2

        deadMicWatchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: pollInterval)
                guard !Task.isCancelled, let self else { return }
                guard self.isOpen,
                      self.sessionGeneration == myGen,
                      !self.isMuted,
                      !self.isAudioPaused,
                      (self.status == .listening || self.status == .ready)
                else {
                    return
                }

                let nowUptime = self.monotonicClock()
                let refBaseline = self.listeningWatchdogBaselineUptime ?? baseline
                let lastFrame = self.pump?.lastMicFrameUptime
                let newestRef = max(lastFrame ?? -TimeInterval.greatestFiniteMagnitude, refBaseline)
                if (nowUptime - newestRef) >= thresholdSeconds {
                    if self.autoMicRecoveryAttempts < self.maxAutoMicRecoveries {
                        self.autoMicRecoveryAttempts += 1
                        self.isAutoRecoveringMic = true
                        self.detail = "Reconnecting microphone..."
                        self.listeningWatchdogBaselineUptime = nowUptime
                        self.audioEngine.resumeIfNeeded(force: true)
                    } else {
                        self.isAutoRecoveringMic = false
                        let diag = self.audioEngine.currentDiagnostics()
                        self.audioDiagnostics = diag
                        let warning: String
                        if let audioErr = diag.lastAudioError, !audioErr.isEmpty {
                            warning = "No mic audio: \(audioErr)"
                        } else if !diag.inputRouteName.isEmpty {
                            warning = "No mic frames from \(diag.inputRouteName). Check Bluetooth or tap Resume."
                        } else {
                            warning = "No microphone frames captured. Check audio route or tap Resume."
                        }
                        if self.micSilenceWarning != warning {
                            self.micSilenceWarning = warning
                            self.detail = warning
                        }
                    }
                } else {
                    self.refreshMicLiveness()
                }
            }
        }
    }

    private func startPingLoop(_ linkPump: VoiceAudioPump) {
        pingTask?.cancel()
        pingTask = Task { [weak self, weak linkPump] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(18))
                guard !Task.isCancelled else { break }
                guard let self, self.isOpen, let linkPump, self.pump === linkPump else { break }
                // With no uplink audio, `keepalive` (unlike `ping`) keeps the server's idle reset from hanging up.
                self.sendCommand(self.isDirectLocalAudio ? .keepalive : .ping(id: self.handoff.nextPingId()))
            }
        }
    }

    // MARK: - Server events (forwarded by the pump in wire order)

    /// Applies the UI side of a server event. The pump has already applied its own side (status
    /// mirror, speech timing, playback flushes, meter levels) when it received the message.
    private func applyServerEvent(_ event: VoiceServerEvent) {
        isApplyingServerEvent = true
        defer { isApplyingServerEvent = false }
        switch event {
        case .ready(let sessionId, let mode, let serverMuted, let speakReplies, let spaceKey, let label, let paneId, let engine, _, let capabilities):
            if let spaceKey, privateSpaceKeys.contains(spaceKey) {
                endCall(message: VoiceControllerError.localSpaceBlocked.localizedDescription)
                return
            }
            let handoffEffects = isDirectLocalAudio
                ? []
                : handoff.sessionReady(sessionId: sessionId, now: monotonicClock())
            let isResumed = handoffEffects.contains(.resumed)
            if !sessionId.isEmpty {
                self.activeSessionId = sessionId
            }
            // A mute chosen while connecting outranks the server's starting value.
            let muted = pendingMute ?? serverMuted
            isAwaitingFirstReady = false
            pendingMute = nil
            self.serverSupportsVoiceDTX = capabilities.contains(DeskProtocolConstants.voiceDTXCapability)
            self.mode = mode
            self.isMuted = muted
            if !isResumed {
                self.speakReplies = speakReplies
            }
            self.targetSpaceKey = spaceKey
            self.targetLabel = label
            self.targetPaneId = paneId
            self.engineStatus = engine
            self.status = muted ? .muted : .listening
            self.detail = engine.engine == .nativeCli ? "Live CLI Voice connected" : "Connected"
            self.audioEngine.setMuted(muted)
            if isResumed || muted != serverMuted {
                sendCommand(.setMute(muted))
            }
            self.isEchoGuardActive = shouldApplyEchoGuard(nowUptime: monotonicClock())
            if engine.engine.hasEchoGuard {
                sendCommand(.setEchoGuard(echoGuardEnabled))
            }
            if isResumed {
                sendCommand(.setSpeakReplies(self.speakReplies))
                if let wanted = targetChosenWhileAway, wanted.spaceKey != spaceKey {
                    sendCommand(.setTarget(spaceKey: wanted.spaceKey, paneId: wanted.primaryPaneId))
                }
            }
            targetChosenWhileAway = nil
            perform(handoffEffects)
            if !muted {
                armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
            }
            syncNowPlaying()

        case .state(let nextState, let detail, _):
            let nowUptime = monotonicClock()
            self.status = nextState
            if let detail { self.detail = detail }
            if nextState == .idleReset || nextState == .off || nextState == .error {
                // A paused call has nothing to keep going. The `ready` after Resume starts it again.
                handoff.reset()
                perform([.stopTimer, .releaseUplink])
                deadMicWatchdogTask?.cancel()
                deadMicWatchdogTask = nil
                echoGuardTailTask?.cancel()
                echoGuardTailTask = nil
                isEchoGuardActive = false
                isAutoRecoveringMic = false
            } else if (nextState == .listening || nextState == .ready) && !isMuted && !isAudioPaused {
                let guardActive = shouldApplyEchoGuard(nowUptime: nowUptime)
                isEchoGuardActive = guardActive
                if guardActive {
                    ensureEchoGuardTailWatcher()
                }
                armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
            } else {
                isEchoGuardActive = shouldApplyEchoGuard(nowUptime: nowUptime)
                isAutoRecoveringMic = false
                deadMicWatchdogTask?.cancel()
                deadMicWatchdogTask = nil
            }
            syncNowPlaying()

        case .level:
            // Handled by the pump's meter; never forwarded.
            break

        case .bargeInAck:
            // The pump already flushed playback and forgot the turn.
            echoGuardTailTask?.cancel()
            echoGuardTailTask = nil
            isEchoGuardActive = false
            if status == .speaking {
                status = .listening
                if !isMuted && !isAudioPaused {
                    armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
                }
                syncNowPlaying()
            }

        case .transcript(let role, let text, _):
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            appendTranscriptLine(role: role, text: clean)

        case .feedReply(_, let label, _, let spokenText):
            appendTranscriptLine(role: .desk, text: "[\(label)] \(spokenText)")

        case .speakFallback(let text, _):
            appendTranscriptLine(role: .assistant, text: text)

        case .confirmDecision(let confirm), .confirmSend(let confirm):
            queueConfirm(confirm)

        case .decisionResult(let ok, let cancelled, _, _, let error):
            if let error, !ok {
                self.errorMessage = "Voice confirmation failed: The request could not be completed. Try again."
            } else if cancelled == true {
                appendTranscriptLine(role: .desk, text: "Decision cancelled.")
            } else if ok {
                appendTranscriptLine(role: .desk, text: "Decision recorded.")
            }

        case .actionResult(let action, let delivered, let cancelled, let label, let error):
            let isTask = action == "dispatch_work"
            if error != nil, delivered != true {
                // "Try again" would be wrong for a task: an unconfirmed one may have arrived.
                self.errorMessage = isTask
                    ? "The task may not have started. Check the Space before asking again."
                    : "Voice action failed: The request could not be completed. Try again."
            } else if cancelled == true {
                appendTranscriptLine(role: .desk, text: isTask ? "Task cancelled." : "\(action) cancelled.")
            } else if delivered == true {
                appendTranscriptLine(role: .desk, text: "Delivered to \(label ?? targetLabel).")
                if action == "dispatch_work" { workHandler?(.dispatched(label: label ?? targetLabel)) }
            }

        case .agentCompletion(let completion):
            // Work this call handed over is also announced with `speak_fallback`, so no transcript line here.
            workHandler?(.finished(completion))

        case .target(let spaceKey, let label, let paneId):
            self.targetSpaceKey = spaceKey
            self.targetLabel = label
            self.targetPaneId = paneId
            self.detail = "Connected to \(label)"
            syncNowPlaying()

        case .mode(let mode):
            self.mode = mode

        case .mute(let muted):
            self.isMuted = muted
            self.audioEngine.setMuted(muted)
            self.status = muted ? .muted : .listening
            if muted {
                deadMicWatchdogTask?.cancel()
                deadMicWatchdogTask = nil
            } else {
                armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
            }
            syncNowPlaying()

        case .speakReplies(let enabled):
            self.speakReplies = enabled

        case .echoGuard(let enabled):
            self.echoGuardEnabled = enabled

        case .pong(let id):
            perform(handoff.pong(id: id))

        case .error(let code, let message):
            let normalizedCode = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let presentation = friendlyVoiceError(from: message, errorCode: code, spaceLabel: targetLabel)
            if normalizedCode == "stale_agy_binary" {
                let staleKey = targetSpaceKey
                let staleLabel = targetLabel
                hangUp()
                self.staleAgySpaceKey = staleKey
                self.staleAgySpaceLabel = staleLabel
                self.errorMessage = "\(presentation.title): \(presentation.message)"
                self.status = .error
                syncNowPlaying()
            } else if normalizedCode == "local_space_blocked" {
                hangUp()
                self.errorMessage = presentation.message
            } else {
                self.errorMessage = "\(presentation.title): \(presentation.message)"
            }
        }
    }

    private func handleSocketClosed(code: Int) {
        guard isOpen else { return }
        guard handoff.phase == .off else {
            perform(handoff.socketClosed(code: code, now: monotonicClock()))
            return
        }
        endCall(message: code == DeskCloseCode.sessionExpired
            ? "Live Voice session expired. Start Live Voice again to reconnect."
            : Self.disconnectedMessage)
    }

    func sendCommand(_ command: VoiceCommand) {
        guard let ws = wsTask,
              let data = try? command.encodeJSON(),
              let str = String(data: data, encoding: .utf8)
        else { return }
        Task {
            try? await ws.sendText(str)
        }
    }

    private func appendTranscriptLine(role: VoiceLineRole, text: String) {
        let line = VoiceLine(id: UUID().uuidString, role: role, text: text, at: Date().timeIntervalSince1970 * 1000)
        transcriptLines.append(line)
        if transcriptLines.count > 80 {
            transcriptLines.removeFirst(transcriptLines.count - 80)
        }
    }

    private func syncNowPlaying() {
        let statusLabel: String
        switch status {
        case .off: statusLabel = "Standby"
        case .connecting: statusLabel = "Connecting"
        case .ready, .listening: statusLabel = "Listening"
        case .thinking: statusLabel = "Thinking"
        case .speaking: statusLabel = "Speaking"
        case .muted: statusLabel = "Muted"
        case .idleReset: statusLabel = "Paused"
        case .error: statusLabel = "Error"
        }
        remoteControlBridge?.update(
            active: isOpen,
            targetLabel: targetLabel,
            statusText: statusLabel,
            muted: isMuted,
            onToggleMute: { [weak self] in
                self?.toggleMute()
            },
            onHangUp: { [weak self] in
                self?.hangUp()
            }
        )
    }
}
