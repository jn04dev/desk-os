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
    func stop()
    func currentDiagnostics() -> AudioDuplexDiagnostics
    func setDiagnosticsHandler(_ handler: (@Sendable (AudioDuplexDiagnostics) -> Void)?)
    func setPlayoutDrainedHandler(_ handler: (@Sendable () -> Void)?)
}

public extension AudioDuplexEngine {
    func setPlaybackVolume(_ volume: Double) {}
    func resumeIfNeeded() {}
    func resumeIfNeeded(force: Bool) { resumeIfNeeded() }
    func currentDiagnostics() -> AudioDuplexDiagnostics { AudioDuplexDiagnostics() }
    func setDiagnosticsHandler(_ handler: (@Sendable (AudioDuplexDiagnostics) -> Void)?) {}
    func setPlayoutDrainedHandler(_ handler: (@Sendable () -> Void)?) {}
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
            return "Live Voice is disabled on private local Spaces."
        case .busyNeedsTakeover(let msg):
            return msg
        case .noLiveTarget:
            return "No eligible live Space is available for voice."
        case .missingTicket:
            return "Desk v2 did not return a voice session ticket."
        }
    }
}

@MainActor
@Observable
public final class VoiceSessionController {
    public private(set) var isOpen: Bool = false
    public private(set) var status: VoiceStatus = .off
    public private(set) var mode: VoiceMode = .live
    public private(set) var isMuted: Bool = false
    public private(set) var playbackVolume: Double = DeskFeatureSettings.defaultLiveVoiceVolume
    public private(set) var speakReplies: Bool = true
    public var autoFollowSpace: Bool = false
    public var echoGuardEnabled: Bool = true {
        didSet {
            if !echoGuardEnabled {
                echoGuardTailTask?.cancel()
                echoGuardTailTask = nil
                isEchoGuardActive = false
                if dtxState.pauseReason == .echoGuard {
                    resetDTXPauseState()
                }
            } else if isOpen {
                let guardActive = shouldApplyEchoGuard(nowUptime: monotonicClock())
                isEchoGuardActive = guardActive
                if guardActive {
                    scheduleEchoGuardTailRefresh(generation: sessionGeneration)
                }
            }
        }
    }
    public var echoGuardTailInterval: TimeInterval = 0.45

    public private(set) var activeSessionId: String?
    public private(set) var targetSpaceKey: String?
    public private(set) var targetLabel: String = "ATHENA"
    public private(set) var targetPaneId: String?
    public private(set) var engineStatus: VoiceEngineStatus = .standby
    public private(set) var detail: String = ""
    public private(set) var errorMessage: String?
    public private(set) var busyTakeoverPending: Bool = false
    /// Desk Server runs on this same Mac and `agy` uses the Mac's own mic and speakers: no AVAudioEngine, no mute.
    public private(set) var isDirectLocalAudio: Bool = false

    public private(set) var pendingConfirm: VoicePendingConfirm?
    public private(set) var transcriptLines: [VoiceLine] = []
    public private(set) var waveformBars: [Float] = Array(repeating: 0.08, count: 24)
    public private(set) var currentLevel: Float = 0

    // Live microphone capture, playout & latency diagnostics
    public private(set) var micFramesCaptured: Int = 0
    public private(set) var micFramesSent: Int = 0
    public private(set) var serverSupportsVoiceDTX: Bool = false
    public private(set) var isDTXPaused: Bool = false
    public private(set) var dtxPauseReason: VoiceDTXReason?
    public private(set) var dtxElidedFrames: Int = 0
    public private(set) var dtxBytesSaved: Int = 0
    public var voiceDTXEnabled: Bool = true
    public var dtxSilenceThreshold: Float = VoiceUplinkDTX.defaultSilenceThreshold {
        didSet { dtxState.silenceThreshold = dtxSilenceThreshold }
    }
    public var dtxSilenceHangoverInterval: TimeInterval = VoiceUplinkDTX.defaultSilenceHangoverInterval {
        didSet { dtxState.silenceHangoverInterval = dtxSilenceHangoverInterval }
    }
    public var dtxPreRollFrameCount: Int = VoiceUplinkDTX.defaultPreRollFrameCount {
        didSet { dtxState.preRollFrameCount = dtxPreRollFrameCount }
    }
    public private(set) var lastMicFrameAt: Date?
    public private(set) var lastPlaybackReceivedAt: Date?
    public private(set) var lastResponseLatencyMs: Int?
    public private(set) var playoutDrainedSentCount: Int = 0
    public private(set) var isEchoGuardActive: Bool = false
    public private(set) var isAudioPaused: Bool = false
    public private(set) var isAutoRecoveringMic: Bool = false
    public private(set) var autoMicRecoveryAttempts: Int = 0
    public var maxAutoMicRecoveries: Int = 2
    public private(set) var lastSendError: String?
    public private(set) var micSilenceWarning: String?
    public private(set) var audioDiagnostics: AudioDuplexDiagnostics = AudioDuplexDiagnostics()
    public var deadMicWatchdogInterval: Duration = .seconds(3)
    public var playoutDrainedDebounce: Duration = .milliseconds(250)

