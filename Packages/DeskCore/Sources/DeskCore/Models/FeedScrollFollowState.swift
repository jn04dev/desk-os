import Foundation
import Observation

/// Platform-agnostic mirror of SwiftUI's `ScrollPhase` so `FeedScrollFollowState` can
/// strictly distinguish real user scroll intent from programmatic scrolling or layout shifts.
public enum FeedScrollPhase: Equatable, Hashable, Sendable {
    case idle
    case tracking
    case interacting
    case decelerating
    case animating

    /// True only when the phase can represent direct user scroll movement or drag momentum.
    public var isUserDriven: Bool {
        self == .interacting || self == .decelerating
    }
}

/// Platform-agnostic snapshot of a feed `ScrollView`'s vertical geometry.
///
/// Matches SwiftUI `ScrollGeometry` coordinate space:
/// - `contentHeight` is `geometry.contentSize.height`.
/// - `visibleHeight` is `geometry.visibleRect.height`.
/// - `visibleMinY` is `geometry.visibleRect.minY`.
/// - `visibleMaxY` is `geometry.visibleRect.maxY`.
/// - `contentInsetBottom` is `geometry.contentInsets.bottom` (bottom safe area / composer inset).
/// - `contentWidth` is `geometry.contentSize.width` (0 when unknown). A change means every bubble
///   rewrapped (Mac split preview, window resize, rotation), never that the user scrolled.
///
/// In SwiftUI `ScrollGeometry`, `visibleRect` is in content coordinate space where the bottom-most
/// scrollable edge sits at `contentSize.height + contentInsets.bottom`.
public struct FeedScrollMetrics: Equatable, Sendable {
    public let contentHeight: Double
    public let visibleHeight: Double
    public let visibleMinY: Double
    public let visibleMaxY: Double
    public let contentInsetBottom: Double
    public let contentWidth: Double

    public init(
        contentHeight: Double,
        visibleHeight: Double,
        visibleMinY: Double,
        visibleMaxY: Double,
        contentInsetBottom: Double = 0,
        contentWidth: Double = 0
    ) {
        self.contentHeight = contentHeight
        self.visibleHeight = visibleHeight
        self.visibleMinY = visibleMinY
        self.visibleMaxY = visibleMaxY
        self.contentInsetBottom = contentInsetBottom
        self.contentWidth = contentWidth
    }

    /// The same geometry with the viewport top at `minY` (a restore that has not landed yet).
    public func withVisibleMinY(_ minY: Double) -> FeedScrollMetrics {
        FeedScrollMetrics(
            contentHeight: contentHeight,
            visibleHeight: visibleHeight,
            visibleMinY: minY,
            visibleMaxY: minY + visibleHeight,
            contentInsetBottom: contentInsetBottom,
            contentWidth: contentWidth
        )
    }

    /// True when the content width changed since `old` (both known): every bubble rewrapped.
    public func hasRewrapped(from old: FeedScrollMetrics) -> Bool {
        old.contentWidth > 0
            && contentWidth > 0
            && abs(contentWidth - old.contentWidth) > FeedScrollFollowState.viewportResizeEpsilon
    }

    /// Total scrollable vertical extent including the bottom content inset.
    public var totalScrollableHeight: Double {
        contentHeight + contentInsetBottom
    }

    /// Remaining scrollable distance below the current viewport bottom.
    /// Zero or negative means the viewport is at or rubber-banding past the bottom edge.
    public var distanceFromBottom: Double {
        (contentHeight + contentInsetBottom) - visibleMaxY
    }

    /// Quantizes geometry coordinates into fixed point buckets (default 2 pt) so sub-pixel
    /// trackpad momentum deltas do not fire redundant scroll-geometry updates.
    public func quantized(step: Double = 2.0) -> FeedScrollMetrics {
        guard step > 0 else { return self }
        @inline(__always)
        func quantize(_ value: Double) -> Double {
            guard value.isFinite else { return 0 }
            return (value / step).rounded() * step
        }
        return FeedScrollMetrics(
            contentHeight: quantize(contentHeight),
            visibleHeight: quantize(visibleHeight),
            visibleMinY: quantize(visibleMinY),
            visibleMaxY: quantize(visibleMaxY),
            contentInsetBottom: quantize(contentInsetBottom),
            contentWidth: quantize(contentWidth)
        )
    }
}

/// Snapshot of the feed tail and content digest used to detect meaningful incoming updates
/// (including mid-turn insertions, streaming edits, and top evictions at the 150-item cap)
/// versus status-only flips.
public struct FeedTailSignature: Equatable, Sendable {
    public let spaceKey: String
    public let count: Int
    public let firstItemID: String
    public let lastItemID: String
    public let lastTextLength: Int
    public let contentFingerprint: UInt64
    public let optimisticCount: Int
    public let lastOptimisticID: String
    public let lastOptimisticPhase: OptimisticSendPhase?
    public let isWorking: Bool

    public init(
        spaceKey: String,
        count: Int,
        firstItemID: String = "",
        lastItemID: String,
        lastTextLength: Int,
        contentFingerprint: UInt64 = 0,
        optimisticCount: Int,
        lastOptimisticID: String,
        lastOptimisticPhase: OptimisticSendPhase?,
        isWorking: Bool
    ) {
        self.spaceKey = spaceKey
        self.count = count
        self.firstItemID = firstItemID
        self.lastItemID = lastItemID
        self.lastTextLength = lastTextLength
        self.contentFingerprint = contentFingerprint
        self.optimisticCount = optimisticCount
        self.lastOptimisticID = lastOptimisticID
        self.lastOptimisticPhase = lastOptimisticPhase
        self.isWorking = isWorking
    }

