import AVFoundation
import DeskCore
import Foundation

/// Thread-safe mono Float32 downmixer + sample-rate-keyed `AVAudioConverter` for `installTap(..., format: nil)`.
/// Handles arbitrary hardware/VPIO/Bluetooth HFP formats (8k/16k/24k/44.1k/48k, 1ch/2ch/9ch, Float32/Int16/Int32/Float64)
/// by extracting channel 0 into a canonical mono Float32 buffer before resampling to target mono Int16 PCM.
private final class IOSMonoPCM16Converter: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedSrcRate: Double = 0
    private var cachedDstRate: Double = 0
    private var cachedMonoFormat: AVAudioFormat?
    private var cachedDstFormat: AVAudioFormat?
    private var cachedConverter: AVAudioConverter?

    func reset() {
        lock.withLock {
            cachedSrcRate = 0
            cachedDstRate = 0
            cachedMonoFormat = nil
            cachedDstFormat = nil
            cachedConverter = nil
        }
    }

    func convert(buffer: AVAudioPCMBuffer, targetSampleRate: Int) -> Result<Data?, Error> {
        let frameCount = Int(buffer.frameLength)
        let srcFormat = buffer.format
        let srcRate = srcFormat.sampleRate
        let channels = Int(srcFormat.channelCount)
        guard frameCount > 0, srcRate > 0, channels > 0, targetSampleRate > 0 else {
            return .success(nil)
        }

        // Step 1: Extract channel 0 into canonical non-interleaved Mono Float32 at `srcRate`.
        // Using channel 0 avoids diluting vocal level when VPIO exposes multi-channel buses with silent auxiliary channels.
        let monoFloatSamples = extractChannelZeroFloat32(buffer: buffer, frameCount: frameCount, channels: channels)
        guard !monoFloatSamples.isEmpty else {
            return .failure(
                NSError(
                    domain: "DeskAudio",
                    code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "Unsupported audio tap format (\(srcFormat.commonFormat.rawValue))."]
                )
            )
        }

        let dstRate = Double(targetSampleRate)

        // Fast-path: Bluetooth HFP often runs natively at 16 kHz -> direct Float32 to Int16 with zero converter latency.
        if abs(srcRate - dstRate) < 1.0 {
            var int16Samples = [Int16](repeating: 0, count: frameCount)
            for i in 0..<frameCount {
                let clamped = max(-1.0 as Float, min(1.0 as Float, monoFloatSamples[i]))
                let scaled = clamped < 0 ? (clamped * 32768.0) : (clamped * 32767.0)
                int16Samples[i] = Int16(max(-32768, min(32767, Int(scaled.rounded()))))
            }
            let pcm = int16Samples.withUnsafeBytes { Data($0) }
            return .success(pcm)
        }

        // Step 2: Resample Mono Float32 (`srcRate`) -> Mono Int16 interleaved (`dstRate`) via cached converter.
        return lock.withLock {
            let monoFmt: AVAudioFormat
            let dstFmt: AVAudioFormat
            let converter: AVAudioConverter

            if cachedSrcRate == srcRate,
               cachedDstRate == dstRate,
               let existingMono = cachedMonoFormat,
               let existingDst = cachedDstFormat,
               let existingConv = cachedConverter
            {
                monoFmt = existingMono
                dstFmt = existingDst
                converter = existingConv
            } else {
                guard let newMono = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: srcRate,
                    channels: 1,
                    interleaved: false
                ), let newDst = AVAudioFormat(
                    commonFormat: .pcmFormatInt16,
                    sampleRate: dstRate,
                    channels: 1,
                    interleaved: true
                ), let newConv = AVAudioConverter(from: newMono, to: newDst) else {
                    return .failure(
                        NSError(
                            domain: "DeskAudio",
                            code: 11,
                            userInfo: [NSLocalizedDescriptionKey: "Could not initialize resampler (\(Int(srcRate)) Hz -> \(targetSampleRate) Hz)."]
                        )
                    )
                }
                newConv.reset()
                cachedSrcRate = srcRate
                cachedDstRate = dstRate
                cachedMonoFormat = newMono
                cachedDstFormat = newDst
                cachedConverter = newConv
                monoFmt = newMono
                dstFmt = newDst
                converter = newConv
            }

            guard let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: AVAudioFrameCount(frameCount)),
                  let monoDstPtr = monoBuffer.floatChannelData?[0]
            else {
                return .success(nil)
            }
            monoBuffer.frameLength = AVAudioFrameCount(frameCount)
            monoFloatSamples.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    memcpy(monoDstPtr, base, frameCount * MemoryLayout<Float>.size)
                }
            }

            let ratio = dstRate / srcRate
            let outCapacity = AVAudioFrameCount(ceil(Double(frameCount) * ratio)) + 64
            guard let dstBuffer = AVAudioPCMBuffer(pcmFormat: dstFmt, frameCapacity: outCapacity) else {
                return .success(nil)
            }

            var supplied = false
            var convErr: NSError?
            let status = converter.convert(to: dstBuffer, error: &convErr) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return monoBuffer
            }

            if status == .error {
                converter.reset()
                let err = convErr ?? NSError(
                    domain: "DeskAudio",
                    code: 12,
                    userInfo: [NSLocalizedDescriptionKey: "Audio resampler error at \(Int(srcRate)) Hz."]
                )
                return .failure(err)
            }

            guard dstBuffer.frameLength > 0, let int16Ptr = dstBuffer.int16ChannelData?[0] else {
                return .success(nil)
            }
            let byteCount = Int(dstBuffer.frameLength) * MemoryLayout<Int16>.size
            return .success(Data(bytes: int16Ptr, count: byteCount))
        }
    }

    private func extractChannelZeroFloat32(
        buffer: AVAudioPCMBuffer,
        frameCount: Int,
        channels: Int
    ) -> [Float] {
        var out = [Float](repeating: 0, count: frameCount)
        let interleaved = buffer.format.isInterleaved

        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            guard let channelData = buffer.floatChannelData else { return [] }
            let src = channelData[0]
            if !interleaved || channels == 1 {
                out.withUnsafeMutableBytes { dstRaw in
                    if let dstBase = dstRaw.baseAddress {
                        memcpy(dstBase, src, frameCount * MemoryLayout<Float>.size)
                    }
                }
            } else {
                for i in 0..<frameCount {
                    out[i] = src[i * channels]
                }
            }
            return out

        case .pcmFormatInt16:
            guard let channelData = buffer.int16ChannelData else { return [] }
            let src = channelData[0]
            let stride = interleaved ? channels : 1
            for i in 0..<frameCount {
                out[i] = Float(src[i * stride]) / 32768.0
            }
            return out

        case .pcmFormatInt32:
            guard let channelData = buffer.int32ChannelData else { return [] }
            let src = channelData[0]
            let stride = interleaved ? channels : 1
            for i in 0..<frameCount {
                out[i] = Float(src[i * stride]) / 2_147_483_648.0
            }
            return out

        default:
            // Fallback for rare Float64 or packed buffers via raw AudioBufferList inspection.
            let abl = buffer.audioBufferList.pointee
            let buf = abl.mBuffers
            guard let rawPtr = buf.mData, buffer.format.streamDescription.pointee.mBitsPerChannel == 64 else {
                return []
            }
            let src = rawPtr.assumingMemoryBound(to: Double.self)
            let stride = interleaved ? channels : 1
            for i in 0..<frameCount {
                out[i] = Float(src[i * stride])
            }
            return out
        }
    }
}