    /// True when Live Voice is actively capturing and uploading recent microphone frames without error.
    /// Uses monotonic uptime so NTP/wall-clock steps never distort liveness checks.
    public var isMicLive: Bool {
        guard isOpen, !isMuted, !isAudioPaused, !isAutoRecoveringMic, micSilenceWarning == nil, lastSendError == nil,
              let lastUptime = lastMicFrameUptime
        else {
            return false
        }
        let elapsed = monotonicClock() - lastUptime
        return elapsed >= 0 && elapsed < 3.5
    }

    private static let maxPendingAudioFrames = 12
    private static let nonNativeBargeInRMSThreshold: Float = 0.55
    private static let nonNativeBargeInConsecutiveFrames = 8
    private static let explicitInterruptEchoGuardBypassInterval: TimeInterval = 1.5
    private static let explicitInterruptPlaybackDropInterval: TimeInterval = 0.6
    private static let userSpeechStartRMSThreshold: Float = 0.045
    private static let userSpeechEndSilenceInterval: TimeInterval = 0.35

    private let api: DeskAPIClient
    private let wsFactory: DeskWebSocketFactory
    private let audioEngine: AudioDuplexEngine
    private let monotonicClock: VoiceMonotonicClock
    public weak var remoteControlBridge: VoiceRemoteControlBridge?

    private let decoder = JSONDecoder()
    private var sessionGeneration: UInt64 = 0
    private var wsTask: DeskWebSocketTaskProtocol?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var audioSendTask: Task<Void, Never>?
    private var deadMicWatchdogTask: Task<Void, Never>?
    private var echoGuardTailTask: Task<Void, Never>?
    private var playoutDrainedTask: Task<Void, Never>?
    private enum OutboundVoiceFrame {
        case audio(data: Data, isEchoGuarded: Bool)
        case controlText(String)

        var isAudio: Bool {
            if case .audio = self { return true }
            return false
        }

        var isEchoGuardedAudio: Bool {
            if case .audio(_, let guarded) = self { return guarded }
            return false
        }

        var isControlText: Bool {
            if case .controlText = self { return true }
            return false
        }
    }

    private var pendingOutboundFrames: [OutboundVoiceFrame] = []
    private var dtxState = VoiceUplinkDTX()
    private var audioSendWaiter: CheckedContinuation<Void, Never>?
    private var lastMicFrameUptime: TimeInterval?
    private var lastPlaybackReceivedUptime: TimeInterval?
    private var listeningWatchdogBaselineUptime: TimeInterval?
    private var sampleRateIn: Int = 16_000
    private var lastBargeInSentUptime: TimeInterval?
    private var consecutiveBargeInFrames: Int = 0
    private var echoGuardBypassUntilUptime: TimeInterval?
    private var playbackDropUntilUptime: TimeInterval?
    private var userSpeechActive: Bool = false
    private var lastUserSpeechUptime: TimeInterval?
    private var speechEndUptime: TimeInterval?
    private var awaitingFirstResponseAudio: Bool = false
    private var hasUnackedPlaybackTurn: Bool = false

    public init(
        api: DeskAPIClient,
        wsFactory: DeskWebSocketFactory = URLSessionWebSocketFactory(),
        audioEngine: AudioDuplexEngine,
        monotonicClock: @escaping VoiceMonotonicClock = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.api = api
        self.wsFactory = wsFactory
        self.audioEngine = audioEngine
        self.monotonicClock = monotonicClock
    }

    // MARK: - Space Peek vs Voice Follow Helpers

    public func shouldShowMoveVoiceBanner(viewedSpace: Space?) -> Bool {
        guard isOpen, let viewedSpace else { return false }
        guard viewedSpace.spaceKey != targetSpaceKey else { return false }
        return !viewedSpace.isPrivateLocal
    }

    public func handleViewedSpaceChanged(_ space: Space?) async {
        guard isOpen, autoFollowSpace, let space else { return }
        // Hard privacy rule: Auto-Follow NEVER switches Live Voice onto a `local: true` Space.
        guard !space.isPrivateLocal else { return }
        guard space.spaceKey != targetSpaceKey else { return }
        await switchTarget(to: space)
    }

    /// Defense-in-depth check called whenever a new snapshot arrives: if the active voice Space turns `local: true`, hang up immediately.
    public func enforceLocalPrivacyGuard(snapshot: DeskSnapshot) {
        guard isOpen, let key = targetSpaceKey else { return }
        if let space = snapshot.spaces.first(where: { $0.spaceKey == key }), space.isPrivateLocal {
            hangUp()
            errorMessage = VoiceControllerError.localSpaceBlocked.localizedDescription
        }
    }

    // MARK: - Lifecycle