    /// Builds an O(1) `FeedTailSignature` combining `feedRevision` (when supplied by
    /// `SpaceFeedSlice`) with a bounded FNV-1a fingerprint over boundary items (`first` + last 4
    /// items, bounded head/middle/tail byte samples) so mid-turn insertions, in-place tail edits,
    /// turn-receipt updates, and 150-item cap evictions are detected without scanning all 150 items.
    public static func make(
        spaceKey: String,
        items: [FeedItem],
        optimisticSends: [OptimisticFeedSend],
        isWorking: Bool,
        feedRevision: UInt64? = nil
    ) -> FeedTailSignature {
        let firstItem = items.first
        let lastItem = items.last
        let lastOptimistic = optimisticSends.last
        return FeedTailSignature(
            spaceKey: spaceKey,
            count: items.count,
            firstItemID: firstItem?.id ?? "",
            lastItemID: lastItem?.id ?? "",
            lastTextLength: lastItem?.text.count ?? 0,
            contentFingerprint: computeContentFingerprint(items: items, feedRevision: feedRevision),
            optimisticCount: optimisticSends.count,
            lastOptimisticID: lastOptimistic?.id ?? "",
            lastOptimisticPhase: lastOptimistic?.phase,
            isWorking: isWorking
        )
    }

    /// True when no feed items or optimistic sends were added/edited/evicted and only live
    /// phase/working state flipped.
    public func isOnlyStatusOrPhaseChange(from previous: FeedTailSignature) -> Bool {
        previous.count == count
            && previous.firstItemID == firstItemID
            && previous.lastItemID == lastItemID
            && previous.lastTextLength == lastTextLength
            && previous.contentFingerprint == contentFingerprint
            && previous.optimisticCount == optimisticCount
            && previous.lastOptimisticID == lastOptimisticID
    }

    private static let tailSampleItemLimit = 4
    private static let maxSampledEdgeBytes = 256
    private static let maxSampledMidBytes = 64

    private static func computeContentFingerprint(items: [FeedItem], feedRevision: UInt64?) -> UInt64 {
        guard !items.isEmpty || feedRevision != nil else { return 0 }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let prime: UInt64 = 0x0000_0100_0000_01b3

        @inline(__always)
        func mixByte(_ byte: UInt8) {
            hash ^= UInt64(byte)
            hash &*= prime
        }

        @inline(__always)
        func mixUInt64(_ value: UInt64) {
            var v = value
            for _ in 0..<8 {
                mixByte(UInt8(truncatingIfNeeded: v))
                v >>= 8
            }
        }

        @inline(__always)
        func mixInt(_ value: Int) {
            mixUInt64(UInt64(bitPattern: Int64(value)))
        }

        @inline(__always)
        func mixString(_ value: String) {
            for byte in value.utf8 {
                mixByte(byte)
            }
            mixByte(0xff)
        }

        @inline(__always)
        func mixBoundedText(_ value: String) {
            let utf8 = value.utf8
            let total = utf8.count
            mixInt(total)
            let fullBudget = (maxSampledEdgeBytes * 2) + maxSampledMidBytes
            if total <= fullBudget {
                for byte in utf8 {
                    mixByte(byte)
                }
                mixByte(0xfe)
                return
            }
            // Strictly O(1) bounded sample: first 256 bytes + middle 64 bytes + last 256 bytes.
            var cursor = utf8.startIndex
            for _ in 0..<maxSampledEdgeBytes {
                mixByte(utf8[cursor])
                cursor = utf8.index(after: cursor)
            }
            mixByte(0xfd)
            let midStartOffset = max(0, (total - maxSampledMidBytes) / 2)
            var midCursor = utf8.index(utf8.startIndex, offsetBy: midStartOffset)
            for _ in 0..<maxSampledMidBytes {
                mixByte(utf8[midCursor])
                midCursor = utf8.index(after: midCursor)
            }
            mixByte(0xfc)
            var tailCursor = utf8.index(utf8.endIndex, offsetBy: -maxSampledEdgeBytes)
            for _ in 0..<maxSampledEdgeBytes {
                mixByte(utf8[tailCursor])
                tailCursor = utf8.index(after: tailCursor)
            }
            mixByte(0xfe)
        }

        @inline(__always)
        func mixItem(_ item: FeedItem) {
            mixString(item.id)
            mixString(item.role.rawValue)
            mixString(item.at)
            mixByte(item.local ? 1 : 0)
            mixBoundedText(item.text)
            if let receipt = item.turnReceipt {
                mixByte(2)
                mixInt(receipt.toolCount)
                if let turnKey = receipt.turnKey {
                    mixString(turnKey)
                }
            } else {
                mixByte(0)
            }
        }

        mixInt(items.count)
        if let feedRevision {
            mixByte(0xaa)
            mixUInt64(feedRevision)
        }

        if let first = items.first {
            mixItem(first)
        }
        if items.count > 1 {
            let tailStart = max(1, items.count - tailSampleItemLimit)
            for idx in tailStart..<items.count {
                mixItem(items[idx])
            }
        }
        return hash
    }
}

/// Side effect requested by `FeedScrollFollowState.handleScrollMetrics` or `handleScrollPhaseChange`.
public enum FeedScrollGeometryEffect: Equatable, Sendable {
    case none
    case cancelPendingScroll
    case repinToBottom
    /// A scrolled-up reader's lines moved under them (width rewrap, rows above changed height):
    /// put the viewport top back at `visibleMinY`, without animation. `FeedScrollController`
    /// publishes it as `readingRestore`.
    case restoreReadingPosition(visibleMinY: Double)
}

/// Side effect requested by `FeedScrollFollowState.handleTailChange` or `handleBecameActive`.
public enum FeedTailUpdateEffect: Equatable, Sendable {
    case none
    case scrollToBottom(isExplicitUserAction: Bool)
    case repinToBottomWithoutAnimation
}

