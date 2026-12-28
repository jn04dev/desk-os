import Foundation

/// Outcome of processing one captured microphone PCM16 frame through the opt-in
/// `voice-dtx-v1` uplink silence suppression and Echo Guard zero-frame elision state machine.
public struct VoiceUplinkDTXDecision: Sendable, Equatable {
    /// Optional DTX control command to emit strictly in FIFO order before/between audio frames.
    public let controlCommand: VoiceCommand?
    /// Raw PCM16 frames to pack and transmit immediately in FIFO order (empty when elided).
    public let framesToSend: [Data]
    /// True when the current captured frame was elided (not uploaded on the wire).
    public let elided: Bool

    public init(controlCommand: VoiceCommand?, framesToSend: [Data], elided: Bool) {
        self.controlCommand = controlCommand
        self.framesToSend = framesToSend
        self.elided = elided
    }
}

/// Pure, value-type uplink DTX state machine (`voice-dtx-v1`).
///
/// Guarantees:
/// - **Echo Guard zero-frame elision:** Immediately suppresses zero-filled PCM16 frames while
///   Echo Guard is active, emitting a single `dtx_pause(reason: "echo_guard")` control message.
/// - **Silence suppression with hangover & pre-roll:** Preserves a configurable hangover window
///   (default `400 ms`) after RMS drops below `silenceThreshold` so word-final consonants and
///   server VAD end-of-speech are never clipped. After hangover expires, emits a single
///   `dtx_pause(reason: "silence")` and elides silent frames while retaining a bounded circular
///   pre-roll ring buffer (default 3 frames = 60 ms) flushed in FIFO order on speech onset so
///   initial plosives ("p", "t", "k") are never clipped.
/// - **Zero I/O, zero timers:** Driven strictly by injected monotonic uptime.
public struct VoiceUplinkDTX: Sendable, Equatable {
    public static let defaultSilenceThreshold: Float = 0.008
    public static let defaultSilenceHangoverInterval: TimeInterval = 0.40
    public static let defaultPreRollFrameCount: Int = 3

    /// Audio frame header overhead (`AudioFrameCodec`: 4 bytes) used to account for saved wire bytes.
    private static let audioFrameHeaderBytes = 4

    public var silenceThreshold: Float
    public var silenceHangoverInterval: TimeInterval
    public var preRollFrameCount: Int
    /// Quiet Standby (JND-146): decides about speech in place of `silenceThreshold`. Nil is off.
    public var standbyGate: VoiceStandbyGate?

    public private(set) var pauseReason: VoiceDTXReason?
    public private(set) var elidedFrames: Int = 0
    public private(set) var bytesSaved: Int = 0

    private var silenceStartedUptime: TimeInterval?
    private var preRollRing: [Data] = []

    public var isPaused: Bool {
        pauseReason != nil
    }

    public init(
        silenceThreshold: Float = VoiceUplinkDTX.defaultSilenceThreshold,
        silenceHangoverInterval: TimeInterval = VoiceUplinkDTX.defaultSilenceHangoverInterval,
        preRollFrameCount: Int = VoiceUplinkDTX.defaultPreRollFrameCount
    ) {
        self.silenceThreshold = silenceThreshold
        self.silenceHangoverInterval = silenceHangoverInterval
        self.preRollFrameCount = preRollFrameCount
    }