    public func start(space: Space?, takeover: Bool = false) async {
        errorMessage = nil
        busyTakeoverPending = false

        // HARD PRIVACY BOUNDARY: Never start Live Voice on a `local: true` Space.
        if let space, space.isPrivateLocal {
            errorMessage = VoiceControllerError.localSpaceBlocked.localizedDescription
            status = .error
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
        isAudioPaused = false
        isAutoRecoveringMic = false
        autoMicRecoveryAttempts = 0
        micFramesCaptured = 0
        micFramesSent = 0
        serverSupportsVoiceDTX = false
        resetDTXAll()
        lastMicFrameAt = nil
        lastMicFrameUptime = nil
        lastPlaybackReceivedAt = nil
        lastPlaybackReceivedUptime = nil
        lastResponseLatencyMs = nil
        playoutDrainedSentCount = 0
        isEchoGuardActive = false
        consecutiveBargeInFrames = 0
        echoGuardBypassUntilUptime = nil
        playbackDropUntilUptime = nil
        userSpeechActive = false
        lastUserSpeechUptime = nil
        speechEndUptime = nil
        awaitingFirstResponseAudio = false
        hasUnackedPlaybackTurn = false
        echoGuardTailTask?.cancel()
        echoGuardTailTask = nil
        playoutDrainedTask?.cancel()
        playoutDrainedTask = nil
        lastBargeInSentUptime = nil
        listeningWatchdogBaselineUptime = nil
        lastSendError = nil
        micSilenceWarning = nil
        audioDiagnostics = AudioDuplexDiagnostics()
        pendingOutboundFrames.removeAll()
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
                    + [DeskProtocolConstants.voiceDirectCapability]
            )

            // Bail out cleanly if user hung up or restarted while awaiting /api/voice.
            guard sessionGeneration == myGen, isOpen else { return }

            if !resp.ok {
                if resp.busy == true {
                    busyTakeoverPending = true
                    errorMessage = resp.error ?? "Live Voice is already active on another device."
                    status = .off
                    isOpen = false
                    syncNowPlaying()
                    return
                }
                throw DeskAPIError.forbidden(resp.error ?? "Could not start voice session.")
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

            // Build WS upgrade request with Sec-WebSocket-Protocol: desk-voice-v1, desk-ticket-<hex>,
            // opt-in voice-dtx-v1 capability negotiation, and NO X-Desk-Local-Unlock header.
            let advertisedCaps = voiceDTXEnabled ? [DeskProtocolConstants.voiceDTXCapability] : []
            let wsQueryItems: [URLQueryItem] = advertisedCaps.isEmpty
                ? []
                : [URLQueryItem(name: "caps", value: advertisedCaps.joined(separator: ","))]
            let wsExtraHeaders: [String: String] = advertisedCaps.isEmpty
                ? [:]
                : [DeskProtocolConstants.capabilitiesHeader: advertisedCaps.joined(separator: ",")]
            let wsRequest = try await api.makeWebSocketRequest(
                path: "/api/voicews",
                queryItems: wsQueryItems,
                voiceTicket: ticket,
                allowLocalUnlockHeader: false,
                extraHeaders: wsExtraHeaders
            )
            guard sessionGeneration == myGen, isOpen else { return }

            let ws = wsFactory.makeTask(with: wsRequest)
            openedWS = ws
            wsTask = ws
            ws.resume()

            if isDirectLocalAudio {
                // `agy` already hears and speaks through this Mac: keep only the control and status socket.
                startPingLoop(ws: ws, generation: myGen)
                startReceiveLoop(ws: ws, generation: myGen)
                syncNowPlaying()
                return
            }

            // Subscribe to live audio route / VPIO / capture diagnostics and playout drain events before starting engine.
            audioEngine.setPlaybackVolume(playbackVolume)
            audioEngine.setDiagnosticsHandler { [weak self] diag in
                Task { @MainActor [weak self] in
                    guard let self, self.isOpen, self.sessionGeneration == myGen else { return }
                    self.audioDiagnostics = diag
                }
            }
            audioEngine.setPlayoutDrainedHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handlePlayoutDrained(generation: myGen)
                }
            }