/// Pure, strictly user-intent-driven bottom-follow state machine shared by Desk Mac (`MacFeedView`)
/// and Desk iOS (`FeedTabView`).
///
/// Design invariants:
/// 1. `isFollowingBottom` NEVER disengages unless the user is actively interacting/scrolling
///    (`isUserScrollActive == true` and `scrollPhase != .animating`). Programmatic `scrollTo`
///    animations, 150-item top evictions, live status-card resizes, or `contentInsetBottom` shifts
///    while `!isUserScrollActive` NEVER flip `isFollowingBottom` to `false`.
/// 2. While `isFollowingBottom == true` and `!isUserScrollActive` and `!isProgrammaticScrollInFlight`,
///    if content height, bottom inset, or viewport shrinkage pushes the bottom edge below the viewport,
///    `handleScrollMetrics` returns `.repinToBottom` so the view can silently keep the bottom pinned.
/// 3. Active user upward scroll above the bottom tolerance immediately disengages bottom-follow,
///    cancels any pending programmatic scroll, and clears `isProgrammaticScrollInFlight`.
/// 4. While disengaged (`isFollowingBottom == false`), incoming assistant messages, live voice turns,
///    tool updates, mid-turn insertions, or `isWorking` phase flips NEVER auto-scroll; meaningful
///    feed updates raise `hasUnreadBelow` so the minimalist "Jump to latest" pill appears.
/// 5. Bottom-follow only re-engages when the user actively scrolls downward back within 32 pt of the
///    bottom, taps "Jump to latest", explicitly submits a composer prompt, switches Space, or when
///    all content + bottom inset fits inside the viewport without scrolling.
/// 6. On foreground/tab activation (`handleBecameActive()`), stale scroll phases are cleared and
///    bottom-follow re-pins without animation if and only if `isFollowingBottom == true`.
/// 7. Layout alone (a width rewrap, content or inset growth with no scroll movement) never
///    disengages, even during a user scroll phase; a follower then catches up once the phase
///    returns to `.idle`. A width change re-pins a follower and returns `.restoreReadingPosition`
///    for a reader (JND-120).
/// 8. While the user's finger rests on the Feed (`.tracking`) automatic follow scrolls wait
///    (`hasDeferredRepin`) and run once the phase returns to `.idle`; explicit sends do not wait.
public struct FeedScrollFollowState: Equatable, Sendable {
    public static let reLatchBottomThreshold: Double = 32
    public static let disengageUpwardDistanceThreshold: Double = 40
    public static let scrollDeltaEpsilon: Double = 0.5
    public static let bottomRubberBandTolerance: Double = 2
    public static let viewportResizeEpsilon: Double = 1

    public private(set) var isFollowingBottom: Bool
    public private(set) var hasUnreadBelow: Bool
    public private(set) var pendingScrollToBottom: Bool
    public private(set) var scrollPhase: FeedScrollPhase
    public private(set) var isProgrammaticScrollInFlight: Bool
    /// Content grew (or the viewport shrank) past the bottom while following and while a
    /// programmatic scroll was in flight, so that scroll may stop short of the new bottom.
    /// `FeedScrollController` turns it into a catch-up scroll. The streaming reply's blocks are
    /// published off the main actor a moment after the tail-change scroll (JND-113). Also set while
    /// a finger rests on the Feed (`.tracking`) and for follow scrolls folded into an explicit one.
    public private(set) var hasDeferredRepin: Bool = false
    /// The reader's place (fraction of the content) when a run of width changes began. Every frame
    /// of a live resize or an animated split preview restores to it: a restore lands a frame later,
    /// so a fraction taken from each frame's `old` would compound (Neon r2). Cleared by any other
    /// unguarded geometry change, a user drag, following, or a context change.
    public private(set) var reflowReadingFraction: Double?
    private var hasUserInteractedInCurrentGesture: Bool

    public init(
        isFollowingBottom: Bool = true,
        hasUnreadBelow: Bool = false,
        pendingScrollToBottom: Bool = false,
        scrollPhase: FeedScrollPhase = .idle,
        isProgrammaticScrollInFlight: Bool = false
    ) {
        self.isFollowingBottom = isFollowingBottom
        self.hasUnreadBelow = hasUnreadBelow
        self.pendingScrollToBottom = pendingScrollToBottom
        self.scrollPhase = scrollPhase
        self.isProgrammaticScrollInFlight = isProgrammaticScrollInFlight
        self.hasUserInteractedInCurrentGesture = (scrollPhase == .interacting)
    }

    /// True only when the user is actively dragging/scrolling or decelerating from a user drag.
    public var isUserScrollActive: Bool {
        switch scrollPhase {
        case .interacting:
            return true
        case .decelerating:
            return !isProgrammaticScrollInFlight && hasUserInteractedInCurrentGesture
        case .idle, .tracking, .animating:
            return false
        }
    }

    /// Whether the minimalist floating "Jump to latest" pill should be presented.
    public var shouldShowJumpToLatestPill: Bool {
        !isFollowingBottom
    }

    /// Marks the start of a programmatic scroll (e.g., `ScrollViewProxy.scrollTo` or `ScrollPosition` pin)
    /// so any resulting geometry transitions are strictly ignored as non-user movement.
    public mutating func beginProgrammaticScroll() {
        isProgrammaticScrollInFlight = true
    }

    /// Marks the completion of a programmatic scroll.
    public mutating func endProgrammaticScroll() {
        isProgrammaticScrollInFlight = false
    }

    /// Returns and clears `hasDeferredRepin`.
    public mutating func takeDeferredRepin() -> Bool {
        defer { hasDeferredRepin = false }
        return hasDeferredRepin
    }

    /// Processes a scroll phase transition from SwiftUI's `onScrollPhaseChange`.
    @discardableResult
    public mutating func handleScrollPhaseChange(
        from oldPhase: FeedScrollPhase,
        to newPhase: FeedScrollPhase
    ) -> FeedScrollGeometryEffect {
        scrollPhase = newPhase
        switch newPhase {
        case .interacting:
            // Direct user touch/trackpad scroll immediately supersedes any in-flight programmatic scroll.
            isProgrammaticScrollInFlight = false
            hasUserInteractedInCurrentGesture = true
            pendingScrollToBottom = false
            hasDeferredRepin = false
            reflowReadingFraction = nil
            return .cancelPendingScroll
        case .decelerating:
            if oldPhase == .interacting {
                hasUserInteractedInCurrentGesture = true
            } else if oldPhase == .animating || isProgrammaticScrollInFlight {
                hasUserInteractedInCurrentGesture = false
            }
            return .none
        case .animating:
            hasUserInteractedInCurrentGesture = false
            return .none
        case .tracking:
            return .none
        case .idle:
            isProgrammaticScrollInFlight = false
            hasUserInteractedInCurrentGesture = false
            return .none
        }
    }