/// Full-duplex iOS audio engine using `AVAudioEngine` + `AVAudioSession` (`.playAndRecord`, `.voiceChat`)
/// with `VoiceProcessingIO` enabled (falling back cleanly to non-VPIO if hardware setup refuses it).
/// - Uses `[.allowBluetoothHFP, .defaultToSpeaker]` ONLY so Bluetooth headsets open full-duplex HFP mic capture.
/// - Installs tap with `format: nil` and lazily downmixes channel 0 + resamples to 16 kHz mono Int16 PCM.
/// - Suppresses self-triggered startup `.categoryChange` races, retries transient route rebuilds once after 0.35s,
///   and reports live input route, sample rate, VPIO state, captured frame count, and audio errors.
public final class IOSAudioDuplexEngine: AudioDuplexEngine, @unchecked Sendable {
    private let stateLock = NSLock()
    private let audioQueue = DispatchQueue(label: "dev.jn04.desk.ios.audio", qos: .userInteractive)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let queueValue: UInt8 = 1

    private let inputConverter = IOSMonoPCM16Converter()
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var outputConverters: [Int: (AVAudioFormat, AVAudioConverter)] = [:]
    private var playbackFormat: AVAudioFormat?

    private var startGeneration: UInt64 = 0
    private var rebuildSequence: UInt64 = 0
    private var rebuildPending = false
    private var retryPending = false
    private var sessionActive = false
    private var isRunning = false
    private var isRebuilding = false
    private var isConfiguringSession = false
    private var lastSessionConfigureUptime: TimeInterval = -1_000
    private var lastRebuildUptime: TimeInterval = -1_000
    private var lastRouteConfigRebuildUptime: TimeInterval = -1_000
    private var lastCapturedFrameUptime: TimeInterval?
    private var builtInputSampleRate: Double = 0
    private var builtInputChannelCount: Int = 0
    private var builtInputRouteName: String = ""
    private var pausedByInterruption = false
    private var muted = false
    private var playbackVolume: Double = DeskFeatureSettings.defaultLiveVoiceVolume
    private var lastAppliedPlaybackGain: Float = Float(DeskFeatureSettings.defaultLiveVoiceVolume)
    private var inputSampleRate = 16_000
    private var scheduledPlaybackBuffers: Int = 0
    private var playbackFlushGeneration: UInt64 = 0
    /// Jitter-cushion decisions (C2-02, guarded by stateLock).
    private var playbackCushion = VoicePlaybackCushion()
    /// Converted buffers the cushion is holding, oldest first (audioQueue only).
    private var heldPlaybackBuffers: [AVAudioPCMBuffer] = []
    private var heldPlaybackGeneration: UInt64 = 0

    // Diagnostics state (guarded by stateLock)
    private var diagnostics = AudioDuplexDiagnostics()
    private var lastDiagnosticsPushUptime: TimeInterval = -1_000
    private var onMicCallback: (@Sendable (Data, Float) -> Void)?
    private var onInterruptionCallback: (@Sendable (Bool) -> Void)?
    private var onDiagnosticsCallback: (@Sendable (AudioDuplexDiagnostics) -> Void)?
    private var onPlayoutDrainedCallback: (@Sendable () -> Void)?
    private var onPlaybackReleasedCallback: (@Sendable () -> Void)?

    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var configChangeObserver: NSObjectProtocol?
    private var mediaServicesResetObserver: NSObjectProtocol?

    private static func monotonicNow() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    public static var isMicrophoneModePickerSupported: Bool {
        true
    }

    public static func currentMicrophoneModeName() -> String {
        switch AVCaptureDevice.activeMicrophoneMode {
        case .standard:
            return "Standard"
        case .voiceIsolation:
            return "Voice Isolation"
        case .wideSpectrum:
            return "Wide Spectrum"
        @unknown default:
            return "Standard"
        }
    }

    @MainActor
    public static func showMicrophoneModePicker() {
        AVCaptureDevice.showSystemUserInterface(.microphoneModes)
    }

    public init() {
        audioQueue.setSpecific(key: queueKey, value: queueValue)
    }

    deinit {
        if DispatchQueue.getSpecific(key: queueKey) == queueValue {
            teardownLocked()
        } else {
            audioQueue.sync {
                teardownLocked()
            }
        }
    }

    public func currentDiagnostics() -> AudioDuplexDiagnostics {
        stateLock.withLock { diagnostics }
    }

    public func setDiagnosticsHandler(_ handler: (@Sendable (AudioDuplexDiagnostics) -> Void)?) {
        stateLock.withLock {
            onDiagnosticsCallback = handler
        }
    }

