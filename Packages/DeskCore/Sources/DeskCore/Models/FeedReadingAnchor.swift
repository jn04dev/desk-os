import Foundation

/// Keeps a reader who has scrolled up on the same lines when the Feed's layout changes under them
/// (JND-120).
///
/// A SwiftUI `ScrollView` keeps its offset from the top of the content. That is right when content
/// grows below the reader (a streaming reply, new rows) and wrong in two cases, both measured on
/// macOS 27 in a real `NSHostingView`:
/// - **Width change** (Mac split file preview, window resize, iPad split, rotation). Every bubble
///   rewraps, so the same offset lands far from the reader's lines: narrowing 800 to 400 pt moved
///   the reader's row 1,824 pt. `reflowedMinY` keeps the reader's place as a fraction of the
///   content, which landed within 4 pt.
/// - **Rows above the reader change height**: the server's 150-row cap drops the oldest rows while
///   a turn runs, the summary card or decision banner grows or shrinks. The oldest
///   `probeRowCount` rows report their top edge in content coordinates (`record`); `settle`
///   returns how far they moved, which is how far the reader's lines moved.
///
/// Only the oldest rows carry a probe: a probe on every row re-ran its geometry for all 150 rows
/// on every streamed chunk, while the oldest rows move only when something above the reader
/// changes.
public struct FeedReadingAnchor: Equatable, Sendable {
    /// How many of the oldest Feed rows report their position.
    public static let probeRowCount = 4
    /// Moves smaller than this are layout rounding, not a change above the reader.
    public static let minimumShift: Double = 1
    /// Name of the coordinate space on the Feed's scroll content that probes measure in.
    public static let coordinateSpaceName = "desk-feed-content"

    /// Last settled top edge of each probed row, in content coordinates.
    private var settled: [String: Double] = [:]
    /// Readings since the last `settle` (one layout pass).
    private var pending: [String: Double] = [:]
    /// Probed rows that left the Feed (or the probe set) since the last `settle`.
    private var departed: Set<String> = []

    public init() {}

    /// True when readings are waiting for `settle`.
    public var hasPendingReadings: Bool {
        !pending.isEmpty || !departed.isEmpty
    }

    /// A probed row's top edge, in content coordinates, after a layout pass.
    public mutating func record(rowID: String, minY: Double) {
        guard minY.isFinite else { return }
        pending[rowID] = minY
        departed.remove(rowID)
    }

    /// A probed row left the Feed (evicted) or the probe set.
    public mutating func remove(rowID: String) {
        pending[rowID] = nil
        departed.insert(rowID)
    }

    /// Folds one layout pass's readings into the settled positions and returns how far the
    /// reader's lines moved, in content coordinates (0 when they did not).
    ///
    /// The reference is the lowest probed row that starts at or above the reader's viewport top
    /// (`readerMinY`): everything between it and the reader is older history that does not
    /// change, so the reader moved exactly as far as it did. A reader above every probed row (the
    /// header cards) has nothing above them to follow, so the result is 0.
    public mutating func settle(readerMinY: Double) -> Double {
        for rowID in departed {
            settled[rowID] = nil
        }
        departed.removeAll()

        var shift = 0.0
        let reference = settled
            .filter { $0.value <= readerMinY }
            .max { $0.value < $1.value }
        if let reference, let moved = pending[reference.key] {
            shift = moved - reference.value
        }
        settled.merge(pending) { _, new in new }
        pending.removeAll()
        return abs(shift) >= Self.minimumShift ? shift : 0
    }

    /// Forgets every probe (Space switch, privacy lock).
    public mutating func reset() {
        settled.removeAll()
        pending.removeAll()
        departed.removeAll()
    }

    /// Where the reader is as a fraction of the content (viewport top over content height), or nil
    /// before the content has a height.
    public static func readingFraction(of metrics: FeedScrollMetrics) -> Double? {
        guard metrics.contentHeight > 0 else { return nil }
        return min(max(metrics.visibleMinY / metrics.contentHeight, 0), 1)
    }

    /// The viewport top that puts the reader at `fraction` of the rewrapped content, clamped to its
    /// scrollable range.
    public static func reflowedMinY(fraction: Double, in metrics: FeedScrollMetrics) -> Double {
        clampedMinY(fraction * metrics.contentHeight, in: metrics)
    }

    /// The viewport top that keeps the reader's place across one width change: the same fraction of
    /// the content as before the rewrap, clamped to the new scrollable range.
    public static func reflowedMinY(from old: FeedScrollMetrics, to new: FeedScrollMetrics) -> Double {
        guard let fraction = readingFraction(of: old) else { return clampedMinY(new.visibleMinY, in: new) }
        return reflowedMinY(fraction: fraction, in: new)
    }

    /// `minY` clamped to the scrollable range of `metrics` (top through the bottom edge, bottom inset
    /// included).
    public static func clampedMinY(_ minY: Double, in metrics: FeedScrollMetrics) -> Double {
        let maxMinY = max(0, metrics.totalScrollableHeight - metrics.visibleHeight)
        return min(max(minY, 0), maxMinY)
    }
}