    /// Processes a scroll geometry transition using the state machine's tracked `scrollPhase` / `isUserScrollActive`.
    public mutating func handleScrollMetrics(
        from old: FeedScrollMetrics,
        to new: FeedScrollMetrics
    ) -> FeedScrollGeometryEffect {
        handleScrollMetrics(from: old, to: new, isUserScrollActive: isUserScrollActive)
    }

    /// Processes a scroll geometry transition from SwiftUI's `onScrollGeometryChange`.
    public mutating func handleScrollMetrics(
        from old: FeedScrollMetrics,
        to new: FeedScrollMetrics,
        isUserScrollActive explicitUserScrollActive: Bool
    ) -> FeedScrollGeometryEffect {
        // Ignore unlaid-out frames or the initial measurement where `old` is empty.
        guard new.contentHeight > 0, new.visibleHeight > 0 else { return .none }
        guard old.contentHeight > 0, old.visibleHeight > 0 else { return .none }

        let didRewrap = new.hasRewrapped(from: old)
        if !didRewrap, !isProgrammaticScrollInFlight {
            // The run of width changes is over (or the reader moved): the next one starts afresh.
            reflowReadingFraction = nil
        }

        // If the entire feed + bottom inset fits inside the visible viewport, there is no scrollable history below.
        if new.totalScrollableHeight <= new.visibleHeight + Self.viewportResizeEpsilon {
            isFollowingBottom = true
            hasUnreadBelow = false
            return .none
        }

        if didRewrap {
            return handleWidthReflow(from: old, to: new)
        }

        let effectiveUserScrollActive = explicitUserScrollActive && scrollPhase != .animating

        let didViewportResize = abs(new.visibleHeight - old.visibleHeight) > Self.viewportResizeEpsilon
        let didContentSizeShift = abs(new.contentHeight - old.contentHeight) > Self.scrollDeltaEpsilon
        let didInsetShift = abs(new.contentInsetBottom - old.contentInsetBottom) > Self.scrollDeltaEpsilon
        let hasAnyLayoutShift = didViewportResize || didContentSizeShift || didInsetShift

        let deltaMinY = new.visibleMinY - old.visibleMinY
        let deltaMaxY = new.visibleMaxY - old.visibleMaxY
        let deltaDistanceFromBottom = new.distanceFromBottom - old.distanceFromBottom

        let isAboveBottom = new.distanceFromBottom > Self.bottomRubberBandTolerance
        let movedUpward =
            (deltaMaxY < -Self.scrollDeltaEpsilon || deltaMinY < -Self.scrollDeltaEpsilon)
            && deltaDistanceFromBottom > Self.scrollDeltaEpsilon
        let movedDownward =
            (deltaMaxY > Self.scrollDeltaEpsilon || deltaMinY > Self.scrollDeltaEpsilon)
            && deltaDistanceFromBottom < -Self.scrollDeltaEpsilon

        // CRITICAL INVARIANT:
        // - Programmatic scrolls (`isProgrammaticScrollInFlight == true`) and layout/inset/viewport
        //   shifts while not actively dragging NEVER disengage `isFollowingBottom`.
        // - Non-gesture macOS user scrolls (keyboard Page Up / Arrow Up / Space, scrollbar clicks,
        //   or discrete mouse wheels that may fire in `.idle`/`.tracking`/`.animating` WITHOUT
        //   `isProgrammaticScrollInFlight`) produce a pure upward offset move with ZERO change to
        //   `contentHeight`, `visibleHeight`, or `contentInsetBottom` -> disengage immediately so
        //   `.repinToBottom` never pulls the reader back down.
        guard effectiveUserScrollActive else {
            if !isProgrammaticScrollInFlight, !hasAnyLayoutShift {
                if isAboveBottom && movedUpward {
                    isFollowingBottom = false
                    pendingScrollToBottom = false
                    hasDeferredRepin = false
                    return .cancelPendingScroll
                }
                if !isFollowingBottom && movedDownward && new.distanceFromBottom <= Self.reLatchBottomThreshold {
                    isFollowingBottom = true
                    hasUnreadBelow = false
                    return .none
                }
            }

            if isFollowingBottom,
               new.distanceFromBottom > Self.bottomRubberBandTolerance
            {
                let contentOrInsetGrew =
                    (new.contentHeight > old.contentHeight + Self.scrollDeltaEpsilon)
                    || (new.contentInsetBottom > old.contentInsetBottom + Self.scrollDeltaEpsilon)
                let viewportShrank = new.visibleHeight < old.visibleHeight - Self.viewportResizeEpsilon
                if contentOrInsetGrew || viewportShrank {
                    guard !isProgrammaticScrollInFlight, scrollPhase != .animating, scrollPhase != .tracking else {
                        // Not a duplicate repin now; the controller catches up once it knows the
                        // in-flight scroll already ran (see `hasDeferredRepin`).
                        hasDeferredRepin = true
                        return .none
                    }
                    return .repinToBottom
                }
            }
            return .none
        }

        let isPureLayoutShift = didViewportResize || (didContentSizeShift && abs(deltaMinY) <= Self.scrollDeltaEpsilon) || (didInsetShift && abs(deltaMinY) <= Self.scrollDeltaEpsilon)
        let isScrollingUpward = !isPureLayoutShift && isAboveBottom && movedUpward
        let isScrollingDownward = !isPureLayoutShift && movedDownward

        // 1. Real user upward scroll ALWAYS disengages immediately (even when distanceFromBottom <= 32)
        //    and cancels any pending/in-flight programmatic scroll.
        if isScrollingUpward {
            isFollowingBottom = false
            pendingScrollToBottom = false
            isProgrammaticScrollInFlight = false
            hasDeferredRepin = false
            return .cancelPendingScroll
        }

        // 2. Active user scroll gesture positioned clearly away from bottom without scrolling downward.
        //    Content or inset growth with no scroll movement is layout, not the user (invariant 7).
        if !isPureLayoutShift
            && !isScrollingDownward
            && new.distanceFromBottom > Self.disengageUpwardDistanceThreshold
        {
            isFollowingBottom = false
            pendingScrollToBottom = false
            isProgrammaticScrollInFlight = false
            hasDeferredRepin = false
            return .cancelPendingScroll
        }

        // 3. Re-latch ONLY when the user actively scrolls downward back within the bottom threshold.
        if !isFollowingBottom
            && isScrollingDownward
            && new.distanceFromBottom <= Self.reLatchBottomThreshold
        {
            isFollowingBottom = true
            hasUnreadBelow = false
        }

        // 4. Layout pushed the bottom away under a follower's own scroll phase: catch up once the
        //    phase returns to `.idle` (invariant 7), unless the user scrolls away first.
        if isFollowingBottom,
           isPureLayoutShift,
           new.distanceFromBottom > Self.bottomRubberBandTolerance
        {
            hasDeferredRepin = true
        }

        return .none
    }

