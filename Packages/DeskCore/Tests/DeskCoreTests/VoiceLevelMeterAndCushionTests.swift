import Foundation
import Testing
@testable import DeskCore

@Suite("Live Voice level meter (30 Hz throttle, peak hold)")
struct VoiceLevelMeterTests {
    @Test("Publishes at most once per 1/30 s and holds the loudest level in between")
    func throttlesToThirtyHertzWithPeakHold() {
        var meter = VoiceLevelMeter()
        #expect(meter.bars == VoiceLevelMeter.idleBars)
        #expect(meter.bars.count == 24)

        // First level publishes at once.
        let r1 = meter.ingest(0.30, nowUptime: 10.000)
        #expect(r1)
        #expect(meter.bars.last == 0.30)
        #expect(meter.currentLevel == 0.30)

        // 48 kHz mic buffers every 21.3 ms: the next one is inside the 33 ms window, so it is held.
        let r2 = meter.ingest(0.70, nowUptime: 10.021)
        #expect(!r2)
        #expect(meter.bars.last == 0.30)
        // A quieter level later in the window does not lower the held peak.
        let r3 = meter.ingest(0.20, nowUptime: 10.030)
        #expect(!r3)

        // At 1/30 s after the last publish, the held peak (0.70) is published, not the latest level.
        let r4 = meter.ingest(0.10, nowUptime: 10.000 + 1.0 / 30.0)
        #expect(r4)
        #expect(meter.bars.suffix(2) == [0.30, 0.70])
        #expect(meter.currentLevel == 0.70)
    }

    @Test("Bars scroll at 30 a second whatever the buffer rate, and clamp to the floor and 1.0")
    func fixedRateAcrossRoutesAndClamping() {
        // 1 s of 48 kHz buffers (47/s) and 1 s of 16 kHz Bluetooth buffers (15.6/s, slower than 30 Hz).
        var fast = VoiceLevelMeter()
        var published = 0
        var t = 0.0
        while t < 1.0 {
            if fast.ingest(0.5, nowUptime: t) { published += 1 }
            t += 1024.0 / 48_000.0
        }
        #expect(published <= 31)
        #expect(published >= 20)

        var slow = VoiceLevelMeter()
        var slowPublished = 0
        t = 0
        while t < 1.0 {
            if slow.ingest(0.5, nowUptime: t) { slowPublished += 1 }
            t += 0.064
        }
        // Slower than the cap: every buffer publishes.
        #expect(slowPublished == 16)

        var clamped = VoiceLevelMeter()
        clamped.ingest(-3, nowUptime: 0)
        #expect(clamped.bars.last == VoiceLevelMeter.floorLevel)
        clamped.ingest(4, nowUptime: 1)
        #expect(clamped.bars.last == 1.0)
        clamped.ingest(.nan, nowUptime: 2)
        #expect(clamped.bars.last == VoiceLevelMeter.floorLevel)

        // A clock that runs backwards publishes rather than freezing the meter.
        let r5 = clamped.ingest(0.4, nowUptime: 0.5)
        #expect(r5)

        clamped.reset()
        #expect(clamped.bars == VoiceLevelMeter.idleBars)
        #expect(clamped.currentLevel == 0)
    }
}

@Suite("Live Voice playback jitter cushion")
struct VoicePlaybackCushionTests {
    private let frame20ms = 0.020

    @Test("Holds the start of a reply until 80 ms is buffered, then releases in one go and flows")
    func primesThenFlows() {
        var cushion = VoicePlaybackCushion()
        #expect(cushion.phase == .priming)

        let r6 = cushion.frameArrived(duration: frame20ms, nowUptime: 1.000, playerQueueEmpty: true)
        #expect(r6 == .hold)
        #expect(cushion.isHolding)
        #expect(cushion.releaseDeadline == 1.000 + VoicePlaybackCushion.defaultMaxHoldDuration)
        let r7 = cushion.frameArrived(duration: frame20ms, nowUptime: 1.020, playerQueueEmpty: true)
        #expect(r7 == .hold)
        let r8 = cushion.frameArrived(duration: frame20ms, nowUptime: 1.040, playerQueueEmpty: true)
        #expect(r8 == .hold)
        // Fourth 20 ms frame reaches the 80 ms target.
        let r9 = cushion.frameArrived(duration: frame20ms, nowUptime: 1.060, playerQueueEmpty: true)
        #expect(r9 == .releaseHeldAndSchedule)
        #expect(cushion.phase == .flowing)
        #expect(!cushion.isHolding)
        #expect(cushion.releaseDeadline == nil)

        // While the player still has audio queued, frames are scheduled on arrival.
        let r10 = cushion.frameArrived(duration: frame20ms, nowUptime: 1.080, playerQueueEmpty: false)
        #expect(r10 == .schedule)
        let r11 = cushion.frameArrived(duration: frame20ms, nowUptime: 1.100, playerQueueEmpty: false)
        #expect(r11 == .schedule)
        #expect(cushion.restartCount == 0)
    }

