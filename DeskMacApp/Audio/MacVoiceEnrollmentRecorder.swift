import AVFoundation
import DeskCore
import Foundation
import Observation

/// RAM-only 16 kHz mono PCM16 voiceprint enrollment recorder for macOS.
/// Never writes any audio file to disk and zeroes its internal PCM accumulator on completion or cancel.
@MainActor
@Observable
final class MacVoiceEnrollmentRecorder {
    private(set) var isRecording: Bool = false
    private(set) var isStarting: Bool = false
    private(set) var recordedSeconds: Double = 0
    private(set) var currentLevel: Float = 0
    var errorMessage: String?

    var canStopAndEnroll: Bool {
        isRecording && recordedSeconds >= SpeakerEnrollmentPolicy.minDurationSeconds
    }

    private var activeCapture: MacCaptureWorker?

    func start(onAutoCapReached: @escaping @MainActor (Data) -> Void) async {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        errorMessage = nil

        let granted = await requestMicrophonePermission()
        guard granted else {
            errorMessage = "Microphone access is required to record a voiceprint clip. Enable Desk in System Settings > Privacy & Security > Microphone."
            return
        }
        guard !isRecording, activeCapture == nil else { return }

        let worker = MacCaptureWorker()
        do {
            try worker.start(
                onMeterUpdate: { [weak self] seconds, rms in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeCapture === worker else { return }
                        self.recordedSeconds = seconds
                        self.currentLevel = rms
                    }
                },
                onCapReached: { [weak self] pcm16 in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeCapture === worker else { return }
                        self.finishStateAfterStop()
                        onAutoCapReached(pcm16)
                    }
                }
            )
            activeCapture = worker
            isRecording = true
            recordedSeconds = 0
            currentLevel = 0
        } catch {
            worker.cancelAndWipe()
            errorMessage = error.localizedDescription
        }
    }

    func stopAndTakePCM16() -> Data? {
        guard let worker = activeCapture else { return nil }
        let (pcm16, duration) = worker.stopAndTakePCM16()
        finishStateAfterStop()
        guard duration >= SpeakerEnrollmentPolicy.minDurationSeconds, !pcm16.isEmpty else {
            errorMessage = "Record at least 3 seconds of natural speech."
            return nil
        }
        return pcm16
    }

    func cancel() {
        activeCapture?.cancelAndWipe()
        finishStateAfterStop()
    }

    private func finishStateAfterStop() {
        activeCapture = nil
        isRecording = false
        recordedSeconds = 0
        currentLevel = 0
    }

    private func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                AVCaptureDevice.requestAccess(for: .audio) { ok in
                    cont.resume(returning: ok)
                }
            }
        default:
            return false
        }
    }
}