    /// A width change rewrapped every bubble (invariant 7). A follower stays pinned; a reader keeps
    /// their place as a fraction of the content (`FeedReadingAnchor.reflowedMinY`).
    private mutating func handleWidthReflow(
        from old: FeedScrollMetrics,
        to new: FeedScrollMetrics
    ) -> FeedScrollGeometryEffect {
        if isFollowingBottom {
            reflowReadingFraction = nil
            guard new.distanceFromBottom > Self.bottomRubberBandTolerance else { return .none }
            guard !isProgrammaticScrollInFlight,
                  scrollPhase != .animating,
                  scrollPhase != .tracking,
                  scrollPhase != .interacting
            else {
                hasDeferredRepin = true
                return .none
            }
            return .repinToBottom
        }
        // The reader's own drag decides where they are.
        guard scrollPhase != .interacting else {
            reflowReadingFraction = nil
            return .none
        }
        guard let fraction = reflowReadingFraction ?? FeedReadingAnchor.readingFraction(of: old) else {
            return .none
        }
        reflowReadingFraction = fraction
        let target = FeedReadingAnchor.reflowedMinY(fraction: fraction, in: new)
        // Nothing rewrapped taller or shorter: the reader is already in place.
        guard abs(target - new.visibleMinY) >= FeedReadingAnchor.minimumShift else { return .none }
        return .restoreReadingPosition(visibleMinY: target)
    }

    /// Rows above a scrolled-up reader moved by `shift` points in content coordinates
    /// (`FeedReadingAnchor.settle`): top rows dropped at the 150-row cap, the summary card or
    /// decision banner resized. The scroll view kept its offset from the top, so the reader's lines
    /// moved; returns the viewport top that puts them back. A follower, an active user scroll or a
    /// resting finger gets `.none`.
    public mutating func handleRowsAboveReaderShift(
        _ shift: Double,
        metrics: FeedScrollMetrics
    ) -> FeedScrollGeometryEffect {
        guard shift != 0,
              !isFollowingBottom,
              !isUserScrollActive,
              scrollPhase != .tracking,
              metrics.contentHeight > 0,
              metrics.visibleHeight > 0
        else { return .none }
        return .restoreReadingPosition(
            visibleMinY: FeedReadingAnchor.clampedMinY(metrics.visibleMinY + shift, in: metrics)
        )
    }

    /// An automatic follow scroll folded into the explicit scroll already in flight: that scroll
    /// catches up once it settles instead of being cancelled and restarted.
    mutating func deferRepin() {
        guard isFollowingBottom else { return }
        hasDeferredRepin = true
    }

    /// Processes a change in the feed tail signature using the state machine's tracked `isUserScrollActive`.
    public mutating func handleTailChange(
        from old: FeedTailSignature,
        to new: FeedTailSignature,
        hasVisibleContent: Bool
    ) -> FeedTailUpdateEffect {
        handleTailChange(
            from: old,
            to: new,
            hasVisibleContent: hasVisibleContent,
            isUserScrollActive: isUserScrollActive
        )
    }

    /// Processes a change in the feed tail signature (incoming messages, voice turns, tool activity,
    /// optimistic sends, or working-state flips).
    public mutating func handleTailChange(
        from old: FeedTailSignature,
        to new: FeedTailSignature,
        hasVisibleContent: Bool,
        isUserScrollActive explicitUserScrollActive: Bool
    ) -> FeedTailUpdateEffect {
        guard old.spaceKey == new.spaceKey else { return .none }
        guard hasVisibleContent || new.optimisticCount > 0 || new.isWorking else { return .none }

        let didUserSubmitOptimistic = new.optimisticCount > old.optimisticCount
        if pendingScrollToBottom || didUserSubmitOptimistic {
            pendingScrollToBottom = false
            isFollowingBottom = true
            hasUnreadBelow = false
            return .scrollToBottom(isExplicitUserAction: true)
        }

        if isFollowingBottom {
            guard !explicitUserScrollActive else {
                // The follower's own scroll phase: catch up on `.idle` (invariant 7).
                hasDeferredRepin = true
                return .none
            }
            hasUnreadBelow = false
            if scrollPhase == .tracking {
                // A finger rests on the Feed: catch up once it lifts (invariant 8).
                hasDeferredRepin = true
                return .none
            }
            return .scrollToBottom(isExplicitUserAction: false)
        }

        if !new.isOnlyStatusOrPhaseChange(from: old) {
            hasUnreadBelow = true
        }
        return .none
    }

    /// Called when the app returns to foreground (`scenePhase == .active`) or the Feed tab becomes active.
    /// Clears any interrupted scroll phase/programmatic flags and requests a non-animated re-pin ONLY
    /// when `isFollowingBottom` is true so users reading history are never yanked on unlock.
    public mutating func handleBecameActive() -> FeedTailUpdateEffect {
        scrollPhase = .idle
        isProgrammaticScrollInFlight = false
        hasDeferredRepin = false
        reflowReadingFraction = nil
        hasUserInteractedInCurrentGesture = false
        guard isFollowingBottom else {
            return .none
        }
        hasUnreadBelow = false
        pendingScrollToBottom = false
        return .repinToBottomWithoutAnimation
    }

    /// Called when the user explicitly taps the "Jump to latest" pill.
    public mutating func jumpToLatest() {
        reflowReadingFraction = nil
        isFollowingBottom = true
        hasUnreadBelow = false
        pendingScrollToBottom = false
    }