            // Start native duplex audio capture & playback
            try await audioEngine.start(
                inputSampleRate: sampleRateIn,
                onMicPCM16: { [weak self] pcmData, rms in
                    Task { @MainActor [weak self] in
                        self?.handleCapturedMicFrame(pcm16: pcmData, rms: rms, generation: myGen)
                    }
                },
                onInterruptionChanged: { [weak self] interrupted in
                    Task { @MainActor [weak self] in
                        guard let self, self.isOpen, self.sessionGeneration == myGen else { return }
                        self.audioDiagnostics = self.audioEngine.currentDiagnostics()
                        if interrupted {
                            self.isAudioPaused = true
                            self.isAutoRecoveringMic = false
                            self.deadMicWatchdogTask?.cancel()
                            self.deadMicWatchdogTask = nil
                            self.echoGuardTailTask?.cancel()
                            self.echoGuardTailTask = nil
                            self.isEchoGuardActive = false
                            self.resetDTXPauseState()
                            let diagErr = self.audioDiagnostics.lastAudioError
                            let msg = (diagErr?.isEmpty == false)
                                ? "Mic paused: \(diagErr!)"
                                : "Audio paused (interrupted - tap Resume)"
                            self.micSilenceWarning = msg
                            self.detail = msg
                            self.syncNowPlaying()
                        } else {
                            self.isAudioPaused = false
                            self.audioEngine.setMuted(self.isMuted)
                            self.micSilenceWarning = nil
                            if !self.isMuted && self.status != .idleReset {
                                if !self.isAutoRecoveringMic {
                                    self.detail = "Listening"
                                }
                                self.listeningWatchdogBaselineUptime = self.monotonicClock()
                                self.armDeadMicWatchdogIfNeeded(generation: myGen)
                            }
                            self.syncNowPlaying()
                        }
                    }
                }
            )

            // If user hung up while audioEngine.start() was awaiting permission/setup, tear down only if no newer session took over.
            guard sessionGeneration == myGen, isOpen else {
                ws.close(code: 1000, reason: "cancelled while connecting")
                if !isOpen {
                    audioEngine.setDiagnosticsHandler(nil)
                    audioEngine.setPlayoutDrainedHandler(nil)
                    audioEngine.stop()
                }
                return
            }