    @Test("A frame of 80 ms or more plays at once: no added latency for chunky or burst sources")
    func largeFrameReleasesImmediately() {
        var cushion = VoicePlaybackCushion()
        let r12 = cushion.frameArrived(duration: 0.120, nowUptime: 5, playerQueueEmpty: true)
        #expect(r12 == .releaseHeldAndSchedule)
        #expect(cushion.phase == .flowing)
    }

    @Test("Short replies still play: the hold deadline or the end of the stream releases them")
    func shortRepliesReleaseOnDeadlineOrStreamEnd() {
        var byDeadline = VoicePlaybackCushion()
        let r13 = byDeadline.frameArrived(duration: frame20ms, nowUptime: 2.0, playerQueueEmpty: true)
        #expect(r13 == .hold)
        let r14 = byDeadline.deadlineReached(nowUptime: 2.05)
        #expect(!r14)
        #expect(byDeadline.isHolding)
        let r15 = byDeadline.deadlineReached(nowUptime: 2.0 + VoicePlaybackCushion.defaultMaxHoldDuration)
        #expect(r15)
        #expect(!byDeadline.isHolding)
        #expect(byDeadline.phase == .flowing)
        // A stale timer after release does nothing.
        let r16 = byDeadline.deadlineReached(nowUptime: 9)
        #expect(!r16)

        // A trickle slower than real time is also released by the hold limit on the next arrival.
        var trickle = VoicePlaybackCushion()
        let r17 = trickle.frameArrived(duration: frame20ms, nowUptime: 3.00, playerQueueEmpty: true)
        #expect(r17 == .hold)
        let r18 = trickle.frameArrived(duration: frame20ms, nowUptime: 3.13, playerQueueEmpty: true)
        #expect(r18 == .releaseHeldAndSchedule)

        var byEnd = VoicePlaybackCushion()
        let r19 = byEnd.streamEnded()
        #expect(!r19)
        let r20 = byEnd.frameArrived(duration: frame20ms, nowUptime: 4.0, playerQueueEmpty: true)
        #expect(r20 == .hold)
        let r21 = byEnd.streamEnded()
        #expect(r21)
        #expect(!byEnd.isHolding)
        let r22 = byEnd.streamEnded()
        #expect(!r22)
    }

    @Test("After an underrun (player ran dry mid-reply) it builds the cushion again")
    func rePrimesAfterUnderrun() {
        var cushion = VoicePlaybackCushion()
        _ = cushion.frameArrived(duration: 0.1, nowUptime: 0, playerQueueEmpty: true)
        #expect(cushion.phase == .flowing)

        // A late frame finds the player empty: hold again rather than play a 20 ms island.
        let r23 = cushion.frameArrived(duration: frame20ms, nowUptime: 0.4, playerQueueEmpty: true)
        #expect(r23 == .hold)
        #expect(cushion.phase == .priming)
        #expect(cushion.restartCount == 1)
        let r24 = cushion.frameArrived(duration: 0.06, nowUptime: 0.42, playerQueueEmpty: true)
        #expect(r24 == .releaseHeldAndSchedule)
    }

    @Test("Barge-in flush drops held audio instantly and primes the next reply")
    func flushDropsHeldAudio() {
        var cushion = VoicePlaybackCushion()
        _ = cushion.frameArrived(duration: frame20ms, nowUptime: 0, playerQueueEmpty: true)
        _ = cushion.frameArrived(duration: frame20ms, nowUptime: 0.02, playerQueueEmpty: true)
        #expect(cushion.heldDuration > 0.039)
        cushion.flush()
        #expect(!cushion.isHolding)
        #expect(cushion.heldDuration == 0)
        #expect(cushion.phase == .priming)
        let r25 = cushion.deadlineReached(nowUptime: 10)
        #expect(!r25)

        // Flushing while flowing also primes the next reply.
        _ = cushion.frameArrived(duration: 0.1, nowUptime: 1, playerQueueEmpty: true)
        #expect(cushion.phase == .flowing)
        cushion.flush()
        let r26 = cushion.frameArrived(duration: frame20ms, nowUptime: 1.1, playerQueueEmpty: true)
        #expect(r26 == .hold)
    }

    @Test("Target and hold limit stay within the 60-100 ms cushion band and are sane when misconfigured")
    func configurationBounds() {
        #expect(VoicePlaybackCushion.defaultTargetDuration >= 0.060)
        #expect(VoicePlaybackCushion.defaultTargetDuration <= 0.100)
        let odd = VoicePlaybackCushion(targetDuration: 0.09, maxHoldDuration: 0.01)
        #expect(odd.maxHoldDuration == 0.09)
        var zero = VoicePlaybackCushion(targetDuration: 0, maxHoldDuration: 0)
        let r27 = zero.frameArrived(duration: 0.01, nowUptime: 0, playerQueueEmpty: true)
        #expect(r27 == .releaseHeldAndSchedule)
    }
}