    public func setPlayoutDrainedHandler(_ handler: (@Sendable () -> Void)?) {
        stateLock.withLock {
            onPlayoutDrainedCallback = handler
        }
    }

    public func setPlaybackReleasedHandler(_ handler: (@Sendable () -> Void)?) {
        stateLock.withLock {
            onPlaybackReleasedCallback = handler
        }
    }

    public func start(
        inputSampleRate: Int,
        onMicPCM16: @escaping @Sendable (Data, Float) -> Void,
        onInterruptionChanged: @escaping @Sendable (Bool) -> Void
    ) async throws {
        let myGen: UInt64 = stateLock.withLock {
            startGeneration &+= 1
            return startGeneration
        }

        let granted = await requestMicrophonePermission()
        guard granted else {
            throw NSError(
                domain: "DeskAudio",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Microphone access is required for Live Voice. Enable it in iOS Settings > Desk."]
            )
        }

        let stillCurrent = stateLock.withLock { startGeneration == myGen }
        guard stillCurrent else { return }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            audioQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: ())
                    return
                }
                let valid = self.stateLock.withLock { self.startGeneration == myGen }
                guard valid else {
                    cont.resume(returning: ())
                    return
                }

                do {
                    self.teardownLocked()
                    self.stateLock.withLock {
                        self.inputSampleRate = inputSampleRate
                        self.muted = false
                        self.onMicCallback = onMicPCM16
                        self.onInterruptionCallback = onInterruptionChanged
                        self.diagnostics = AudioDuplexDiagnostics(microphoneModeName: Self.currentMicrophoneModeName())
                        self.lastDiagnosticsPushUptime = -1_000
                        self.scheduledPlaybackBuffers = 0
                        self.playbackFlushGeneration &+= 1
                        self.playbackCushion.flush()
                    }

                    try self.configureAudioSession()
                    try self.startEngineGraph(inputSampleRate: inputSampleRate)

                    // Read route name outside stateLock before setting active flags.
                    let routeName = Self.activeInputRouteName()
                    let micMode = Self.currentMicrophoneModeName()
                    let nowUptime = Self.monotonicNow()

                    // Set lastRebuildUptime BEFORE installing observers so self-triggered startup
                    // category notifications are suppressed while real config changes are coalesced (never dropped).
                    self.stateLock.withLock {
                        self.sessionActive = true
                        self.isRunning = true
                        self.pausedByInterruption = false
                        self.rebuildPending = false
                        self.retryPending = false
                        self.lastRebuildUptime = nowUptime
                        self.lastCapturedFrameUptime = nil
                        self.diagnostics.isRunning = true
                        self.diagnostics.lastAudioError = nil
                        self.diagnostics.inputRouteName = routeName
                        self.diagnostics.microphoneModeName = micMode
                    }
                    self.installObservers()
                    self.publishDiagnostics(force: true)

                    cont.resume(returning: ())
                } catch {
                    let routeName = Self.activeInputRouteName()
                    self.stateLock.withLock {
                        self.diagnostics.isRunning = false
                        self.diagnostics.lastAudioError = error.localizedDescription
                        self.diagnostics.inputRouteName = routeName
                    }
                    self.publishDiagnostics(force: true)
                    self.teardownLocked()
                    cont.resume(throwing: error)
                }
            }
        }
    }

    public func setMuted(_ muted: Bool) {
        stateLock.withLock {
            self.muted = muted
        }
    }

    public func setPlaybackVolume(_ volume: Double) {
        let clamped = DeskFeatureSettings.clampedLiveVoiceVolume(volume)
        stateLock.withLock {
            self.playbackVolume = clamped
        }
        audioQueue.async { [weak self] in
            guard let self else { return }
            let latest = self.stateLock.withLock { self.playbackVolume }
            self.playerNode?.volume = Float(min(1.0, latest))
        }
    }

    /// Explicitly restarts the audio session and engine graph if an interruption ended without `.shouldResume`,
    /// a transient route change paused audio capture, or `force` is requested by the user tapping Resume.
    public func resumeIfNeeded() {
        resumeIfNeeded(force: false)
    }

    public func resumeIfNeeded(force: Bool) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            let nowUptime = Self.monotonicNow()
            let (active, needsRestart, sr, gen, stalledMic): (Bool, Bool, Int, UInt64, Bool) = self.stateLock.withLock {
                let baseline = self.lastCapturedFrameUptime ?? self.lastRebuildUptime
                let micStalled = self.isRunning && (nowUptime - baseline) >= 2.0
                return (
                    self.sessionActive,
                    self.pausedByInterruption || !self.isRunning,
                    self.inputSampleRate,
                    self.startGeneration,
                    micStalled
                )
            }
            guard active else { return }
            // Always rebuild when `force == true` (even if CoreAudio still reports `engine.isRunning == true`
            // while its input tap has silently wedged), or when stopped/paused/stalled >= 2.0s.
            if force || needsRestart || self.engine?.isRunning != true || stalledMic {
                self.performRebuildLocked(inputSampleRate: sr, generation: gen, allowRetry: true)
            }
        }
    }

    public func enqueuePlayback(pcm16: Data, sampleRate: Int) {
        guard !pcm16.isEmpty, pcm16.count % 2 == 0 else { return }
        // A flush (barge-in, rebuild, stop) issued after this call but before the block runs makes the
        // frame stale: skip its conversion entirely so Interrupt is instant.
        let enqueueGeneration: UInt64 = stateLock.withLock { playbackFlushGeneration }
        audioQueue.async { [weak self] in
            guard let self,
                  let player = self.playerNode,
                  let engine = self.engine,
                  engine.isRunning,
                  let outFmt = self.playbackFormat
            else { return }
            guard self.stateLock.withLock({ self.playbackFlushGeneration == enqueueGeneration }) else { return }

            let (srcFmt, converter): (AVAudioFormat, AVAudioConverter)
            if let cached = self.outputConverters[sampleRate] {
                (srcFmt, converter) = cached
            } else {
                guard let newSrc = AVAudioFormat(
                    commonFormat: .pcmFormatInt16,
                    sampleRate: Double(sampleRate),
                    channels: 1,
                    interleaved: true
                ), let newConv = AVAudioConverter(from: newSrc, to: outFmt) else {
                    return
                }
                self.outputConverters[sampleRate] = (newSrc, newConv)
                (srcFmt, converter) = (newSrc, newConv)
            }

            let frameCount = AVAudioFrameCount(pcm16.count / 2)
            guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: frameCount) else { return }
            srcBuffer.frameLength = frameCount

            pcm16.withUnsafeBytes { raw in
                guard let base = raw.baseAddress, let dst = srcBuffer.int16ChannelData?[0] else { return }
                memcpy(dst, base, pcm16.count)
            }

            let ratio = outFmt.sampleRate / srcFmt.sampleRate
            let outCapacity = AVAudioFrameCount(ceil(Double(frameCount) * ratio)) + 64
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: outCapacity) else { return }

            var didProvide = false
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                if didProvide {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didProvide = true
                outStatus.pointee = .haveData
                return srcBuffer
            }

            guard status != .error, outBuffer.frameLength > 0 else { return }

            let (startGain, targetGain): (Float, Float) = self.stateLock.withLock {
                let target = Float(max(1.0, self.playbackVolume))
                let start = self.lastAppliedPlaybackGain
                self.lastAppliedPlaybackGain = target
                return (start, target)
            }
            if outBuffer.format.commonFormat == .pcmFormatFloat32,
               let channelData = outBuffer.floatChannelData
            {
                let frameCount = Int(outBuffer.frameLength)
                let channelCount = Int(outBuffer.format.channelCount)
                if outBuffer.format.isInterleaved {
                    AudioPlaybackGainLimiter.applyInPlace(
                        samples: channelData[0],
                        count: frameCount * channelCount,
                        startGain: startGain,
                        targetGain: targetGain
                    )
                } else {
                    for channel in 0..<channelCount {
                        AudioPlaybackGainLimiter.applyInPlace(
                            samples: channelData[channel],
                            count: frameCount,
                            startGain: startGain,
                            targetGain: targetGain
                        )
                    }
                }
            }

            // Jitter cushion (C2-02): hold the start of a reply (or the first frame after the player
            // ran dry) until ~80 ms is in hand, then schedule continuously.
            let duration = Double(outBuffer.frameLength) / outFmt.sampleRate
            let nowUptime = Self.monotonicNow()
            // The generation check and the cushion decision share one lock section, so a frame
            // flushed during its conversion never leaves a phantom hold in the cushion.
            let decision: VoicePlaybackCushion.Decision? = self.stateLock.withLock {
                guard self.playbackFlushGeneration == enqueueGeneration else { return nil }
                return self.playbackCushion.frameArrived(
                    duration: duration,
                    nowUptime: nowUptime,
                    playerQueueEmpty: self.scheduledPlaybackBuffers == 0
                )
            }
            guard let decision else { return }
            let generation = enqueueGeneration

            switch decision {
            case .hold:
                if self.heldPlaybackGeneration != generation {
                    self.heldPlaybackBuffers.removeAll()
                    self.heldPlaybackGeneration = generation
                }
                self.heldPlaybackBuffers.append(outBuffer)
                if self.heldPlaybackBuffers.count == 1 {
                    self.armPlaybackCushionTimer()
                }
            case .releaseHeldAndSchedule:
                for held in self.takeHeldPlayback(generation: generation) {
                    self.schedulePlaybackBuffer(held, on: player, generation: generation)
                }
                self.schedulePlaybackBuffer(outBuffer, on: player, generation: generation)
                self.notifyPlaybackReleased(generation: generation)
            case .schedule:
                self.schedulePlaybackBuffer(outBuffer, on: player, generation: generation)
            }
        }
    }

    public func markPlaybackStreamEnded() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            let release = self.stateLock.withLock { self.playbackCushion.streamEnded() }
            if release {
                self.scheduleHeldPlayback()
            }
        }
    }

    /// Runs on `audioQueue`. Schedules one converted buffer and counts it until it has played.
    /// `generation` is the flush generation the buffer was accepted under. If a barge-in flush,
    /// rebuild or `stop()` has bumped it since (or the session ended), the buffer is dropped: it is
    /// not counted, not scheduled and does not restart the player. If a flush lands after this check,
    /// the buffer stays counted under the old generation, so its completion is ignored, and the
    /// flush's own `player.stop()` (queued behind this block on `audioQueue`) discards it.
    private func schedulePlaybackBuffer(
        _ buffer: AVAudioPCMBuffer,
        on player: AVAudioPlayerNode,
        generation: UInt64
    ) {
        let accepted: Bool = stateLock.withLock {
            guard sessionActive, playbackFlushGeneration == generation else { return false }
            scheduledPlaybackBuffers += 1
            return true
        }
        guard accepted else { return }
        if !player.isPlaying {
            player.play()
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            let drainedCallback: (@Sendable () -> Void)? = self.stateLock.withLock {
                guard self.sessionActive, self.playbackFlushGeneration == generation else { return nil }
                if self.scheduledPlaybackBuffers > 0 {
                    self.scheduledPlaybackBuffers -= 1
                }
                // Audio the cushion still holds has not played: the turn is not drained yet.
                if self.scheduledPlaybackBuffers == 0 && !self.playbackCushion.isHolding {
                    return self.onPlayoutDrainedCallback
                }
                return nil
            }
            drainedCallback?()
        }
    }

    /// Runs on `audioQueue`. Held buffers from an older flush generation are stale and dropped.
    private func takeHeldPlayback(generation: UInt64) -> [AVAudioPCMBuffer] {
        let held = heldPlaybackGeneration == generation ? heldPlaybackBuffers : []
        heldPlaybackBuffers.removeAll()
        return held
    }

    /// Runs on `audioQueue`. Schedules what the cushion released (deadline or end of stream).
    private func scheduleHeldPlayback() {
        let generation: UInt64 = stateLock.withLock { playbackFlushGeneration }
        let held = takeHeldPlayback(generation: generation)
        guard !held.isEmpty,
              let player = playerNode,
              let engine,
              engine.isRunning
        else { return }
        for buffer in held {
            schedulePlaybackBuffer(buffer, on: player, generation: generation)
        }
        notifyPlaybackReleased(generation: generation)
    }

    /// Runs on `audioQueue`, after held audio reached the player. Echo Guard's tail starts from
    /// here, so the cushion's hold never shortens protection after real playout. Skipped when a
    /// flush overtook the release.
    private func notifyPlaybackReleased(generation: UInt64) {
        let callback: (@Sendable () -> Void)? = stateLock.withLock {
            guard sessionActive, playbackFlushGeneration == generation else { return nil }
            return onPlaybackReleasedCallback
        }
        callback?()
    }

    /// Runs on `audioQueue`. Releases held audio at the cushion's hold limit so short replies play.
    private func armPlaybackCushionTimer() {
        guard let deadline = stateLock.withLock({ playbackCushion.releaseDeadline }) else { return }
        let delay = max(0, deadline - Self.monotonicNow())
        audioQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            // 1 ms of leeway absorbs dispatch-to-uptime rounding; if the timer still fired early,
            // arm it again so held audio can never be stranded.
            let (release, stillHolding): (Bool, Bool) = self.stateLock.withLock {
                let release = self.playbackCushion.deadlineReached(nowUptime: Self.monotonicNow() + 0.001)
                return (release, self.playbackCushion.isHolding)
            }
            if release {
                self.scheduleHeldPlayback()
            } else if stillHolding {
                self.armPlaybackCushionTimer()
            }
        }
    }

    public func flushPlaybackForBargeIn() {
        stateLock.withLock {
            playbackFlushGeneration &+= 1
            scheduledPlaybackBuffers = 0
            playbackCushion.flush()
        }
        audioQueue.async { [weak self] in
            guard let self else { return }
            let current = self.stateLock.withLock { self.playbackFlushGeneration }
            if self.heldPlaybackGeneration != current {
                self.heldPlaybackBuffers.removeAll()
            }
            guard let player = self.playerNode, let engine = self.engine, engine.isRunning else { return }
            player.stop()
            player.play()
        }
    }

    /// Returns at once (C2-07): stops delivery to the session under the lock, then tears the graph
    /// down on `audioQueue`. A `start` issued right after queues behind that teardown, and its own
    /// generation check rejects anything stale, so a new call starts cleanly.
    public func stop() {
        stateLock.withLock {
            startGeneration &+= 1
            sessionActive = false
            isRunning = false
            onMicCallback = nil
            onInterruptionCallback = nil
            playbackFlushGeneration &+= 1
            scheduledPlaybackBuffers = 0
            playbackCushion.flush()
        }
        if DispatchQueue.getSpecific(key: queueKey) == queueValue {
            teardownLocked()
        } else {
            audioQueue.async { [weak self] in
                self?.teardownLocked()
            }
        }
    }

    // MARK: - Private Setup

    private func requestMicrophonePermission() async -> Bool {
        await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
    }

    private static func activeInputRouteName() -> String {
        let route = AVAudioSession.sharedInstance().currentRoute
        if let input = route.inputs.first {
            let trimmed = input.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "iPhone Mic"
    }

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        stateLock.withLock {
            isConfiguringSession = true
            lastSessionConfigureUptime = Self.monotonicNow()
        }
        defer {
            stateLock.withLock {
                isConfiguringSession = false
                lastSessionConfigureUptime = Self.monotonicNow()
            }
        }

        // Use ONLY `.allowBluetoothHFP` + `.defaultToSpeaker` with `.voiceChat` (never `.allowBluetoothA2DP`),
        // so AirPods/Bluetooth headsets enter full-duplex HFP mic capture instead of staying output-only A2DP.
        // Let iOS choose the route's native sample rate (16/24/48 kHz) cleanly without forcing 48 kHz churn.
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.allowBluetoothHFP, .defaultToSpeaker]
        )
        try? session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    private func startEngineGraph(inputSampleRate: Int) throws {
        if let prevConfigObs = configChangeObserver {
            NotificationCenter.default.removeObserver(prevConfigObs)
            configChangeObserver = nil
        }

        // Try hardware VoiceProcessingIO (AEC/AGC) first; if VPIO setup or engine.start() throws,
        // retry cleanly without VPIO so mic capture still opens reliably on every route.
        do {
            try buildAndStartEngine(inputSampleRate: inputSampleRate, enableVoiceProcessing: true)
        } catch {
            try buildAndStartEngine(inputSampleRate: inputSampleRate, enableVoiceProcessing: false)
        }
    }

    private func buildAndStartEngine(inputSampleRate: Int, enableVoiceProcessing: Bool) throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if enableVoiceProcessing {
            try inputNode.setVoiceProcessingEnabled(true)
            inputNode.isVoiceProcessingBypassed = false
        }

        let player = AVAudioPlayerNode()
        engine.attach(player)

        let outputFormat = engine.outputNode.outputFormat(forBus: 0)
        let mixerFormat = engine.mainMixerNode.outputFormat(forBus: 0)
        let sessionRate = AVAudioSession.sharedInstance().sampleRate
        let playSampleRate = outputFormat.sampleRate > 0
            ? outputFormat.sampleRate
            : (mixerFormat.sampleRate > 0 ? mixerFormat.sampleRate : (sessionRate > 0 ? sessionRate : 48_000))
        guard let playFmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: playSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw NSError(
                domain: "DeskAudio",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Could not initialize playback format."]
            )
        }

        engine.connect(player, to: engine.mainMixerNode, format: playFmt)

        var hwInputFormat = inputNode.outputFormat(forBus: 0)
        if hwInputFormat.sampleRate <= 0 || hwInputFormat.channelCount == 0 {
            // Prepare the VPIO graph before checking the hardware input format so VPIO does not fall back prematurely.
            engine.prepare()
            hwInputFormat = inputNode.outputFormat(forBus: 0)
        }
        guard hwInputFormat.sampleRate > 0, hwInputFormat.channelCount > 0 else {
            throw NSError(
                domain: "DeskAudio",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Audio input route returned an invalid hardware format."]
            )
        }

        inputConverter.reset()

        // Pass `format: nil` so AVAudioEngine delivers buffers in the route's actual runtime format
        // (16/24/48 kHz, 1ch/2ch/9ch VPIO) instead of throwing or dropping on negotiated rate/channel shifts.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            self?.handleInputTap(buffer: buffer, targetSampleRate: inputSampleRate)
        }

        do {
            engine.prepare()
            try engine.start()
            player.play()
        } catch {
            inputNode.removeTap(onBus: 0)
            player.stop()
            engine.stop()
            throw error
        }

        self.engine = engine
        self.playerNode = player
        self.playbackFormat = playFmt
        self.outputConverters.removeAll()
        let initialVolume = stateLock.withLock { () -> Double in
            let v = self.playbackVolume
            self.lastAppliedPlaybackGain = Float(max(1.0, v))
            return v
        }
        player.volume = Float(min(1.0, initialVolume))

        let routeName = Self.activeInputRouteName()
        let micMode = Self.currentMicrophoneModeName()
        let postStartFormat = inputNode.outputFormat(forBus: 0)
        let recordedRate = postStartFormat.sampleRate > 0 ? postStartFormat.sampleRate : hwInputFormat.sampleRate
        let recordedChannels = postStartFormat.channelCount > 0 ? Int(postStartFormat.channelCount) : Int(hwInputFormat.channelCount)
        let vpioActive = enableVoiceProcessing && inputNode.isVoiceProcessingEnabled
        stateLock.withLock {
            self.builtInputRouteName = routeName
            self.builtInputSampleRate = recordedRate
            self.builtInputChannelCount = recordedChannels
            self.diagnostics.inputRouteName = routeName
            self.diagnostics.inputSampleRate = recordedRate
            self.diagnostics.inputChannelCount = recordedChannels
            self.diagnostics.voiceProcessingEnabled = vpioActive
            self.diagnostics.microphoneModeName = micMode
            self.diagnostics.isRunning = true
            self.diagnostics.lastAudioError = nil
            self.lastRebuildUptime = Self.monotonicNow()
        }

        // Install config-change observer ONLY after engine.start() succeeds.
        // Capture `engine` weakly so stale notifications from a previously torn-down engine are ignored.
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self, weak engine] _ in
            self?.rebuildGraphSafely(isEngineConfigChange: true, sourceEngine: engine)
        }
    }

    private func handleInputTap(buffer: AVAudioPCMBuffer, targetSampleRate: Int) {
        let tapUptime = Self.monotonicNow()
        let (active, currentlyMuted, callback): (Bool, Bool, (@Sendable (Data, Float) -> Void)?) = stateLock.withLock {
            if isRunning && (muted || onMicCallback == nil) && buffer.frameLength > 0 {
                lastCapturedFrameUptime = tapUptime
            }
            return (isRunning, muted, onMicCallback)
        }
        guard active, !currentlyMuted, let callback else { return }

        switch inputConverter.convert(buffer: buffer, targetSampleRate: targetSampleRate) {
        case .failure(let err):
            stateLock.withLock {
                diagnostics.inputSampleRate = buffer.format.sampleRate
                diagnostics.inputChannelCount = Int(buffer.format.channelCount)
                diagnostics.lastAudioError = err.localizedDescription
            }
            publishDiagnostics(force: false)

        case .success(let maybePCM):
            guard let pcmData = maybePCM, !pcmData.isEmpty else { return }
            let rms = AudioFrameCodec.normalizedRMS(pcm16: pcmData)
            let capturedUptime = Self.monotonicNow()
            let isFirstFrame: Bool = stateLock.withLock {
                let first = diagnostics.capturedFrames == 0
                diagnostics.capturedFrames += 1
                lastCapturedFrameUptime = capturedUptime
                diagnostics.inputSampleRate = buffer.format.sampleRate
                diagnostics.inputChannelCount = Int(buffer.format.channelCount)
                if diagnostics.lastAudioError != nil {
                    diagnostics.lastAudioError = nil
                }
                return first
            }
            publishDiagnostics(force: isFirstFrame)
            callback(pcmData, rms)
        }
    }

    private func publishDiagnostics(force: Bool) {
        let shouldPublish: Bool = stateLock.withLock {
            let nowUptime = Self.monotonicNow()
            if !force && (nowUptime - lastDiagnosticsPushUptime) < 1.0 {
                return false
            }
            lastDiagnosticsPushUptime = nowUptime
            return true
        }
        guard shouldPublish else { return }

        let micMode = Self.currentMicrophoneModeName()
        let (diag, handler): (AudioDuplexDiagnostics, (@Sendable (AudioDuplexDiagnostics) -> Void)?) = stateLock.withLock {
            diagnostics.microphoneModeName = micMode
            return (diagnostics, onDiagnosticsCallback)
        }
        handler?(diag)
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        interruptionObserver = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            self?.handleInterruption(note)
        }
        routeChangeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            self?.handleRouteChange(note)
        }
        mediaServicesResetObserver = nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleMediaServicesReset()
        }
    }

    private func handleMediaServicesReset() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            let snapshot: (active: Bool, sr: Int, gen: UInt64, cb: (@Sendable (Bool) -> Void)?) = self.stateLock.withLock {
                self.playbackFlushGeneration &+= 1
                self.scheduledPlaybackBuffers = 0
                self.playbackCushion.flush()
                self.isRunning = false
                self.diagnostics.isRunning = false
                self.diagnostics.lastAudioError = "iOS audio services reset - recovering..."
                return (self.sessionActive, self.inputSampleRate, self.startGeneration, self.onInterruptionCallback)
            }
            guard snapshot.active else { return }
            self.publishDiagnostics(force: true)
            snapshot.cb?(true)

            // Release stale CoreAudio engine & converter objects before rebuilding session + graph.
            if let prevConfigObs = self.configChangeObserver {
                NotificationCenter.default.removeObserver(prevConfigObs)
                self.configChangeObserver = nil
            }
            self.engine?.inputNode.removeTap(onBus: 0)
            self.playerNode?.stop()
            self.engine?.stop()
            self.engine = nil
            self.playerNode = nil
            self.playbackFormat = nil
            self.outputConverters.removeAll()
            self.inputConverter.reset()

            self.performRebuildLocked(inputSampleRate: snapshot.sr, generation: snapshot.gen, allowRetry: true)
        }
    }

    private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return }

        let (cb, active): ((@Sendable (Bool) -> Void)?, Bool) = stateLock.withLock {
            (onInterruptionCallback, sessionActive)
        }
        guard active else { return }

        switch type {
        case .began:
            stateLock.withLock {
                pausedByInterruption = true
                diagnostics.isRunning = false
            }
            publishDiagnostics(force: true)
            cb?(true)
        case .ended:
            let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            guard options.contains(.shouldResume) else {
                stateLock.withLock {
                    pausedByInterruption = true
                    diagnostics.isRunning = false
                }
                publishDiagnostics(force: true)
                cb?(true)
                return
            }
            audioQueue.async { [weak self] in
                guard let self else { return }
                do {
                    try AVAudioSession.sharedInstance().setActive(true)
                    guard let eng = self.engine else {
                        self.rebuildGraphSafely(isEngineConfigChange: true)
                        return
                    }
                    if !eng.isRunning {
                        try eng.start()
                        self.playerNode?.play()
                    }
                    let routeName = Self.activeInputRouteName()
                    let micMode = Self.currentMicrophoneModeName()
                    self.stateLock.withLock {
                        self.pausedByInterruption = false
                        self.retryPending = false
                        self.isRunning = true
                        self.lastRebuildUptime = Self.monotonicNow()
                        self.lastCapturedFrameUptime = nil
                        self.diagnostics.isRunning = true
                        self.diagnostics.lastAudioError = nil
                        self.diagnostics.inputRouteName = routeName
                        self.diagnostics.microphoneModeName = micMode
                    }
                    self.publishDiagnostics(force: true)
                    cb?(false)
                } catch {
                    self.rebuildGraphSafely(isEngineConfigChange: true)
                }
            }
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ note: Notification) {
        guard let info = note.userInfo,
              let rawReason = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason)
        else { return }

        switch reason {
        case .categoryChange:
            // Suppress blind rebuilds fired by our own `configureAudioSession()`,
            // EXCEPT always inspect on `audioQueue` in case iOS stopped the engine or renegotiated
            // the hardware input format/route underneath us right after startup.
            let isSelfTriggered: Bool = stateLock.withLock {
                isConfiguringSession || (Self.monotonicNow() - lastSessionConfigureUptime) < 1.2
            }
            if isSelfTriggered {
                inspectRouteOrConfigChangeAsync()
                return
            }
            rebuildGraphSafely(isEngineConfigChange: false)

        case .routeConfigurationChange:
            // iOS 17+/18+ hardware sample-rate / VPIO / Bluetooth HFP renegotiation right after startup or mid-call.
            inspectRouteOrConfigChangeAsync()

        case .newDeviceAvailable, .oldDeviceUnavailable, .override:
            rebuildGraphSafely(isEngineConfigChange: false)

        default:
            break
        }
    }

    private func inspectRouteOrConfigChangeAsync() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            let nowUptime = Self.monotonicNow()
            let snapshot: (
                active: Bool,
                paused: Bool,
                retrying: Bool,
                sr: Int,
                gen: UInt64,
                expectedRate: Double,
                expectedChannels: Int,
                expectedRoute: String,
                sinceLastRouteConfigRebuild: TimeInterval
            ) = self.stateLock.withLock {
                (
                    self.sessionActive,
                    self.pausedByInterruption,
                    self.retryPending,
                    self.inputSampleRate,
                    self.startGeneration,
                    self.builtInputSampleRate,
                    self.builtInputChannelCount,
                    self.builtInputRouteName,
                    nowUptime - self.lastRouteConfigRebuildUptime
                )
            }
            guard snapshot.active, !snapshot.paused, !snapshot.retrying else { return }

            let routeName = Self.activeInputRouteName()
            let micMode = Self.currentMicrophoneModeName()
            self.stateLock.withLock {
                self.diagnostics.inputRouteName = routeName
                self.diagnostics.microphoneModeName = micMode
            }
            self.publishDiagnostics(force: true)

            let engineStopped = (self.engine?.isRunning != true)
            let formatChanged = self.hasHardwareInputFormatChangedLocked(
                expectedSampleRate: snapshot.expectedRate,
                expectedChannels: snapshot.expectedChannels
            )
            let routeChanged = !snapshot.expectedRoute.isEmpty && routeName != snapshot.expectedRoute

            if engineStopped {
                self.performRebuildLocked(inputSampleRate: snapshot.sr, generation: snapshot.gen, allowRetry: true)
            } else if (formatChanged || routeChanged) && snapshot.sinceLastRouteConfigRebuild >= 1.0 {
                self.stateLock.withLock {
                    self.lastRouteConfigRebuildUptime = nowUptime
                }
                self.rebuildGraphSafely(isEngineConfigChange: true)
            }
        }
    }

    private func hasHardwareInputFormatChangedLocked(
        expectedSampleRate: Double,
        expectedChannels: Int
    ) -> Bool {
        guard let eng = self.engine else { return true }
        let currentFmt = eng.inputNode.outputFormat(forBus: 0)
        let currentRate = currentFmt.sampleRate
        let currentChannels = Int(currentFmt.channelCount)
        if currentRate <= 0 || currentChannels <= 0 {
            return true
        }
        if expectedSampleRate > 0 && abs(currentRate - expectedSampleRate) >= 1.0 {
            return true
        }
        if expectedChannels > 0 && currentChannels != expectedChannels {
            return true
        }
        return false
    }

    private func rebuildGraphSafely(isEngineConfigChange: Bool, sourceEngine: AVAudioEngine? = nil) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            // Ignore stale notifications emitted by an older engine that was already replaced.
            if let sourceEngine, sourceEngine !== self.engine {
                return
            }

            let snapshot: (active: Bool, sr: Int, elapsed: TimeInterval, gen: UInt64, seq: UInt64) = self.stateLock.withLock {
                (
                    self.sessionActive,
                    self.inputSampleRate,
                    Self.monotonicNow() - self.lastRebuildUptime,
                    self.startGeneration,
                    self.rebuildSequence
                )
            }
            guard snapshot.active else { return }

            let engineStopped = (self.engine?.isRunning != true)
            if snapshot.elapsed >= 0.4 || (isEngineConfigChange && engineStopped) {
                self.performRebuildLocked(inputSampleRate: snapshot.sr, generation: snapshot.gen, allowRetry: true)
                return
            }

            // NEVER drop a config or route change during the 0.4s debounce window:
            // coalesce into one trailing deferred rebuild guarded by rebuildSequence.
            let delay = max(0.05, 0.42 - snapshot.elapsed)
            let shouldSchedule: Bool = self.stateLock.withLock {
                if self.rebuildPending { return false }
                self.rebuildPending = true
                return true
            }
            guard shouldSchedule else { return }

            self.audioQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                let state: (active: Bool, sr: Int, gen: UInt64, seq: UInt64) = self.stateLock.withLock {
                    self.rebuildPending = false
                    return (self.sessionActive, self.inputSampleRate, self.startGeneration, self.rebuildSequence)
                }
                guard state.active, state.gen == snapshot.gen else { return }
                if state.seq == snapshot.seq || self.engine?.isRunning != true {
                    self.performRebuildLocked(inputSampleRate: state.sr, generation: state.gen, allowRetry: true)
                }
            }
        }
    }

    private func performRebuildLocked(inputSampleRate sr: Int, generation expectedGen: UInt64, allowRetry: Bool) {
        let setup: (valid: Bool, cb: (@Sendable (Bool) -> Void)?, seq: UInt64) = stateLock.withLock {
            guard sessionActive, startGeneration == expectedGen else {
                return (false, nil, 0)
            }
            isRebuilding = true
            rebuildPending = false
            retryPending = false
            lastCapturedFrameUptime = nil
            playbackFlushGeneration &+= 1
            scheduledPlaybackBuffers = 0
            playbackCushion.flush()
            rebuildSequence &+= 1
            lastRebuildUptime = Self.monotonicNow()
            return (true, onInterruptionCallback, rebuildSequence)
        }
        guard setup.valid else { return }
        let cb = setup.cb
        let mySeq = setup.seq

        defer {
            stateLock.withLock {
                isRebuilding = false
                lastRebuildUptime = Self.monotonicNow()
            }
        }

        // Remove old engine's config-change observer BEFORE configureAudioSession() so old engine never fires during teardown.
        if let prevConfigObs = configChangeObserver {
            NotificationCenter.default.removeObserver(prevConfigObs)
            configChangeObserver = nil
        }
        engine?.inputNode.removeTap(onBus: 0)
        playerNode?.stop()
        engine?.stop()
        do {
            try configureAudioSession()
            try startEngineGraph(inputSampleRate: sr)
            let routeName = Self.activeInputRouteName()
            stateLock.withLock {
                isRunning = true
                pausedByInterruption = false
                retryPending = false
                diagnostics.isRunning = true
                diagnostics.lastAudioError = nil
                diagnostics.inputRouteName = routeName
            }
            publishDiagnostics(force: true)
            cb?(false)
        } catch {
            let routeName = Self.activeInputRouteName()
            stateLock.withLock {
                diagnostics.inputRouteName = routeName
                diagnostics.lastAudioError = error.localizedDescription
                diagnostics.isRunning = false
            }
            publishDiagnostics(force: true)

            if allowRetry {
                // Transient route transition (e.g., Bluetooth HFP handoff): retry once after 0.35s
                // ONLY if no newer rebuild has already succeeded in the meantime.
                stateLock.withLock {
                    retryPending = true
                }
                audioQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    guard let self else { return }
                    let shouldRetry: Bool = self.stateLock.withLock {
                        self.retryPending = false
                        return self.sessionActive
                            && self.startGeneration == expectedGen
                            && !self.isRebuilding
                            && self.rebuildSequence == mySeq
                    }
                    if shouldRetry && self.engine?.isRunning != true {
                        self.performRebuildLocked(inputSampleRate: sr, generation: expectedGen, allowRetry: false)
                    }
                }
                return
            }

            stateLock.withLock {
                isRunning = false
                pausedByInterruption = true
                retryPending = false
                diagnostics.isRunning = false
            }
            publishDiagnostics(force: true)
            cb?(true)
        }
    }

    private func teardownLocked() {
        stateLock.withLock {
            sessionActive = false
            isRunning = false
            isRebuilding = false
            rebuildPending = false
            retryPending = false
            lastCapturedFrameUptime = nil
            lastRouteConfigRebuildUptime = -1_000
            builtInputSampleRate = 0
            builtInputChannelCount = 0
            builtInputRouteName = ""
            pausedByInterruption = false
            scheduledPlaybackBuffers = 0
            playbackFlushGeneration &+= 1
            playbackCushion.flush()
            onMicCallback = nil
            onInterruptionCallback = nil
            diagnostics.isRunning = false
        }

        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }
        if let obs = routeChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            routeChangeObserver = nil
        }
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            configChangeObserver = nil
        }
        if let obs = mediaServicesResetObserver {
            NotificationCenter.default.removeObserver(obs)
            mediaServicesResetObserver = nil
        }

        engine?.inputNode.removeTap(onBus: 0)
        playerNode?.stop()
        engine?.stop()
        engine = nil
        playerNode = nil
        heldPlaybackBuffers.removeAll()
        inputConverter.reset()
        playbackFormat = nil
        outputConverters.removeAll()

        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