    /// Called when the user explicitly submits a new message from the composer.
    public mutating func userSubmittedPrompt() {
        reflowReadingFraction = nil
        isFollowingBottom = true
        hasUnreadBelow = false
        pendingScrollToBottom = true
    }

    /// Clears a pending composer scroll request if the send aborted before adding an optimistic bubble.
    public mutating func clearPendingScrollIfUnused() {
        pendingScrollToBottom = false
    }

    /// Resets scroll tracking when switching Spaces or toggling the local privacy lock.
    public mutating func resetForContextChange() {
        isFollowingBottom = true
        hasUnreadBelow = false
        pendingScrollToBottom = false
        scrollPhase = .idle
        isProgrammaticScrollInFlight = false
        hasDeferredRepin = false
        reflowReadingFraction = nil
        hasUserInteractedInCurrentGesture = false
    }
}

/// A scrolled-up reader's place to restore (`FeedScrollGeometryEffect.restoreReadingPosition`),
/// published by `FeedScrollController.readingRestore`. `sequence` makes each request distinct.
public struct FeedReadingRestore: Equatable, Sendable {
    public let visibleMinY: Double
    public let sequence: UInt64
}

/// Platform-agnostic `@MainActor` scroll controller shared by `MacFeedView` and iOS `FeedTabView`.
///
/// Keeps `FeedScrollFollowState`, `scrollTask`, `scrollTaskGeneration`, and the programmatic scroll
/// settle deadline strictly `@ObservationIgnored` so trackpad scroll ticks, streaming geometry updates,
/// and idle `cancelPendingScroll()` calls trigger **zero** SwiftUI view invalidations.
/// Only the compact scroll UI flags are observable and mutated strictly
/// on real state transitions.
@MainActor
@Observable
public final class FeedScrollController {
    public private(set) var isFollowingBottom: Bool = true
    public private(set) var hasUnreadBelow: Bool = false
    public private(set) var shouldShowJumpToLatestPill: Bool = false
    /// Whether the scroll view itself must keep the bottom in place when its content changes size, in the frame
    /// that shows the change. The scrolls scheduled here run a turn later, and a frame in between shows whatever
    /// is at the old offset: older messages, when rows above grew (JND-187). False for a reader, for a sent message
    /// that is to glide in, and while the user scrolls or rests a finger on the Feed.
    public private(set) var holdsBottomOnSizeChange: Bool = true
    /// The latest reader restore. Only the Feed's scroll-position modifier reads it, so a restore
    /// re-runs that modifier and never the Feed body.
    public private(set) var readingRestore: FeedReadingRestore?

    @ObservationIgnored private var state = FeedScrollFollowState()
    @ObservationIgnored private var readingAnchor = FeedReadingAnchor()
    @ObservationIgnored private var isReadingAnchorSettleScheduled = false
    /// Probe moves in the current layout pass are not rows above the reader changing: a width
    /// rewrap (the width restore covers the reader) or the Feed being inactive (its scroll geometry
    /// is not tracked). The next settle folds them into the baseline without restoring.
    @ObservationIgnored private var isReadingAnchorRestoreSuppressed = false
    @ObservationIgnored private var lastMetrics: FeedScrollMetrics?
    /// A published restore the scroll view has not reported yet. Geometry ticks before it lands
    /// still carry the old offset; they are read at this offset so a second restore (an eviction
    /// right after a rewrap) builds on the first instead of undoing it (Neon r2).
    @ObservationIgnored private var pendingRestoreMinY: Double?
    /// False while the Feed is covered or on another tab: the views stop forwarding scroll
    /// geometry then, so probe moves only refresh the baseline. Set by the views with their
    /// `isActive`.
    @ObservationIgnored public var isFeedActive = true
    @ObservationIgnored private var readingRestoreSequence: UInt64 = 0
    /// The scroll task is an explicit, animated scroll (send, Jump to latest).
    @ObservationIgnored private var currentScrollIsAnimated = false
    @ObservationIgnored private var scrollTask: Task<Void, Never>?
    @ObservationIgnored private var scrollTaskGeneration: UInt64 = 0
    @ObservationIgnored private var programmaticGuardDeadline: ContinuousClock.Instant?
    /// The current scroll task already called `performScroll`, without animation, so content that
    /// grows now is not covered by it.
    @ObservationIgnored private var currentScrollRanUnanimated = false
    @ObservationIgnored private let nonAnimatedSettleDuration: Duration
    @ObservationIgnored private let animatedSettleDuration: Duration
    @ObservationIgnored public var onUIStateChange: ((_ isFollowingBottom: Bool, _ shouldShowJumpToLatestPill: Bool) -> Void)?

    public init(
        nonAnimatedSettleDuration: Duration = .milliseconds(45),
        animatedSettleDuration: Duration = .milliseconds(250)
    ) {
        self.nonAnimatedSettleDuration = nonAnimatedSettleDuration
        self.animatedSettleDuration = animatedSettleDuration
    }

    public var isProgrammaticScrollInFlight: Bool {
        if state.isProgrammaticScrollInFlight {
            return true
        }
        if let deadline = programmaticGuardDeadline {
            return ContinuousClock.now < deadline
        }
        return false
    }

    public var hasPendingScrollTask: Bool {
        scrollTask != nil
    }

    /// The follow state's own programmatic flag (tests; `isProgrammaticScrollInFlight` also counts
    /// the guard deadline).
    var stateMarksProgrammaticScroll: Bool {
        state.isProgrammaticScrollInFlight
    }

    /// Tests: what an `.idle` callback arriving after the guard window does, without the timing.
    func lapseProgrammaticGuardForTesting() {
        programmaticGuardDeadline = nil
        state.endProgrammaticScroll()
    }

    public var currentGeneration: UInt64 {
        scrollTaskGeneration
    }

    public var isUserScrollActive: Bool {
        state.isUserScrollActive
    }

