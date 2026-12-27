import AVFoundation
import CoreAudio
import DeskCore
import Foundation
import os

/// Thread-safe mono Float32 downmixer + sample-rate-keyed `AVAudioConverter` for `installTap(..., format: nil)`.
/// Matches `IOSMonoPCM16Converter` so macOS handles multi-channel USB/aggregate/VPIO inputs and Bluetooth HFP cleanly.
private final class MacMonoPCM16Converter: @unchecked Sendable {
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

        let monoFloatSamples = extractChannelZeroFloat32(buffer: buffer, frameCount: frameCount, channels: channels)
        guard !monoFloatSamples.isEmpty else {
            return .failure(
                NSError(
                    domain: "DeskMacAudio",
                    code: 10,
                    userInfo: [NSLocalizedDescriptionKey: "Unsupported macOS audio tap format (\(srcFormat.commonFormat.rawValue))."]
                )
            )
        }

        let dstRate = Double(targetSampleRate)

        // Direct fast-path when native input rate already matches target (e.g. 16 kHz Bluetooth HFP).
        if abs(srcRate - dstRate) < 1.0 {
            var int16Samples = [Int16](repeating: 0, count: frameCount)
            for i in 0..<frameCount {
                let clamped = max(-1.0 as Float, min(1.0 as Float, monoFloatSamples[i]))
                let scaled = clamped < 0 ? (clamped * 32768.0) : (clamped * 32767.0)
                int16Samples[i] = Int16(max(-32768, min(32767, Int(scaled.rounded()))))
            }
            return .success(int16Samples.withUnsafeBytes { Data($0) })
        }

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
                            domain: "DeskMacAudio",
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
                    domain: "DeskMacAudio",
                    code: 12,
                    userInfo: [NSLocalizedDescriptionKey: "macOS audio resampler error at \(Int(srcRate)) Hz."]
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

/// Full-duplex macOS audio engine using `AVAudioEngine` (no `AVAudioSession`).
/// - Installs input tap with `format: nil` and lazily extracts channel 0 + resamples to 16 kHz mono Int16 PCM.
/// - Enables hardware VoiceProcessingIO (AEC/AGC) when supported, falling back cleanly when a virtual/aggregate device refuses VPIO.
/// - Serializes overlapping `start()` calls with a generation token, retries transient device rebuilds once after 0.35s,
///   and reports live input device, sample rate, VPIO state, captured frame count, and audio errors.
public final class MacAudioDuplexEngine: AudioDuplexEngine, @unchecked Sendable {
    private static let log = Logger(subsystem: "dev.jn04.desk.mac", category: "audio")
    private let stateLock = NSLock()
    private let audioQueue = DispatchQueue(label: "dev.jn04.desk.mac.audio", qos: .userInteractive)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let queueValue: UInt8 = 1

    private let inputConverter = MacMonoPCM16Converter()
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var outputConverters: [Int: (AVAudioFormat, AVAudioConverter)] = [:]
    private var playbackFormat: AVAudioFormat?

    private var startGeneration: UInt64 = 0
    private var rebuildSequence: UInt64 = 0
    private var rebuildPending = false
    private var sessionActive = false
    private var isRunning = false
    private var isRebuilding = false
    private var lastRebuildUptime: TimeInterval = -1_000
    private var lastCapturedFrameUptime: TimeInterval?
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

    private var diagnostics = AudioDuplexDiagnostics()
    private var lastDiagnosticsPushUptime: TimeInterval = -1_000
    private var onMicCallback: (@Sendable (Data, Float) -> Void)?
    private var onInterruptionCallback: (@Sendable (Bool) -> Void)?
    private var onDiagnosticsCallback: (@Sendable (AudioDuplexDiagnostics) -> Void)?
    private var onPlayoutDrainedCallback: (@Sendable () -> Void)?
    private var onPlaybackReleasedCallback: (@Sendable () -> Void)?
    private var configChangeObserver: NSObjectProtocol?

