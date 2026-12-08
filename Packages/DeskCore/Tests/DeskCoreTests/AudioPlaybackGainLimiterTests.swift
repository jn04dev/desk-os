import Foundation
import Testing
@testable import DeskCore

@Suite("AudioPlaybackGainLimiter")
struct AudioPlaybackGainLimiterTests {
    private func makeDefaults(_ name: String) -> UserDefaults {
        let suiteName = "dev.jn04.desk.tests.voicevol.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test("Preserves silence and passes unity 1.0x in-range samples through transparently")
    func unityAndSilenceBehavior() {
        let input: [Float] = [-1.0, -0.92, -0.5, 0.0, 0.25, 0.85, 0.96, 1.0]
        let out = AudioPlaybackGainLimiter.process(input, gain: 1.0)
        for (a, b) in zip(input, out) {
            #expect(abs(a - b) < 1e-6)
        }

        // Clamps resampler overshoot > 1.0 and sanitizes non-finite values
        let edgeOut = AudioPlaybackGainLimiter.process([1.25, -1.4, .nan, .infinity, -.infinity], gain: 1.0)
        #expect(edgeOut[0] == 1.0)
        #expect(edgeOut[1] == -1.0)
        #expect(edgeOut[2] == 0.0)
        #expect(edgeOut[3] == 0.0)
        #expect(edgeOut[4] == 0.0)
    }

    @Test("Attenuates linearly for gain below 1.0 down to 0.25 floor")
    func linearAttenuationAndFloorClamp() {
        let outHalf = AudioPlaybackGainLimiter.process([-0.8, -0.4, 0.0, 0.4, 0.8], gain: 0.5)
        #expect(abs(outHalf[0] - (-0.4)) < 1e-6)
        #expect(abs(outHalf[1] - (-0.2)) < 1e-6)
        #expect(outHalf[2] == 0.0)
        #expect(abs(outHalf[3] - 0.2) < 1e-6)
        #expect(abs(outHalf[4] - 0.4) < 1e-6)

        // Gain below min (0.25) clamps to 0.25; non-finite gain defaults to 1.0
        let outClampedLow = AudioPlaybackGainLimiter.processSample(0.8, gain: 0.01)
        #expect(abs(outClampedLow - 0.2) < 1e-6)

        let outNaNGain = AudioPlaybackGainLimiter.processSample(0.4, gain: .nan)
        #expect(abs(outNaNGain - 0.4) < 1e-6)
    }

    @Test("Boosts quiet speech linearly below 0.85 knee and soft-limits peaks smoothly without clipping")
    func boostLinearBelowKneeAndSoftLimitedAboveKnee() {
        // Quiet speech (0.20) at 2.5x boost (+8 dB) -> 0.50 (strictly linear below 0.85 knee)
        let quietBoosted = AudioPlaybackGainLimiter.processSample(0.20, gain: 2.5)
        #expect(abs(quietBoosted - 0.50) < 1e-6)

        // Exact knee boundary: 0.34 * 2.5 = 0.85 -> still exact 0.85
        let atKnee = AudioPlaybackGainLimiter.processSample(0.34, gain: 2.5)
        #expect(abs(atKnee - 0.85) < 1e-6)

        // Just above knee is C1-continuous and monotonically increasing, strictly bounded <= 0.99
        var prev: Float = 0.0
        for step in 1...100 {
            let sample = Float(step) / 100.0
            let boosted = AudioPlaybackGainLimiter.processSample(sample, gain: 2.5)
            #expect(boosted > prev || (boosted >= 0.9899 && boosted <= AudioPlaybackGainLimiter.softCeiling))
            #expect(boosted <= AudioPlaybackGainLimiter.softCeiling)
            #expect(boosted.isFinite)

            // Odd symmetry: f(-x) == -f(x) (zero DC offset)
            let negBoosted = AudioPlaybackGainLimiter.processSample(-sample, gain: 2.5)
            #expect(abs(negBoosted + boosted) < 1e-6)
            prev = boosted
        }

        // Full-scale input (1.0) boosted at max 2.5x stays cleanly under 0.99 ceiling (no hard clip at 1.0)
        let maxPeak = AudioPlaybackGainLimiter.processSample(1.0, gain: 2.5)
        #expect(maxPeak > 0.95)
        #expect(maxPeak <= AudioPlaybackGainLimiter.softCeiling)

        // Gain above max (2.5) clamps to 2.5
        let overGain = AudioPlaybackGainLimiter.processSample(0.20, gain: 9.0)
        #expect(abs(overGain - 0.50) < 1e-6)
    }

    @Test("Smoothly ramps gain mid-buffer without discontinuities when volume changes live")
    func smoothGainRampAcrossBuffer() {
        var samples = [Float](repeating: 0.25, count: 256)
        samples.withUnsafeMutableBufferPointer { buf in
            AudioPlaybackGainLimiter.applyInPlace(
                samples: buf.baseAddress!,
                count: buf.count,
                startGain: 1.0,
                targetGain: 2.0
            )
        }

        // First sample just above 0.25, ramps smoothly up to 0.50 by sample 127, then holds 0.50
        #expect(samples[0] > 0.25 && samples[0] < 0.26)
        #expect(samples[63] > 0.36 && samples[63] < 0.39)
        #expect(abs(samples[127] - 0.50) < 1e-5)
        #expect(abs(samples[255] - 0.50) < 1e-5)

        // Strictly non-decreasing across the ramp
        for i in 1..<samples.count {
            #expect(samples[i] >= samples[i - 1] - 1e-6)
        }
    }

    @Test("DeskFeatureSettings persists, clamps, and defaults liveVoiceVolume safely")
    func featureSettingsPersistenceAndClamping() throws {
        let defaults = makeDefaults("persist")

        let initial = DeskFeatureSettings.load(from: defaults)
        #expect(initial.liveVoiceVolume == 1.0)

        var updated = initial
        updated.liveVoiceVolume = 1.85
        updated.save(to: defaults)

        let reloaded = DeskFeatureSettings.load(from: defaults)
        #expect(abs(reloaded.liveVoiceVolume - 1.85) < 1e-9)

        // Out-of-range values persisted manually are clamped on load
        defaults.set(9.9, forKey: DeskFeatureSettings.DefaultsKeys.liveVoiceVolume)
        #expect(DeskFeatureSettings.load(from: defaults).liveVoiceVolume == 2.5)

        defaults.set(0.0, forKey: DeskFeatureSettings.DefaultsKeys.liveVoiceVolume)
        #expect(DeskFeatureSettings.load(from: defaults).liveVoiceVolume == 0.25)

        // Backwards-compatible Codable decode when older JSON lacks liveVoiceVolume
        let legacyJSON = #"{"showSpacePreviewAndBranch":true,"showTurnReceipts":false,"showAgentOptionButtons":true,"decisionKeyHintsExpanded":false}"#
        let decoded = try JSONDecoder().decode(DeskFeatureSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.liveVoiceVolume == 1.0)
        #expect(decoded.showTurnReceipts == false)
    }

    @Test("DeskStore propagates persisted and live mid-call liveVoiceVolume changes straight to AudioDuplexEngine")
    @MainActor
    func storePropagatesLiveVoiceVolumeToAudioEngine() {
        let defaults = makeDefaults("store")
        defaults.set(1.75, forKey: DeskFeatureSettings.DefaultsKeys.liveVoiceVolume)

        let engine = MockAudioDuplexEngine()
        let store = DeskStore(
            auth: DeskAuthManager(secretStore: InMemorySecretStore()),
            audioEngine: engine,
            defaults: defaults
        )

        #expect(abs(store.liveVoiceVolume - 1.75) < 1e-9)
        #expect(abs(store.voice.playbackVolume - 1.75) < 1e-9)
        #expect(abs(engine.playbackVolumeSnapshot() - 1.75) < 1e-9)

        // Mid-call adjustment pushes straight to engine and persists immediately
        store.setLiveVoiceVolume(2.35)
        #expect(abs(store.liveVoiceVolume - 2.35) < 1e-9)
        #expect(abs(store.voice.playbackVolume - 2.35) < 1e-9)
        #expect(abs(engine.playbackVolumeSnapshot() - 2.35) < 1e-9)
        #expect(abs(DeskFeatureSettings.load(from: defaults).liveVoiceVolume - 2.35) < 1e-9)

        // Clamping extremes
        store.setLiveVoiceVolume(5.0)
        #expect(store.liveVoiceVolume == 2.5)
        #expect(engine.playbackVolumeSnapshot() == 2.5)

        store.setLiveVoiceVolume(0.05)
        #expect(store.liveVoiceVolume == 0.25)
        #expect(engine.playbackVolumeSnapshot() == 0.25)

        // Reset restores 100%
        store.resetLiveVoiceVolume()
        #expect(store.liveVoiceVolume == 1.0)
        #expect(store.voice.playbackVolume == 1.0)
        #expect(engine.playbackVolumeSnapshot() == 1.0)
        #expect(DeskFeatureSettings.load(from: defaults).liveVoiceVolume == 1.0)
    }

    @Test("Formatting and symbol helpers match volume tiers")
    func formattingAndSymbolHelpers() {
        #expect(AudioPlaybackGainLimiter.formattedPercent(0.25) == "25%")
        #expect(AudioPlaybackGainLimiter.formattedPercent(1.0) == "100%")
        #expect(AudioPlaybackGainLimiter.formattedPercent(1.85) == "185%")
        #expect(AudioPlaybackGainLimiter.formattedPercent(2.5) == "250%")

        #expect(!AudioPlaybackGainLimiter.isBoosted(1.0))
        #expect(AudioPlaybackGainLimiter.isBoosted(1.05))
        #expect(AudioPlaybackGainLimiter.isDefault(1.0))
        #expect(!AudioPlaybackGainLimiter.isDefault(1.05))

        #expect(AudioPlaybackGainLimiter.symbolName(for: 0.4) == "speaker.wave.1.fill")
        #expect(AudioPlaybackGainLimiter.symbolName(for: 1.0) == "speaker.wave.2.fill")
        #expect(AudioPlaybackGainLimiter.symbolName(for: 1.5) == "speaker.wave.3.fill")
    }
}