    @discardableResult
    public func handleScrollPhaseChange(
        from oldPhase: FeedScrollPhase,
        to newPhase: FeedScrollPhase
    ) -> FeedScrollGeometryEffect {
        let withinGuardWindow: Bool
        if let deadline = programmaticGuardDeadline {
            withinGuardWindow = ContinuousClock.now < deadline
        } else {
            withinGuardWindow = false
        }

        if newPhase == .interacting {
            programmaticGuardDeadline = nil
        }

        let effect = state.handleScrollPhaseChange(from: oldPhase, to: newPhase)

        // Preserve programmatic scroll protection across transient `.idle` callbacks until the
        // settle window expires so delayed AppKit/UIKit geometry ticks cannot falsely disengage.
        if newPhase == .idle && withinGuardWindow {
            state.beginProgrammaticScroll()
        }

        var result = effect
        if effect == .cancelPendingScroll {
            cancelPendingScroll()
        } else if newPhase == .idle,
                  scrollTask == nil,
                  state.isFollowingBottom,
                  state.takeDeferredRepin()
        {
            // Follow scrolls that waited for a resting finger (or an earlier deferral) catch up.
            result = .repinToBottom
        }
        syncObservedUIState()
        return result
    }

    @discardableResult
    public func handleScrollMetrics(
        from old: FeedScrollMetrics,
        to new: FeedScrollMetrics
    ) -> FeedScrollGeometryEffect {
        if let deadline = programmaticGuardDeadline, ContinuousClock.now >= deadline, scrollTask == nil {
            programmaticGuardDeadline = nil
            state.endProgrammaticScroll()
        }
        guard old != new else { return .none }
        var old = old
        var new = new
        if let pending = pendingRestoreMinY {
            if abs(new.visibleMinY - pending) < FeedReadingAnchor.minimumShift || !isProgrammaticScrollInFlight {
                pendingRestoreMinY = nil  // landed, or the guard ran out
            } else {
                old = old.withVisibleMinY(pending)
                new = new.withVisibleMinY(FeedReadingAnchor.clampedMinY(pending, in: new))
            }
        }
        if new.contentHeight > 0, new.visibleHeight > 0 {
            lastMetrics = new
        }
        if new.hasRewrapped(from: old) {
            // The probes rewrapped too; consumed by a settle on the next turn even if none moved.
            isReadingAnchorRestoreSuppressed = true
            scheduleReadingAnchorSettle()
        }
        var effect = state.handleScrollMetrics(from: old, to: new)
        if effect == .cancelPendingScroll {
            cancelPendingScroll()
        }
        // Content grew while following, during a programmatic scroll's guard window. If no scroll
        // is still to run (or the one that ran was unanimated), repin now; otherwise the pending
        // scroll lands on the new bottom, or an animated one catches up when it settles. A resting
        // finger or a user scroll waits for `.idle`.
        if effect == .none,
           state.hasDeferredRepin,
           scrollTask == nil || currentScrollRanUnanimated,
           !state.isUserScrollActive,
           state.scrollPhase != .tracking,
           state.scrollPhase != .animating
        {
            _ = state.takeDeferredRepin()
            effect = .repinToBottom
        }
        if case .restoreReadingPosition(let minY) = effect {
            publishReadingRestore(visibleMinY: minY)
        }
        syncObservedUIState()
        return effect
    }

    /// One of the oldest Feed rows (`FeedReadingAnchor.probeRowCount`) reports its top edge in
    /// `FeedReadingAnchor.coordinateSpaceName` coordinates. Readings from one layout pass are
    /// settled together on the next main-actor turn.
    public func recordReadingProbe(rowID: String, minY: Double) {
        readingAnchor.record(rowID: rowID, minY: minY)
        if !isFeedActive {
            isReadingAnchorRestoreSuppressed = true
        }
        scheduleReadingAnchorSettle()
    }

    /// A probed row disappeared (evicted, or no longer among the oldest rows).
    public func removeReadingProbe(rowID: String) {
        readingAnchor.remove(rowID: rowID)
        if !isFeedActive {
            isReadingAnchorRestoreSuppressed = true
        }
        scheduleReadingAnchorSettle()
    }

    private func scheduleReadingAnchorSettle() {
        guard !isReadingAnchorSettleScheduled else { return }
        isReadingAnchorSettleScheduled = true
        Task { @MainActor [weak self] in
            self?.settleReadingAnchor()
        }
    }

    /// Settles the probe readings of the last layout pass and restores a scrolled-up reader whose
    /// lines moved. Internal so tests can settle without waiting for the scheduled task.
    @discardableResult
    func settleReadingAnchor() -> FeedScrollGeometryEffect {
        isReadingAnchorSettleScheduled = false
        let suppressed = isReadingAnchorRestoreSuppressed || !isFeedActive
        isReadingAnchorRestoreSuppressed = false
        guard readingAnchor.hasPendingReadings else { return .none }
        guard let metrics = lastMetrics else {
            _ = readingAnchor.settle(readerMinY: 0)
            return .none
        }
        let shift = readingAnchor.settle(readerMinY: metrics.visibleMinY)
        guard !suppressed else { return .none }
        let effect = state.handleRowsAboveReaderShift(shift, metrics: metrics)
        if case .restoreReadingPosition(let minY) = effect {
            publishReadingRestore(visibleMinY: minY)
        }
        return effect
    }

    /// Publishes a reader restore and guards the jump it causes as programmatic, so it never reads
    /// as the user scrolling (no disengage, no re-latch).
    private func publishReadingRestore(visibleMinY: Double) {
        state.beginProgrammaticScroll()
        programmaticGuardDeadline = ContinuousClock.now + nonAnimatedSettleDuration
        // The scroll view will report this offset; later restores and settles start from it.
        pendingRestoreMinY = visibleMinY
        lastMetrics = lastMetrics?.withVisibleMinY(visibleMinY)
        readingRestoreSequence &+= 1
        readingRestore = FeedReadingRestore(visibleMinY: visibleMinY, sequence: readingRestoreSequence)
    }

    @discardableResult
    public func handleTailChange(
        from old: FeedTailSignature,
        to new: FeedTailSignature,
        hasVisibleContent: Bool
    ) -> FeedTailUpdateEffect {
        let effect = state.handleTailChange(
            from: old,
            to: new,
            hasVisibleContent: hasVisibleContent
        )
        syncObservedUIState()
        return effect
    }