    private static func monotonicNow() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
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
                domain: "DeskMacAudio",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: "Microphone access is required for Live Voice. Enable Desk in System Settings > Privacy & Security > Microphone."
                ]
            )
        }

        let stillCurrent: Bool = stateLock.withLock { startGeneration == myGen }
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

                    try self.startEngineGraph(inputSampleRate: inputSampleRate)

                    let deviceName = Self.defaultInputDeviceName()
                    let micMode = Self.currentMicrophoneModeName()
                    self.stateLock.withLock {
                        self.sessionActive = true
                        self.isRunning = true
                        self.rebuildPending = false
                        self.lastRebuildUptime = Self.monotonicNow()
                        self.lastCapturedFrameUptime = nil
                        self.diagnostics.isRunning = true
                        self.diagnostics.lastAudioError = nil
                        self.diagnostics.inputRouteName = deviceName
                        self.diagnostics.microphoneModeName = micMode
                    }
                    self.publishDiagnostics(force: true)

                    cont.resume(returning: ())
                } catch {
                    let deviceName = Self.defaultInputDeviceName()
                    self.stateLock.withLock {
                        self.diagnostics.isRunning = false
                        self.diagnostics.lastAudioError = error.localizedDescription
                        self.diagnostics.inputRouteName = deviceName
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

    public func resumeIfNeeded() {
        resumeIfNeeded(force: false)
    }

    public func resumeIfNeeded(force: Bool) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            let nowUptime = Self.monotonicNow()
            let (active, running, sr, gen, stalledMic): (Bool, Bool, Int, UInt64, Bool) = self.stateLock.withLock {
                let baseline = self.lastCapturedFrameUptime ?? self.lastRebuildUptime
                let micStalled = self.isRunning && (nowUptime - baseline) >= 2.0
                return (
                    self.sessionActive,
                    self.isRunning,
                    self.inputSampleRate,
                    self.startGeneration,
                    micStalled
                )
            }
            guard active else { return }
            if force || !running || self.engine?.isRunning != true || stalledMic {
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
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    cont.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    static func defaultInputDeviceName() -> String {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else {
            return "Mac Mic"
        }

        var cfName: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let nameStatus = AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &nameSize, &cfName)
        if nameStatus == noErr, let str = cfName?.takeRetainedValue() as String? {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "Mac Mic"
    }

    private func startEngineGraph(inputSampleRate: Int) throws {
        if let prevConfigObs = configChangeObserver {
            NotificationCenter.default.removeObserver(prevConfigObs)
            configChangeObserver = nil
        }

        // Krisp already processes its own signal: Apple's voice processing on top would be a second DSP pass.
        // Device changes rebuild the graph through here, so the choice follows the current input.
        if KrispGuardHelper.isKrispDevice(Self.defaultInputDeviceName()) {
            Self.log.info("Default input is Krisp: Apple voice processing (VPIO) stays off.")
            try buildAndStartEngine(inputSampleRate: inputSampleRate, enableVoiceProcessing: false)
            return
        }

        // Attempt hardware VoiceProcessingIO (AEC/AGC) first; if enabling VPIO or starting the VPIO graph
        // fails (for example on virtual/BlackHole/aggregate devices), cleanly retry without VPIO.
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
        let playSampleRate = outputFormat.sampleRate > 0
            ? outputFormat.sampleRate
            : (mixerFormat.sampleRate > 0 ? mixerFormat.sampleRate : 48_000)
        guard let playFmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: playSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw NSError(
                domain: "DeskMacAudio",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Could not initialize macOS playback format."]
            )
        }

        engine.connect(player, to: engine.mainMixerNode, format: playFmt)

        var hwInputFormat = inputNode.outputFormat(forBus: 0)
        if hwInputFormat.sampleRate <= 0 || hwInputFormat.channelCount == 0 {
            engine.prepare()
            hwInputFormat = inputNode.outputFormat(forBus: 0)
        }
        guard hwInputFormat.sampleRate > 0, hwInputFormat.channelCount > 0 else {
            throw NSError(
                domain: "DeskMacAudio",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "No active microphone input device was found on this Mac."]
            )
        }

        inputConverter.reset()

        // Use `format: nil` so AVAudioEngine delivers buffers in the device's actual runtime format
        // and lazily downmixes channel 0 + resamples to target mono Int16 PCM.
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

        // Only store active references and install config-change observer after `engine.start()` succeeds.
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

        let deviceName = Self.defaultInputDeviceName()
        let micMode = Self.currentMicrophoneModeName()
        let postStartFormat = inputNode.outputFormat(forBus: 0)
        let recordedRate = postStartFormat.sampleRate > 0 ? postStartFormat.sampleRate : hwInputFormat.sampleRate
        let recordedChannels = postStartFormat.channelCount > 0 ? Int(postStartFormat.channelCount) : Int(hwInputFormat.channelCount)
        let vpioActive = enableVoiceProcessing && inputNode.isVoiceProcessingEnabled
        stateLock.withLock {
            self.diagnostics.inputRouteName = deviceName
            self.diagnostics.inputSampleRate = recordedRate
            self.diagnostics.inputChannelCount = recordedChannels
            self.diagnostics.voiceProcessingEnabled = vpioActive
            self.diagnostics.microphoneModeName = micMode
            self.diagnostics.isRunning = true
            self.diagnostics.lastAudioError = nil
            self.lastRebuildUptime = Self.monotonicNow()
        }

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

    private func rebuildGraphSafely(isEngineConfigChange: Bool = false, sourceEngine: AVAudioEngine? = nil) {
        audioQueue.async { [weak self] in
            guard let self else { return }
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

            // Never drop a config change inside the 0.4s debounce window: coalesce into one trailing rebuild.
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

        if let prevConfigObs = configChangeObserver {
            NotificationCenter.default.removeObserver(prevConfigObs)
            configChangeObserver = nil
        }
        engine?.inputNode.removeTap(onBus: 0)
        playerNode?.stop()
        engine?.stop()
        do {
            try startEngineGraph(inputSampleRate: sr)
            let deviceName = Self.defaultInputDeviceName()
            stateLock.withLock {
                isRunning = true
                diagnostics.isRunning = true
                diagnostics.lastAudioError = nil
                diagnostics.inputRouteName = deviceName
            }
            publishDiagnostics(force: true)
            cb?(false)
        } catch {
            let deviceName = Self.defaultInputDeviceName()
            stateLock.withLock {
                diagnostics.inputRouteName = deviceName
                diagnostics.lastAudioError = error.localizedDescription
                diagnostics.isRunning = false
            }
            publishDiagnostics(force: true)

            if allowRetry {
                audioQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                    guard let self else { return }
                    let shouldRetry: Bool = self.stateLock.withLock {
                        self.sessionActive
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
            lastCapturedFrameUptime = nil
            scheduledPlaybackBuffers = 0
            playbackFlushGeneration &+= 1
            playbackCushion.flush()
            onMicCallback = nil
            onInterruptionCallback = nil
            diagnostics.isRunning = false
        }

        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            configChangeObserver = nil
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
    }
}
