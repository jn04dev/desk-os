import Foundation

/// Playback jitter cushion for Live Voice (JND-113 C2-02).
///
/// The duplex engines schedule received audio on an `AVAudioPlayerNode`. Without a cushion the
/// first frame of a reply plays the moment it arrives, so any late frame after it is heard as a gap.
/// This type decides, per converted frame, whether the engine should hold it or schedule it:
///
/// - **Priming.** When a frame arrives and nothing is scheduled on the player (the start of a reply,
///   or the queue ran dry: an underrun), frames are held until `targetDuration` (80 ms) of audio is
///   in hand. Then everything held is released in order and the cushion is **flowing**.
/// - **Short replies still play.** Held audio is also released when `maxHoldDuration` has passed
///   since the first held frame (the engine arms a timer for `releaseDeadline`), or when the stream
///   signals its end (`streamEnded()`).
/// - **Flowing.** Frames are scheduled on arrival while the player still has audio queued.
/// - **Barge-in.** `flush()` drops the held audio and starts priming again, so interrupting is instant.
///
/// The type holds no audio, only durations and times. The engine keeps the held buffers in order and
/// asks this type what to do. All inputs are explicit, so tests drive it with plain numbers.
public struct VoicePlaybackCushion: Sendable, Equatable {
    public static let defaultTargetDuration: TimeInterval = 0.080
    public static let defaultMaxHoldDuration: TimeInterval = 0.120

    public enum Phase: Sendable, Equatable {
        case priming
        case flowing
    }

    public enum Decision: Sendable, Equatable {
        /// Keep this frame (after anything already held). Arm a release timer for `releaseDeadline`
        /// if one is not already armed.
        case hold
        /// Schedule everything held (oldest first), then this frame.
        case releaseHeldAndSchedule
        /// Schedule this frame now (nothing is held).
        case schedule
    }

    public let targetDuration: TimeInterval
    public let maxHoldDuration: TimeInterval

    public private(set) var phase: Phase = .priming
    /// Audio currently held, in seconds.
    public private(set) var heldDuration: TimeInterval = 0
    /// When the oldest held frame arrived.
    public private(set) var heldSinceUptime: TimeInterval?
    /// Times a frame arrived to an empty player after audio had been flowing (end of a reply or an underrun).
    public private(set) var restartCount: Int = 0

    public init(
        targetDuration: TimeInterval = VoicePlaybackCushion.defaultTargetDuration,
        maxHoldDuration: TimeInterval = VoicePlaybackCushion.defaultMaxHoldDuration
    ) {
        self.targetDuration = max(0, targetDuration)
        self.maxHoldDuration = max(self.targetDuration, maxHoldDuration)
    }

    public var isHolding: Bool {
        heldSinceUptime != nil
    }

    /// When held audio must be released even if the target was not reached (`nil` when nothing is held).
    public var releaseDeadline: TimeInterval? {
        heldSinceUptime.map { $0 + maxHoldDuration }
    }

    /// A converted frame of `duration` seconds is ready. `playerQueueEmpty` is true when the player
    /// has no scheduled audio left (the engine's scheduled-buffer count is zero).
    public mutating func frameArrived(
        duration: TimeInterval,
        nowUptime: TimeInterval,
        playerQueueEmpty: Bool
    ) -> Decision {
        if phase == .flowing {
            guard playerQueueEmpty else { return .schedule }
            // The player ran dry: end of a reply or an underrun. Build the cushion again.
            phase = .priming
            restartCount += 1
        }

        heldDuration += max(0, duration)
        if heldSinceUptime == nil {
            heldSinceUptime = nowUptime
        }
        let heldFor = nowUptime - (heldSinceUptime ?? nowUptime)
        if heldDuration + 1e-9 >= targetDuration || heldFor + 1e-9 >= maxHoldDuration {
            release()
            return .releaseHeldAndSchedule
        }
        return .hold
    }

    /// The release timer fired. Returns `true` when the engine should schedule everything it holds.
    public mutating func deadlineReached(nowUptime: TimeInterval) -> Bool {
        guard let deadline = releaseDeadline, nowUptime + 1e-9 >= deadline else { return false }
        release()
        return true
    }

    /// The stream signalled its end (the server left `speaking`). Returns `true` when the engine
    /// should schedule everything it holds now rather than wait for the timer.
    public mutating func streamEnded() -> Bool {
        guard isHolding else { return false }
        release()
        return true
    }

    /// Barge-in, flush or rebuild: drop held audio and prime the next reply.
    public mutating func flush() {
        phase = .priming
        heldDuration = 0
        heldSinceUptime = nil
    }

    private mutating func release() {
        phase = .flowing
        heldDuration = 0
        heldSinceUptime = nil
    }
}