    @discardableResult
    public func handleBecameActive() -> FeedTailUpdateEffect {
        programmaticGuardDeadline = nil
        let effect = state.handleBecameActive()
        syncObservedUIState()
        return effect
    }

    public func jumpToLatest() {
        state.jumpToLatest()
        syncObservedUIState()
    }

    public func userSubmittedPrompt() {
        state.userSubmittedPrompt()
        syncObservedUIState()
    }

    public func clearPendingScrollIfUnused() {
        state.clearPendingScrollIfUnused()
        syncObservedUIState()
    }

    public func resetForContextChange() {
        cancelPendingScroll()
        state.resetForContextChange()
        readingAnchor.reset()
        isReadingAnchorRestoreSuppressed = false
        lastMetrics = nil
        pendingRestoreMinY = nil
        syncObservedUIState()
    }

    /// Cancels any in-flight or pending programmatic scroll. Strictly no-ops when idle so
    /// repeated scroll ticks never bump generations or trigger unnecessary work.
    public func cancelPendingScroll() {
        guard scrollTask != nil || state.isProgrammaticScrollInFlight || programmaticGuardDeadline != nil else {
            return
        }
        scrollTaskGeneration &+= 1
        scrollTask?.cancel()
        scrollTask = nil
        currentScrollIsAnimated = false
        programmaticGuardDeadline = nil
        pendingRestoreMinY = nil
        state.endProgrammaticScroll()
        syncObservedUIState()
    }

    /// Schedules a one-way programmatic scroll to bottom, asserting the programmatic guard
    /// synchronously before yielding and holding it across the settle duration (`>= 45ms`) so
    /// delayed scroll-geometry notifications are never misclassified as user scroll-up intent.
    public func scheduleScrollToBottom(
        animated: Bool,
        isExplicitUserAction: Bool,
        reduceMotion: Bool,
        isActive: @escaping @MainActor () -> Bool,
        performScroll: @escaping @MainActor (_ shouldAnimate: Bool) -> Void
    ) {
        // A send or Jump to latest is gliding to the bottom: a follow scroll for a tail update
        // (delivered, reconciled, live card) joins its catch-up instead of cancelling the glide
        // and jumping (JND-120).
        if scrollTask != nil, currentScrollIsAnimated, !isExplicitUserAction {
            state.deferRepin()
            return
        }
        if scrollTask != nil {
            scrollTask?.cancel()
            scrollTask = nil
        }
        scrollTaskGeneration &+= 1
        let myGen = scrollTaskGeneration
        let shouldAnimate = animated && isExplicitUserAction && !reduceMotion
        let settleDuration = shouldAnimate ? animatedSettleDuration : nonAnimatedSettleDuration
        currentScrollIsAnimated = shouldAnimate
        syncObservedUIState()

        // Assert guard synchronously BEFORE yielding so any intervening layout-shift ticks stay guarded.
        state.beginProgrammaticScroll()
        programmaticGuardDeadline = ContinuousClock.now + settleDuration
        currentScrollRanUnanimated = false

        scrollTask = Task { @MainActor [weak self] in
            // Wait one layout pass so composer height collapse and new bubble layout settle first.
            await Task.yield()
            guard let self, !Task.isCancelled, self.scrollTaskGeneration == myGen else { return }
            guard isActive(), self.state.isFollowingBottom else {
                self.finishProgrammaticScroll(generation: myGen)
                return
            }
            if !isExplicitUserAction && self.state.isUserScrollActive {
                self.finishProgrammaticScroll(generation: myGen)
                return
            }

            self.state.beginProgrammaticScroll()
            self.programmaticGuardDeadline = ContinuousClock.now + settleDuration
            // This scroll lands on the bottom as laid out now, covering any growth so far.
            _ = self.state.takeDeferredRepin()
            performScroll(shouldAnimate)
            self.currentScrollRanUnanimated = !shouldAnimate

            try? await Task.sleep(for: settleDuration)
            guard !Task.isCancelled, self.scrollTaskGeneration == myGen else { return }
            // Content that grew during an animated scroll is caught up once it has settled.
            if self.state.takeDeferredRepin(),
               isActive(),
               self.state.isFollowingBottom,
               !self.state.isUserScrollActive
            {
                // A fresh programmatic scroll: an `.idle` callback after the animated guard window
                // may already have cleared the flag.
                self.state.beginProgrammaticScroll()
                self.programmaticGuardDeadline = ContinuousClock.now + self.nonAnimatedSettleDuration
                // The glide is over; a follow scroll from here on may replace this catch-up.
                self.currentScrollIsAnimated = false
                self.syncObservedUIState()
                performScroll(false)
                self.currentScrollRanUnanimated = true
                try? await Task.sleep(for: self.nonAnimatedSettleDuration)
                guard !Task.isCancelled, self.scrollTaskGeneration == myGen else { return }
            }
            self.finishProgrammaticScroll(generation: myGen)
        }
    }

    private func finishProgrammaticScroll(generation myGen: UInt64) {
        guard scrollTaskGeneration == myGen else { return }
        scrollTask = nil
        currentScrollIsAnimated = false
        programmaticGuardDeadline = nil
        state.endProgrammaticScroll()
        syncObservedUIState()
    }

    private func syncObservedUIState() {
        let nextFollowing = state.isFollowingBottom
        let nextUnread = state.hasUnreadBelow
        let nextShowPill = state.shouldShowJumpToLatestPill
        var changed = false
        if isFollowingBottom != nextFollowing {
            isFollowingBottom = nextFollowing
            changed = true
        }
        if shouldShowJumpToLatestPill != nextShowPill {
            shouldShowJumpToLatestPill = nextShowPill
            changed = true
        }
        if hasUnreadBelow != nextUnread {
            hasUnreadBelow = nextUnread
            changed = true
        }
        let nextHoldsBottom = nextFollowing
            && !state.pendingScrollToBottom
            && !currentScrollIsAnimated
            && !state.isUserScrollActive
            && state.scrollPhase != .tracking
        if holdsBottomOnSizeChange != nextHoldsBottom {
            holdsBottomOnSizeChange = nextHoldsBottom
        }
        if changed {
            onUIStateChange?(isFollowingBottom, shouldShowJumpToLatestPill)
        }
    }
}