    /// Processes a single captured microphone frame and returns any control command + PCM16 frames to transmit.
    public mutating func processFrame(
        pcm16: Data,
        rms: Float,
        sampleRate: Int,
        nowUptime: TimeInterval,
        echoGuardActive: Bool
    ) -> VoiceUplinkDTXDecision {
        let wireFrameBytes = Self.audioFrameHeaderBytes + pcm16.count

        // 1. Echo Guard active -> elide ALL zero-filled uplink frames immediately!
        if echoGuardActive {
            standbyGate?.skipFrame()
            silenceStartedUptime = nil
            preRollRing.removeAll(keepingCapacity: true)
            let command: VoiceCommand?
            if pauseReason != .echoGuard {
                pauseReason = .echoGuard
                command = .dtxPause(reason: .echoGuard, sampleRate: sampleRate)
            } else {
                command = nil
            }
            elidedFrames += 1
            bytesSaved += wireFrameBytes
            return VoiceUplinkDTXDecision(controlCommand: command, framesToSend: [], elided: true)
        }

        let isOpen = !isPaused
        let isSpeech = standbyGate?.isSpeech(pcm16: pcm16, rms: rms, sampleRate: sampleRate, isOpen: isOpen)
            ?? (rms >= silenceThreshold)
        let preRollLimit = standbyGate == nil ? preRollFrameCount : Int(
            (VoiceStandbyGate.preRoll / max(0.001, VoiceStandbyGate.duration(ofBytes: pcm16.count, sampleRate: sampleRate))).rounded(.up)
        )

        // 2. Active speech -> immediately flush any pre-roll + live speech frame in FIFO order!
        if isSpeech {
            silenceStartedUptime = nil
            if pauseReason != nil {
                pauseReason = nil
                var frames = preRollRing
                if !preRollRing.isEmpty {
                    let flushedCount = preRollRing.count
                    let flushedBytes = preRollRing.reduce(0) { $0 + Self.audioFrameHeaderBytes + $1.count }
                    elidedFrames = max(0, elidedFrames - flushedCount)
                    bytesSaved = max(0, bytesSaved - flushedBytes)
                    preRollRing.removeAll(keepingCapacity: true)
                }
                frames.append(pcm16)
                return VoiceUplinkDTXDecision(controlCommand: nil, framesToSend: frames, elided: false)
            }
            if !preRollRing.isEmpty {
                preRollRing.removeAll(keepingCapacity: true)
            }
            return VoiceUplinkDTXDecision(controlCommand: nil, framesToSend: [pcm16], elided: false)
        }

        // 3. Quiet frame while previously paused for Echo Guard -> stay suppressed as `.silence` and buffer pre-roll
        if pauseReason == .echoGuard {
            pauseReason = .silence
            appendPreRoll(pcm16, limit: preRollLimit)
            elidedFrames += 1
            bytesSaved += wireFrameBytes
            return VoiceUplinkDTXDecision(
                controlCommand: .dtxPause(reason: .silence, sampleRate: sampleRate),
                framesToSend: [],
                elided: true
            )
        }

        // 4. Quiet frame while already paused for `.silence` -> elide and keep bounded pre-roll ring fresh
        if pauseReason == .silence {
            appendPreRoll(pcm16, limit: preRollLimit)
            elidedFrames += 1
            bytesSaved += wireFrameBytes
            return VoiceUplinkDTXDecision(controlCommand: nil, framesToSend: [], elided: true)
        }

        // 5. Quiet frame while actively transmitting -> enforce hangover window before pausing
        let hangover = max(standbyGate == nil ? 0 : VoiceStandbyGate.hangover, silenceHangoverInterval)
        if hangover == 0 {
            pauseReason = .silence
            silenceStartedUptime = nil
            appendPreRoll(pcm16, limit: preRollLimit)
            elidedFrames += 1
            bytesSaved += wireFrameBytes
            return VoiceUplinkDTXDecision(
                controlCommand: .dtxPause(reason: .silence, sampleRate: sampleRate),
                framesToSend: [],
                elided: true
            )
        }

        if let startedAt = silenceStartedUptime {
            let elapsed = nowUptime - startedAt
            if elapsed < 0 {
                // Defensive guard against non-monotonic test clock rewind
                silenceStartedUptime = nowUptime
                return VoiceUplinkDTXDecision(controlCommand: nil, framesToSend: [pcm16], elided: false)
            }
            if elapsed + 1e-9 >= hangover {
                pauseReason = .silence
                silenceStartedUptime = nil
                appendPreRoll(pcm16, limit: preRollLimit)
                elidedFrames += 1
                bytesSaved += wireFrameBytes
                return VoiceUplinkDTXDecision(
                    controlCommand: .dtxPause(reason: .silence, sampleRate: sampleRate),
                    framesToSend: [],
                    elided: true
                )
            }
            return VoiceUplinkDTXDecision(controlCommand: nil, framesToSend: [pcm16], elided: false)
        } else {
            silenceStartedUptime = nowUptime
            return VoiceUplinkDTXDecision(controlCommand: nil, framesToSend: [pcm16], elided: false)
        }
    }

    /// Resets transient pause / hangover / pre-roll state while preserving cumulative session counters.
    public mutating func resetPauseState() {
        pauseReason = nil
        silenceStartedUptime = nil
        preRollRing.removeAll(keepingCapacity: true)
        standbyGate?.skipFrame()
    }

    /// Resets all state including cumulative counters for a fresh voice session.
    public mutating func resetAll() {
        pauseReason = nil
        silenceStartedUptime = nil
        preRollRing.removeAll(keepingCapacity: false)
        standbyGate?.skipFrame()
        elidedFrames = 0
        bytesSaved = 0
    }

    private mutating func appendPreRoll(_ pcm16: Data, limit: Int) {
        guard limit > 0 else {
            if !preRollRing.isEmpty {
                preRollRing.removeAll(keepingCapacity: true)
            }
            return
        }
        preRollRing.append(pcm16)
        if preRollRing.count > limit {
            preRollRing.removeFirst(preRollRing.count - limit)
        }
    }
}
