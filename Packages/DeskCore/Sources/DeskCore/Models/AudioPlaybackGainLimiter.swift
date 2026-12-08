import Foundation

/// Zero-allocation Float32 playback gain stage with a C1-smooth `tanh` soft-clipping limiter
/// above the `0.85` knee so boosted Live Voice playback (+8 dB up to 250%) amplifies quiet
/// upstream speech cleanly without harsh digital clipping or distorting VPIO AEC references.
public enum AudioPlaybackGainLimiter {
    /// Linear region ceiling before soft-knee compression engages on boosted signals.
    public static let softKneeThreshold: Float = 0.85
    /// Asymptotic peak limit (leaves ~0.09 dBFS digital headroom for DAC / VPIO AEC stability).
    public static let softCeiling: Float = 0.99
    /// Ramp length in samples (~2.6 ms at 48 kHz) when gain changes live mid-call to prevent zipper clicks.
    public static let gainRampSamples: Int = 128

    /// Sanitizes and clamps a requested linear gain into the supported Live Voice playback range (`0.25...2.5`).
    @inlinable
    public static func clampedGain(_ gain: Float) -> Float {
        guard gain.isFinite else { return Float(DeskFeatureSettings.defaultLiveVoiceVolume) }
        return min(
            Float(DeskFeatureSettings.maxLiveVoiceVolume),
            max(Float(DeskFeatureSettings.minLiveVoiceVolume), gain)
        )
    }

    /// Processes a single Float32 PCM sample with linear scaling and (when `gain > 1.0`) a smooth
    /// `tanh` soft-limiter above `softKneeThreshold` (`0.85`) bounded strictly within `[-0.99, 0.99]`.
    @inlinable
    public static func processSample(_ sample: Float, gain: Float) -> Float {
        guard sample.isFinite else { return 0 }
        let safeGain = clampedGain(gain)
        let scaled = sample * safeGain

        if safeGain <= 1.0 {
            return max(-1.0, min(1.0, scaled))
        }

        let magnitude = abs(scaled)
        if magnitude <= softKneeThreshold {
            return scaled
        }

        let headroom = softCeiling - softKneeThreshold
        let excess = magnitude - softKneeThreshold
        let limited = softKneeThreshold + headroom * tanhf(excess / headroom)
        let bounded = min(softCeiling, limited)
        return scaled < 0 ? -bounded : bounded
    }

    /// Applies playback gain and soft limiting in place on a Float32 PCM buffer.
    /// When `startGain != targetGain`, smoothly ramps gain over up to `gainRampSamples` frames.
    public static func applyInPlace(
        samples: UnsafeMutablePointer<Float>,
        count: Int,
        startGain: Float,
        targetGain: Float
    ) {
        guard count > 0 else { return }
        let g0 = clampedGain(startGain)
        let g1 = clampedGain(targetGain)

        if abs(g1 - g0) < 0.0001 {
            // Fast path when steady at 1.0x: only guard against NaN/Inf or resampler overshoot > 1.0.
            if abs(g1 - 1.0) < 0.0001 {
                for i in 0..<count {
                    let s = samples[i]
                    if !s.isFinite {
                        samples[i] = 0
                    } else if s > 1.0 {
                        samples[i] = 1.0
                    } else if s < -1.0 {
                        samples[i] = -1.0
                    }
                }
                return
            }

            for i in 0..<count {
                samples[i] = processSample(samples[i], gain: g1)
            }
            return
        }

        let rampCount = min(count, gainRampSamples)
        let denom = Float(rampCount)
        for i in 0..<rampCount {
            let t = Float(i + 1) / denom
            let gain = g0 + (g1 - g0) * t
            samples[i] = processSample(samples[i], gain: gain)
        }
        if rampCount < count {
            for i in rampCount..<count {
                samples[i] = processSample(samples[i], gain: g1)
            }
        }
    }

    /// Convenience non-mutating array helper for unit tests and inspection.
    public static func process(_ samples: [Float], gain: Float) -> [Float] {
        var copy = samples
        copy.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            applyInPlace(samples: base, count: buf.count, startGain: gain, targetGain: gain)
        }
        return copy
    }

    /// Formats a volume multiplier (`0.25...2.5`) as a whole percentage string (e.g. `"100%"`, `"185%"`).
    public static func formattedPercent(_ volume: Double) -> String {
        let clamped = DeskFeatureSettings.clampedLiveVoiceVolume(volume)
        return "\(Int((clamped * 100.0).rounded()))%"
    }

    /// Returns `true` when playback gain is boosted above unity (`100%`).
    public static func isBoosted(_ volume: Double) -> Bool {
        DeskFeatureSettings.clampedLiveVoiceVolume(volume) > 1.005
    }

    /// Returns `true` when playback gain is effectively at default unity (`100%`).
    public static func isDefault(_ volume: Double) -> Bool {
        abs(DeskFeatureSettings.clampedLiveVoiceVolume(volume) - DeskFeatureSettings.defaultLiveVoiceVolume) < 0.005
    }

    /// SF Symbol representing the current playback volume tier.
    public static func symbolName(for volume: Double) -> String {
        let clamped = DeskFeatureSettings.clampedLiveVoiceVolume(volume)
        if clamped < 0.65 {
            return "speaker.wave.1.fill"
        }
        if clamped <= 1.25 {
            return "speaker.wave.2.fill"
        }
        return "speaker.wave.3.fill"
    }
}
