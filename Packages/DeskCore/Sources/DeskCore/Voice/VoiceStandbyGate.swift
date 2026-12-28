import Foundation

/// Decides on this device whether a microphone frame is the person speaking (JND-146). `VoiceUplinkDTX` uses it
/// in place of its fixed loudness limit while Quiet Standby is on.
///
/// It follows the noise of the room and the usual loudness of the person, so a fan or people talking further
/// away stay below the limit. It judges loudness and voice pitch, not who speaks: that is the Speaker Gate.
/// When in doubt it lets sound through. The limit never rises above `surelySpeech`, and sound that goes on
/// without a pitch, such as a whisper, gets through after a moment. All loudness is `AudioFrameCodec.normalizedRMS`.
public struct VoiceStandbyGate: Sendable, Equatable {
    /// The level that Desk takes for speech everywhere else.
    static let surelySpeech = VoiceAudioPump.userSpeechStartRMSThreshold
    static let quietest = VoiceUplinkDTX.defaultSilenceThreshold
    /// Sound kept from before the first word.
    static let preRoll: TimeInterval = 0.5
    /// Pauses between words stay in.
    static let hangover: TimeInterval = 0.6

    private static let voicedOnset: TimeInterval = 0.04
    private static let loudOnset: TimeInterval = 0.06
    private static let unvoicedOnset: TimeInterval = 0.4
    private static let pitchWindow: TimeInterval = 0.04
    private static let voicedCorrelation: Float = 0.5

    private(set) var noiseFloor: Float = quietest / 2
    private(set) var voiceLevel: Float = 0
    /// How long the frames in a row have been voiced, loud, or just above the limit.
    private var voicedFor: TimeInterval = 0
    private var loudFor: TimeInterval = 0
    private var aboveFor: TimeInterval = 0
    /// The last samples, for the pitch of short frames.
    private var recent: [Float] = []

    public init() {}

    /// What a frame must reach to count as the person's own voice.
    var threshold: Float {
        min(Self.surelySpeech, max(Self.quietest, noiseFloor * 2.5, voiceLevel * 0.2))
    }

    /// `isOpen` says whether sound is being sent now. It takes less to go on than to begin.
    mutating func isSpeech(pcm16: Data, rms: Float, sampleRate: Int, isOpen: Bool) -> Bool {
        let duration = Self.duration(ofBytes: pcm16.count, sampleRate: sampleRate)
        let limit = threshold
        let isAbove = rms >= limit
        remember(pcm16, sampleRate: sampleRate)
        let isVoiced = isAbove && correlation(sampleRate: sampleRate) >= Self.voicedCorrelation
        voicedFor = isVoiced ? voicedFor + duration : 0
        loudFor = rms >= Self.surelySpeech ? loudFor + duration : 0
        aboveFor = isAbove ? aboveFor + duration : 0
        learn(rms: rms, isVoiced: isVoiced, duration: duration)

        if isOpen { return rms >= max(limit * 0.6, min(noiseFloor * 1.5, Self.surelySpeech)) }
        // A hair less, as durations do not add up exactly.
        let slack = 0.001
        return voicedFor >= Self.voicedOnset - slack
            || loudFor >= Self.loudOnset - slack
            || aboveFor >= Self.unvoicedOnset - slack
    }

    /// Starts over with the next frame, and keeps what was learned. Also for frames that Echo Guard holds back:
    /// they hold the reply of the agent, and nothing is learned from them.
    mutating func skipFrame() {
        voicedFor = 0
        loudFor = 0
        aboveFor = 0
        recent.removeAll(keepingCapacity: true)
    }

    static func duration(ofBytes count: Int, sampleRate: Int) -> TimeInterval {
        Double(count / 2) / Double(max(1, sampleRate))
    }

    /// The floor falls at once and rises by a quarter per second, so words with gaps do not lift it. The voice
    /// level follows the loudest words and halves in about five minutes.
    private mutating func learn(rms: Float, isVoiced: Bool, duration: TimeInterval) {
        let seconds = Float(min(duration, 1))
        noiseFloor = rms < noiseFloor ? max(rms, 0.0005) : min(rms, noiseFloor * (1 + 0.25 * seconds))
        voiceLevel *= 1 - 0.0023 * seconds
        if isVoiced, rms >= Self.surelySpeech { voiceLevel = max(voiceLevel, rms) }
    }

    private mutating func remember(_ pcm16: Data, sampleRate: Int) {
        pcm16.withUnsafeBytes { raw in
            for offset in stride(from: 0, to: raw.count - 1, by: 2) {
                recent.append(Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))))
            }
        }
        let limit = Int(Double(max(1, sampleRate)) * Self.pitchWindow)
        if recent.count > limit { recent.removeFirst(recent.count - limit) }
    }

    /// How much the sound repeats itself at the pitch of a human voice, 0 to 1.
    private func correlation(sampleRate: Int) -> Float {
        // Half the usual 16 kHz is plenty for pitches up to 400 Hz.
        let step = max(1, sampleRate / 8_000)
        let rate = sampleRate / step
        var samples = stride(from: 0, to: recent.count - step + 1, by: step).map { start in
            recent[start..<(start + step)].reduce(0, +)
        }
        let shortest = rate / 400
        let longest = min(rate / 70, samples.count / 2)
        guard shortest > 0, longest > shortest else { return 0 }
        let mean = samples.reduce(0, +) / Float(samples.count)
        for index in samples.indices { samples[index] -= mean }

        var best: Float = 0
        for lag in shortest...longest {
            var product: Float = 0, first: Float = 0, second: Float = 0
            for index in 0..<(samples.count - lag) {
                let a = samples[index], b = samples[index + lag]
                product += a * b
                first += a * a
                second += b * b
            }
            let energy = (first * second).squareRoot()
            if energy > 0 { best = max(best, product / energy) }
        }
        return best
    }
}