private final class MacCaptureWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var buffer = SpeakerEnrollmentBuffer()
    private var cachedSrcRate: Double = 0
    private var cachedMonoFmt: AVAudioFormat?
    private var cachedDstFmt: AVAudioFormat?
    private var cachedConverter: AVAudioConverter?
    private var isStopped = false
    private var lastMeterPushUptime: TimeInterval = -1_000
    private var onMeterUpdate: (@Sendable (Double, Float) -> Void)?
    private var onCapReached: (@Sendable (Data) -> Void)?

    deinit {
        cancelAndWipe()
    }

    func start(
        onMeterUpdate: @escaping @Sendable (Double, Float) -> Void,
        onCapReached: @escaping @Sendable (Data) -> Void
    ) throws {
        do {
            try buildAndStart(enableVPIO: true, onMeterUpdate: onMeterUpdate, onCapReached: onCapReached)
        } catch {
            try buildAndStart(enableVPIO: false, onMeterUpdate: onMeterUpdate, onCapReached: onCapReached)
        }
    }

    private func buildAndStart(
        enableVPIO: Bool,
        onMeterUpdate: @escaping @Sendable (Double, Float) -> Void,
        onCapReached: @escaping @Sendable (Data) -> Void
    ) throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        if enableVPIO {
            try inputNode.setVoiceProcessingEnabled(true)
            inputNode.isVoiceProcessingBypassed = false
        }

        var hwFormat = inputNode.outputFormat(forBus: 0)
        if hwFormat.sampleRate <= 0 || hwFormat.channelCount == 0 {
            engine.prepare()
            hwFormat = inputNode.outputFormat(forBus: 0)
        }
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw NSError(
                domain: "DeskMacEnrollment",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No active microphone input device was found on this Mac."]
            )
        }

        lock.withLock {
            self.engine = engine
            self.isStopped = false
            self.onMeterUpdate = onMeterUpdate
            self.onCapReached = onCapReached
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] audioBuffer, _ in
            self?.processTapBuffer(audioBuffer)
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            engine.stop()
            throw error
        }
    }

    func stopAndTakePCM16() -> (Data, Double) {
        let (eng, pcm, duration): (AVAudioEngine?, Data, Double) = lock.withLock {
            isStopped = true
            onMeterUpdate = nil
            onCapReached = nil
            let dur = buffer.durationSeconds
            let taken = buffer.takeAndWipe()
            let currentEngine = engine
            engine = nil
            cachedConverter = nil
            cachedMonoFmt = nil
            cachedDstFmt = nil
            cachedSrcRate = 0
            return (currentEngine, taken, dur)
        }
        Self.teardownAudio(eng)
        return (pcm, duration)
    }

    func cancelAndWipe() {
        let eng: AVAudioEngine? = lock.withLock {
            isStopped = true
            onMeterUpdate = nil
            onCapReached = nil
            buffer.wipe()
            let currentEngine = engine
            engine = nil
            cachedConverter = nil
            cachedMonoFmt = nil
            cachedDstFmt = nil
            cachedSrcRate = 0
            return currentEngine
        }
        Self.teardownAudio(eng)
    }

    private static func teardownAudio(_ eng: AVAudioEngine?) {
        if let eng {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }
    }

    private func processTapBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        guard let pcm16 = convertTo16kMonoPCM16(audioBuffer), !pcm16.isEmpty else { return }
        let rms = AudioFrameCodec.normalizedRMS(pcm16: pcm16)
        let nowUptime = ProcessInfo.processInfo.systemUptime

        enum Action {
            case none
            case meter(Double, Float, @Sendable (Double, Float) -> Void)
            case capped(AVAudioEngine?, Data, @Sendable (Data) -> Void)
        }

        let action: Action = lock.withLock {
            guard !isStopped else { return .none }
            let hitCap = buffer.append(pcm16: pcm16)
            if hitCap {
                isStopped = true
                let cb = onCapReached
                onCapReached = nil
                onMeterUpdate = nil
                let taken = buffer.takeAndWipe()
                let currentEngine = engine
                engine = nil
                cachedConverter = nil
                cachedMonoFmt = nil
                cachedDstFmt = nil
                cachedSrcRate = 0
                if let cb {
                    return .capped(currentEngine, taken, cb)
                }
                return .none
            }
            if (nowUptime - lastMeterPushUptime) >= 0.06, let cb = onMeterUpdate {
                lastMeterPushUptime = nowUptime
                return .meter(buffer.durationSeconds, rms, cb)
            }
            return .none
        }

        switch action {
        case .none:
            break
        case .meter(let seconds, let level, let cb):
            cb(seconds, level)
        case .capped(let eng, let taken, let cb):
            // Never call removeTap()/stop() synchronously inside AVAudioEngine's own tap callback
            // (deadlock risk). Deliver the clip immediately and tear down the engine off-thread.
            cb(taken)
            DispatchQueue.global(qos: .userInitiated).async {
                Self.teardownAudio(eng)
            }
        }
    }

    private func convertTo16kMonoPCM16(_ buffer: AVAudioPCMBuffer) -> Data? {
        let frameCount = Int(buffer.frameLength)
        let srcFormat = buffer.format
        let srcRate = srcFormat.sampleRate
        let channels = Int(srcFormat.channelCount)
        guard frameCount > 0, srcRate > 0, channels > 0 else { return nil }

        let mono = extractChannelZeroFloat32(buffer: buffer, frameCount: frameCount, channels: channels)
        guard !mono.isEmpty else { return nil }

        let dstRate = Double(SpeakerEnrollmentPolicy.sampleRate)
        if abs(srcRate - dstRate) < 1.0 {
            var int16Samples = [Int16](repeating: 0, count: frameCount)
            for i in 0..<frameCount {
                let clamped = max(-1.0 as Float, min(1.0 as Float, mono[i]))
                let scaled = clamped < 0 ? (clamped * 32768.0) : (clamped * 32767.0)
                int16Samples[i] = Int16(max(-32768, min(32767, Int(scaled.rounded()))))
            }
            return int16Samples.withUnsafeBytes { Data($0) }
        }

        return lock.withLock {
            guard !isStopped else { return nil }
            let monoFmt: AVAudioFormat
            let dstFmt: AVAudioFormat
            let converter: AVAudioConverter

            if cachedSrcRate == srcRate,
               let existingMono = cachedMonoFmt,
               let existingDst = cachedDstFmt,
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
                    return nil
                }
                newConv.reset()
                cachedSrcRate = srcRate
                cachedMonoFmt = newMono
                cachedDstFmt = newDst
                cachedConverter = newConv
                monoFmt = newMono
                dstFmt = newDst
                converter = newConv
            }

            guard let inBuf = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: AVAudioFrameCount(frameCount)),
                  let inPtr = inBuf.floatChannelData?[0]
            else { return nil }
            inBuf.frameLength = AVAudioFrameCount(frameCount)
            mono.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    memcpy(inPtr, base, frameCount * MemoryLayout<Float>.size)
                }
            }

            let outCap = AVAudioFrameCount(ceil(Double(frameCount) * (dstRate / srcRate))) + 64
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFmt, frameCapacity: outCap) else { return nil }
            var supplied = false
            var convErr: NSError?
            let status = converter.convert(to: outBuf, error: &convErr) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return inBuf
            }
            guard status != .error, outBuf.frameLength > 0, let outPtr = outBuf.int16ChannelData?[0] else {
                return nil
            }
            return Data(bytes: outPtr, count: Int(outBuf.frameLength) * MemoryLayout<Int16>.size)
        }
    }

    private func extractChannelZeroFloat32(buffer: AVAudioPCMBuffer, frameCount: Int, channels: Int) -> [Float] {
        var out = [Float](repeating: 0, count: frameCount)
        let interleaved = buffer.format.isInterleaved
        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            guard let channelData = buffer.floatChannelData else { return [] }
            let src = channelData[0]
            if !interleaved || channels == 1 {
                out.withUnsafeMutableBytes { dstRaw in
                    if let base = dstRaw.baseAddress {
                        memcpy(base, src, frameCount * MemoryLayout<Float>.size)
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
            return []
        }
    }
}
