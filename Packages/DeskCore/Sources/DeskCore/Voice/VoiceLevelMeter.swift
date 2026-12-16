import Foundation

/// Live Voice level meter with a fixed publish rate (JND-113 C2-04).
///
/// Microphone buffers, playback frames and server `level` events all feed `ingest`. Between
/// publishes the meter keeps the loudest level it has seen (peak hold), and it shifts a new bar in
/// at most once per `minimumInterval` (30 a second by default). The bars therefore scroll at the
/// same speed on every audio route, and a view redraws at most 30 times a second however fast the
/// audio arrives.
///
/// Pure value type: the caller passes the time, so tests drive it with a fake clock.
public struct VoiceLevelMeter: Sendable, Equatable {
    /// Bars kept for the meter views (the Mac bar shows up to 18, the iOS dock 3 mirrored).
    public static let barCount = 24
    /// Quietest bar height, so a silent meter still shows a row of dots.
    public static let floorLevel: Float = 0.08
    /// At most 30 publishes a second.
    public static let defaultMinimumInterval: TimeInterval = 1.0 / 30.0

    public static let idleBars: [Float] = Array(repeating: floorLevel, count: barCount)

    public let minimumInterval: TimeInterval
    /// The published bars, oldest first.
    public private(set) var bars: [Float]
    /// The most recently published level (0 before the first publish).
    public private(set) var currentLevel: Float = 0

    private var heldPeak: Float?
    private var lastPublishUptime: TimeInterval?

    public init(minimumInterval: TimeInterval = VoiceLevelMeter.defaultMinimumInterval) {
        self.minimumInterval = max(0, minimumInterval)
        self.bars = Self.idleBars
    }

    /// Feeds one level in `0...1`. Returns `true` when a new bar was published (the caller should
    /// then hand `bars` to the UI), `false` when the level was only folded into the held peak.
    @discardableResult
    public mutating func ingest(_ level: Float, nowUptime: TimeInterval) -> Bool {
        let clamped = Self.clamp(level)
        heldPeak = max(heldPeak ?? 0, clamped)
        if let last = lastPublishUptime {
            let elapsed = nowUptime - last
            // A clock that went backwards publishes rather than stalling the meter.
            if elapsed >= 0, elapsed + 1e-9 < minimumInterval {
                return false
            }
        }
        let peak = heldPeak ?? clamped
        heldPeak = nil
        lastPublishUptime = nowUptime
        currentLevel = peak
        bars.removeFirst()
        bars.append(peak)
        return true
    }

    /// Back to a silent meter (hang-up, new call).
    public mutating func reset() {
        bars = Self.idleBars
        currentLevel = 0
        heldPeak = nil
        lastPublishUptime = nil
    }

    static func clamp(_ level: Float) -> Float {
        guard level.isFinite else { return floorLevel }
        return max(floorLevel, min(1.0, level))
    }
}