            audioDiagnostics = audioEngine.currentDiagnostics()
            startAudioSendLoop(ws: ws, generation: myGen)
            startPingLoop(ws: ws, generation: myGen)
            startReceiveLoop(ws: ws, generation: myGen)
            syncNowPlaying()
        } catch {
            openedWS?.close(code: 1000, reason: "start failed")
            if sessionGeneration == myGen {
                hangUp()
                errorMessage = error.localizedDescription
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
            consecutiveBargeInFrames = 0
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
        audioEngine.flushPlaybackForBargeIn()
        lastPlaybackReceivedAt = nil
        lastPlaybackReceivedUptime = nil
        consecutiveBargeInFrames = 0
        echoGuardTailTask?.cancel()
        echoGuardTailTask = nil
        playoutDrainedTask?.cancel()
        playoutDrainedTask = nil
        hasUnackedPlaybackTurn = false
        awaitingFirstResponseAudio = false
        speechEndUptime = nil
        isEchoGuardActive = false
        resetDTXPauseState()
        echoGuardBypassUntilUptime = nowUptime + Self.explicitInterruptEchoGuardBypassInterval
        playbackDropUntilUptime = nowUptime + Self.explicitInterruptPlaybackDropInterval
        pendingOutboundFrames.removeAll { $0.isEchoGuardedAudio || $0.isControlText }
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
        if isOpen && engineStatus.engine == .nativeCli {
            sendCommand(.setEchoGuard(enabled))
        }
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
        guard !space.isPrivateLocal else {
            errorMessage = VoiceControllerError.localSpaceBlocked.localizedDescription
            return
        }
        errorMessage = nil
        detail = "Moving voice to \(space.label)..."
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

    public func resolvePendingConfirm(approved: Bool) async {
        guard let confirm = pendingConfirm else { return }
        pendingConfirm = nil
        if isOpen {
            if confirm.kind == .decision {
                sendCommand(.confirmDecision(confirmId: confirm.confirmId, approved: approved))
            } else {
                sendCommand(.confirmSend(confirmId: confirm.confirmId, approved: approved))
            }
        } else {
            _ = try? await api.confirmVoiceAction(confirmId: confirm.confirmId, approved: approved)
        }
    }

    public func dismissBusyTakeover() {
        busyTakeoverPending = false
    }

    public func hangUp() {
        sessionGeneration &+= 1
        receiveTask?.cancel()
        receiveTask = nil
        pingTask?.cancel()
        pingTask = nil
        deadMicWatchdogTask?.cancel()
        deadMicWatchdogTask = nil
        audioSendTask?.cancel()
        audioSendTask = nil
        pendingOutboundFrames.removeAll()
        wakeAudioSender()

        wsTask?.close(code: 1000, reason: "user hangup")
        wsTask = nil
        isDirectLocalAudio = false

        audioEngine.setDiagnosticsHandler(nil)
        audioEngine.setPlayoutDrainedHandler(nil)
        audioEngine.stop()
        isOpen = false
        activeSessionId = nil
        status = .off
        isMuted = false
        isAudioPaused = false
        isAutoRecoveringMic = false
        autoMicRecoveryAttempts = 0
        detail = ""
        micFramesCaptured = 0
        micFramesSent = 0
        serverSupportsVoiceDTX = false
        resetDTXAll()
        lastMicFrameAt = nil
        lastMicFrameUptime = nil
        lastPlaybackReceivedAt = nil
        lastPlaybackReceivedUptime = nil
        lastResponseLatencyMs = nil
        playoutDrainedSentCount = 0
        isEchoGuardActive = false
        consecutiveBargeInFrames = 0
        echoGuardBypassUntilUptime = nil
        playbackDropUntilUptime = nil
        userSpeechActive = false
        lastUserSpeechUptime = nil
        speechEndUptime = nil
        awaitingFirstResponseAudio = false
        hasUnackedPlaybackTurn = false
        echoGuardTailTask?.cancel()
        echoGuardTailTask = nil
        playoutDrainedTask?.cancel()
        playoutDrainedTask = nil
        lastBargeInSentUptime = nil
        listeningWatchdogBaselineUptime = nil
        lastSendError = nil
        micSilenceWarning = nil
        audioDiagnostics = AudioDuplexDiagnostics()
        pendingConfirm = nil
        currentLevel = 0
        waveformBars = Array(repeating: 0.08, count: 24)
        syncNowPlaying()
    }

    // MARK: - Audio & WebSocket Loops

    private func shouldApplyEchoGuard(nowUptime: TimeInterval) -> Bool {
        guard echoGuardEnabled, engineStatus.engine == .nativeCli else {
            return false
        }
        if let bypassUntil = echoGuardBypassUntilUptime, nowUptime < bypassUntil {
            return false
        }
        if status == .speaking {
            return true
        }
        if let lastPlayback = lastPlaybackReceivedUptime,
           (nowUptime - lastPlayback) < echoGuardTailInterval
        {
            return true
        }
        return false
    }

    private func handleCapturedMicFrame(pcm16: Data, rms: Float, generation myGen: UInt64) {
        guard sessionGeneration == myGen, isOpen, !isMuted, wsTask != nil else { return }
        guard !pcm16.isEmpty else { return }
        guard status != .idleReset && status != .off && status != .error else { return }

        let now = Date()
        let nowUptime = monotonicClock()
        micFramesCaptured += 1
        lastMicFrameAt = now
        lastMicFrameUptime = nowUptime
        if isAudioPaused {
            isAudioPaused = false
            armDeadMicWatchdogIfNeeded(generation: myGen)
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

        let echoGuardActive = shouldApplyEchoGuard(nowUptime: nowUptime)
        if isEchoGuardActive != echoGuardActive {
            isEchoGuardActive = echoGuardActive
        }

        if !echoGuardActive {
            pushWaveformLevel(rms)
            if status == .listening || status == .ready {
                if rms >= Self.userSpeechStartRMSThreshold {
                    userSpeechActive = true
                    lastUserSpeechUptime = nowUptime
                    speechEndUptime = nil
                    awaitingFirstResponseAudio = false
                } else if userSpeechActive,
                          let lastSpeech = lastUserSpeechUptime,
                          (nowUptime - lastSpeech) >= Self.userSpeechEndSilenceInterval
                {
                    userSpeechActive = false
                    speechEndUptime = lastSpeech
                    awaitingFirstResponseAudio = true
                }
            }
        }

        // Barge-in handling:
        // - For `native_cli`, NEVER auto-flush or send `.bargeIn` from raw mic RMS (prevents speaker echo / ambient
        //   noise from wiping playback 1-2s into replies; use the Interrupt button or agy's native VAD).
        // - For cloud/non-native engines, require sustained loud speech (>= 8 consecutive frames > 0.55, ~160ms).
        if engineStatus.engine == .nativeCli {
            consecutiveBargeInFrames = 0
        } else if status == .speaking && rms > Self.nonNativeBargeInRMSThreshold {
            consecutiveBargeInFrames += 1
            let canSendBargeIn = lastBargeInSentUptime.map { (nowUptime - $0) > 0.6 } ?? true
            if consecutiveBargeInFrames >= Self.nonNativeBargeInConsecutiveFrames,
               canSendBargeIn
            {
                lastBargeInSentUptime = nowUptime
                consecutiveBargeInFrames = 0
                lastPlaybackReceivedAt = nil
                lastPlaybackReceivedUptime = nil
                playoutDrainedTask?.cancel()
                playoutDrainedTask = nil
                hasUnackedPlaybackTurn = false
                audioEngine.flushPlaybackForBargeIn()
                sendCommand(.bargeIn)
            }
        } else {
            consecutiveBargeInFrames = 0
        }

        if serverSupportsVoiceDTX && voiceDTXEnabled {
            let decision = dtxState.processFrame(
                pcm16: pcm16,
                rms: rms,
                sampleRate: sampleRateIn,
                nowUptime: nowUptime,
                echoGuardActive: echoGuardActive
            )
            syncDTXPublishedState()
            if let controlCommand = decision.controlCommand {
                if case .dtxPause(let reason, _) = controlCommand, reason == .echoGuard {
                    pendingOutboundFrames.removeAll(where: \.isEchoGuardedAudio)
                }
                if let data = try? controlCommand.encodeJSON(),
                   let jsonStr = String(data: data, encoding: .utf8)
                {
                    enqueueControlFrame(jsonStr)
                }
            }
            for rawFrame in decision.framesToSend {
                guard let packed = try? AudioFrameCodec.pack(pcm16: rawFrame, sampleRate: sampleRateIn) else {
                    continue
                }
                enqueueAudioFrame(packed, isEchoGuarded: false)
            }
            return
        }

        // Legacy compatibility path (Desk Server <= 1.4.3 without `voice-dtx-v1`):
        // While Echo Guard is active on `native_cli`, send clean digital silence (same frame length)
        // so rxAudioFrames stays healthy and BlackHole 2ch never receives speaker echo or room noise.
        let outboundPCM16 = echoGuardActive ? Data(count: pcm16.count) : pcm16
        guard let packed = try? AudioFrameCodec.pack(pcm16: outboundPCM16, sampleRate: sampleRateIn) else {
            return
        }
        enqueueAudioFrame(packed, isEchoGuarded: echoGuardActive)
    }

    private func scheduleEchoGuardTailRefresh(generation myGen: UInt64) {
        echoGuardTailTask?.cancel()
        let delay = max(0.05, echoGuardTailInterval + 0.03)
        echoGuardTailTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isOpen, self.sessionGeneration == myGen else { return }
            let nextActive = self.shouldApplyEchoGuard(nowUptime: self.monotonicClock())
            if self.isEchoGuardActive != nextActive {
                self.isEchoGuardActive = nextActive
            }
        }
    }

    private func handlePlayoutDrained(generation myGen: UInt64) {
        guard isOpen, sessionGeneration == myGen, hasUnackedPlaybackTurn else { return }
        playoutDrainedTask?.cancel()
        playoutDrainedTask = nil

        if status != .speaking {
            emitPlayoutDrainedIfPending(generation: myGen)
            return
        }

        let debounce = playoutDrainedDebounce
        playoutDrainedTask = Task { [weak self] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled, let self else { return }
            self.emitPlayoutDrainedIfPending(generation: myGen)
        }
    }

    private func emitPlayoutDrainedIfPending(generation myGen: UInt64) {
        guard isOpen, sessionGeneration == myGen, hasUnackedPlaybackTurn else { return }
        hasUnackedPlaybackTurn = false
        playoutDrainedTask = nil
        playoutDrainedSentCount += 1
        sendCommand(.playoutDrained(sessionId: activeSessionId))
    }

    private func syncDTXPublishedState() {
        isDTXPaused = dtxState.isPaused
        dtxPauseReason = dtxState.pauseReason
        dtxElidedFrames = dtxState.elidedFrames
        dtxBytesSaved = dtxState.bytesSaved
    }

    private func resetDTXPauseState() {
        dtxState.resetPauseState()
        syncDTXPublishedState()
    }

    private func resetDTXAll() {
        dtxState.resetAll()
        dtxState.silenceThreshold = dtxSilenceThreshold
        dtxState.silenceHangoverInterval = dtxSilenceHangoverInterval
        dtxState.preRollFrameCount = dtxPreRollFrameCount
        syncDTXPublishedState()
    }

    private func enqueueControlFrame(_ jsonStr: String) {
        pendingOutboundFrames.append(.controlText(jsonStr))
        wakeAudioSender()
    }

    private func enqueueAudioFrame(_ packed: Data, isEchoGuarded: Bool) {
        var audioCount = pendingOutboundFrames.reduce(0) { $0 + ($1.isAudio ? 1 : 0) }
        while audioCount >= Self.maxPendingAudioFrames,
              let oldestAudioIndex = pendingOutboundFrames.firstIndex(where: \.isAudio)
        {
            pendingOutboundFrames.remove(at: oldestAudioIndex)
            audioCount -= 1
        }
        pendingOutboundFrames.append(.audio(data: packed, isEchoGuarded: isEchoGuarded))
        wakeAudioSender()
    }

    private func wakeAudioSender() {
        let waiter = audioSendWaiter
        audioSendWaiter = nil
        waiter?.resume()
    }

    private func nextPendingOutboundFrame(generation myGen: UInt64) async -> OutboundVoiceFrame? {
        while !Task.isCancelled && isOpen && sessionGeneration == myGen {
            if !pendingOutboundFrames.isEmpty {
                return pendingOutboundFrames.removeFirst()
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled || !self.isOpen || self.sessionGeneration != myGen || !self.pendingOutboundFrames.isEmpty {
                        cont.resume()
                    } else {
                        self.audioSendWaiter = cont
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.wakeAudioSender()
                }
            }
        }
        return nil
    }

    private func startAudioSendLoop(ws: DeskWebSocketTaskProtocol, generation myGen: UInt64) {
        audioSendTask?.cancel()
        wakeAudioSender()
        audioSendTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.isOpen && self.sessionGeneration == myGen {
                guard let frame = await self.nextPendingOutboundFrame(generation: myGen) else {
                    break
                }
                guard !Task.isCancelled && self.isOpen && self.sessionGeneration == myGen else {
                    break
                }
                do {
                    switch frame {
                    case .audio(let data, _):
                        try await ws.sendData(data)
                        guard self.isOpen && self.sessionGeneration == myGen else { break }
                        self.micFramesSent += 1
                    case .controlText(let jsonStr):
                        try await ws.sendText(jsonStr)
                        guard self.isOpen && self.sessionGeneration == myGen else { break }
                    }
                    if self.lastSendError != nil {
                        self.lastSendError = nil
                        if self.detail.hasPrefix("Mic upload failed:") && self.micSilenceWarning == nil {
                            self.detail = self.status == .listening ? "Listening" : ""
                        }
                    }
                } catch {
                    guard !Task.isCancelled && self.isOpen && self.sessionGeneration == myGen else { break }
                    let errMsg = error.localizedDescription
                    self.lastSendError = errMsg
                    self.detail = "Mic upload failed: \(errMsg)"
                }
            }
        }
    }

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
                let newestRef = max(self.lastMicFrameUptime ?? -TimeInterval.greatestFiniteMagnitude, refBaseline)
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
                }
            }
        }
    }

    private func startPingLoop(ws: DeskWebSocketTaskProtocol, generation myGen: UInt64) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(18))
                guard !Task.isCancelled else { break }
                guard let self, self.isOpen, self.sessionGeneration == myGen else { break }
                // With no uplink audio, `keepalive` (unlike `ping`) keeps the server's idle reset from hanging up.
                let command: VoiceCommand = self.isDirectLocalAudio ? .keepalive : .ping
                if let data = try? command.encodeJSON(),
                   let str = String(data: data, encoding: .utf8)
                {
                    try? await ws.sendText(str)
                }
            }
        }
    }

    private func startReceiveLoop(ws: DeskWebSocketTaskProtocol, generation myGen: UInt64) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    guard !Task.isCancelled else { break }
                    self?.handleIncomingMessage(message, generation: myGen)
                } catch {
                    guard !Task.isCancelled else { break }
                    self?.handleSocketClosed(error: error, generation: myGen)
                    break
                }
            }
        }
    }

    private func handleIncomingMessage(_ message: WebSocketIncomingMessage, generation myGen: UInt64) {
        guard isOpen, sessionGeneration == myGen else { return }

        switch message {
        case .data(let frameData):
            guard let frame = try? AudioFrameCodec.unpack(frameData) else { return }
            let now = Date()
            let nowUptime = monotonicClock()
            if let dropUntil = playbackDropUntilUptime, nowUptime < dropUntil {
                // Drop stale in-flight playback frames right after Interrupt so old speaker audio never bleeds into the live mic.
                return
            }
            if awaitingFirstResponseAudio, let endUptime = speechEndUptime {
                let elapsed = max(0.0, nowUptime - endUptime)
                lastResponseLatencyMs = Int((elapsed * 1000.0).rounded())
                awaitingFirstResponseAudio = false
                speechEndUptime = nil
                userSpeechActive = false
                lastUserSpeechUptime = nil
            }
            playoutDrainedTask?.cancel()
            playoutDrainedTask = nil
            hasUnackedPlaybackTurn = true
            lastPlaybackReceivedAt = now
            lastPlaybackReceivedUptime = nowUptime
            let guardActive = shouldApplyEchoGuard(nowUptime: nowUptime)
            if isEchoGuardActive != guardActive {
                isEchoGuardActive = guardActive
            }
            if guardActive {
                scheduleEchoGuardTailRefresh(generation: myGen)
            }
            let rms = AudioFrameCodec.normalizedRMS(pcm16: frame.pcm16)
            pushWaveformLevel(rms)
            audioEngine.enqueuePlayback(pcm16: frame.pcm16, sampleRate: frame.sampleRate)

        case .text(let jsonStr):
            guard let data = jsonStr.data(using: .utf8),
                  let event = try? decoder.decode(VoiceServerEvent.self, from: data)
            else { return }
            applyServerEvent(event)
        }
    }

    private func applyServerEvent(_ event: VoiceServerEvent) {
        switch event {
        case .ready(let sessionId, let mode, let muted, let speakReplies, let spaceKey, let label, let paneId, let engine, _, let capabilities):
            if !sessionId.isEmpty {
                self.activeSessionId = sessionId
            }
            self.serverSupportsVoiceDTX = capabilities.contains(DeskProtocolConstants.voiceDTXCapability)
            self.resetDTXPauseState()
            self.mode = mode
            self.isMuted = muted
            self.speakReplies = speakReplies
            self.targetSpaceKey = spaceKey
            self.targetLabel = label
            self.targetPaneId = paneId
            self.engineStatus = engine
            self.status = muted ? .muted : .listening
            self.detail = engine.engine == .nativeCli ? "Live CLI Voice connected" : "Connected"
            self.audioEngine.setMuted(muted)
            self.isEchoGuardActive = shouldApplyEchoGuard(nowUptime: monotonicClock())
            if engine.engine == .nativeCli {
                sendCommand(.setEchoGuard(echoGuardEnabled))
            }
            if !muted {
                armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
            }
            syncNowPlaying()

        case .state(let nextState, let detail):
            let nowUptime = monotonicClock()
            self.status = nextState
            if let detail { self.detail = detail }
            if nextState == .thinking && !awaitingFirstResponseAudio {
                speechEndUptime = lastUserSpeechUptime ?? nowUptime
                awaitingFirstResponseAudio = true
                userSpeechActive = false
            }
            if nextState != .speaking {
                consecutiveBargeInFrames = 0
            }
            if nextState == .idleReset || nextState == .off || nextState == .error {
                deadMicWatchdogTask?.cancel()
                deadMicWatchdogTask = nil
                echoGuardTailTask?.cancel()
                echoGuardTailTask = nil
                playoutDrainedTask?.cancel()
                playoutDrainedTask = nil
                hasUnackedPlaybackTurn = false
                userSpeechActive = false
                lastUserSpeechUptime = nil
                speechEndUptime = nil
                awaitingFirstResponseAudio = false
                lastPlaybackReceivedAt = nil
                lastPlaybackReceivedUptime = nil
                echoGuardBypassUntilUptime = nil
                playbackDropUntilUptime = nil
                isEchoGuardActive = false
                resetDTXPauseState()
                isAutoRecoveringMic = false
                if nextState == .idleReset {
                    audioEngine.flushPlaybackForBargeIn()
                }
            } else if (nextState == .listening || nextState == .ready) && !isMuted && !isAudioPaused {
                if playoutDrainedTask != nil && hasUnackedPlaybackTurn {
                    playoutDrainedTask?.cancel()
                    emitPlayoutDrainedIfPending(generation: sessionGeneration)
                }
                let guardActive = shouldApplyEchoGuard(nowUptime: nowUptime)
                isEchoGuardActive = guardActive
                if guardActive {
                    scheduleEchoGuardTailRefresh(generation: sessionGeneration)
                }
                armDeadMicWatchdogIfNeeded(generation: sessionGeneration)
            } else {
                isEchoGuardActive = shouldApplyEchoGuard(nowUptime: nowUptime)
                isAutoRecoveringMic = false
                deadMicWatchdogTask?.cancel()
                deadMicWatchdogTask = nil
            }
            syncNowPlaying()

        case .level(let level, _):
            pushWaveformLevel(Float(max(0, min(1, level))))

        case .bargeInAck:
            audioEngine.flushPlaybackForBargeIn()
            lastPlaybackReceivedAt = nil
            lastPlaybackReceivedUptime = nil
            consecutiveBargeInFrames = 0
            echoGuardTailTask?.cancel()
            echoGuardTailTask = nil
            playoutDrainedTask?.cancel()
            playoutDrainedTask = nil
            hasUnackedPlaybackTurn = false
            awaitingFirstResponseAudio = false
            speechEndUptime = nil
            isEchoGuardActive = false
            resetDTXPauseState()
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
            self.pendingConfirm = confirm

        case .decisionResult(let ok, let cancelled, _, _, let error):
            if let error, !ok {
                self.errorMessage = error
            } else if cancelled == true {
                appendTranscriptLine(role: .desk, text: "Decision cancelled.")
            } else if ok {
                appendTranscriptLine(role: .desk, text: "Decision recorded.")
            }

        case .actionResult(let action, let delivered, let cancelled, let label, let error):
            if let error, delivered != true {
                self.errorMessage = error
            } else if cancelled == true {
                appendTranscriptLine(role: .desk, text: "\(action) cancelled.")
            } else if delivered == true {
                appendTranscriptLine(role: .desk, text: "Delivered to \(label ?? targetLabel).")
            }

        case .target(let spaceKey, let label, let paneId):
            self.targetSpaceKey = spaceKey
            self.targetLabel = label
            self.targetPaneId = paneId
            self.detail = "Connected to \(label)"
            self.resetDTXPauseState()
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

        case .pong:
            break

        case .error(let code, let message):
            self.errorMessage = message
            if code == "local_space_blocked" {
                hangUp()
                self.errorMessage = message
            }
        }
    }

    private func handleSocketClosed(error: Error, generation myGen: UInt64) {
        guard isOpen, sessionGeneration == myGen else { return }
        let msg = error.localizedDescription
        hangUp()
        errorMessage = "Voice disconnected: \(msg)"
    }

    private func sendCommand(_ command: VoiceCommand) {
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

    private func pushWaveformLevel(_ level: Float) {
        let clamped = max(0.08, min(1.0, level))
        currentLevel = clamped
        waveformBars.removeFirst()
        waveformBars.append(clamped)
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
