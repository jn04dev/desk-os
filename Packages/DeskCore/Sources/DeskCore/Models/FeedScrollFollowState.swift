import Foundation

/// Platform-agnostic snapshot of a feed `ScrollView`'s vertical geometry.
public struct FeedScrollMetrics: Equatable, Sendable {
    public let contentHeight: Double
    public let visibleHeight: Double
    public let visibleMinY: Double
    public let visibleMaxY: Double

    public init(
        contentHeight: Double,
        visibleHeight: Double,
        visibleMinY: Double,
        visibleMaxY: Double
    ) {
        self.contentHeight = contentHeight
        self.visibleHeight = visibleHeight
        self.visibleMinY = visibleMinY
        self.visibleMaxY = visibleMaxY
    }

    /// Remaining scrollable distance below the current viewport bottom.
    /// Negative or zero means the viewport is at or rubber-banding past the bottom.
    public var distanceFromBottom: Double {
        contentHeight - visibleMaxY
    }
}

/// Snapshot of the feed tail used to detect meaningful incoming updates versus status-only flips.
public struct FeedTailSignature: Equatable, Sendable {
    public let spaceKey: String
    public let count: Int
    public let lastItemID: String
    public let lastTextLength: Int
    public let optimisticCount: Int
    public let lastOptimisticID: String
    public let lastOptimisticPhase: OptimisticSendPhase?
    public let isWorking: Bool

    public init(
        spaceKey: String,
        count: Int,
        lastItemID: String,
        lastTextLength: Int,
        optimisticCount: Int,
        lastOptimisticID: String,
        lastOptimisticPhase: OptimisticSendPhase?,
        isWorking: Bool
    ) {
        self.spaceKey = spaceKey
        self.count = count
        self.lastItemID = lastItemID
        self.lastTextLength = lastTextLength
        self.optimisticCount = optimisticCount
        self.lastOptimisticID = lastOptimisticID
        self.lastOptimisticPhase = lastOptimisticPhase
        self.isWorking = isWorking
    }

    /// True when no feed items or optimistic sends were added/edited and only live phase/working state flipped.
    public func isOnlyStatusOrPhaseChange(from previous: FeedTailSignature) -> Bool {
        previous.count == count
            && previous.lastItemID == lastItemID
            && previous.lastTextLength == lastTextLength
            && previous.optimisticCount == optimisticCount
            && previous.lastOptimisticID == lastOptimisticID
    }
}

/// Side effect requested by `FeedScrollFollowState.handleScrollMetrics`.
public enum FeedScrollGeometryEffect: Equatable, Sendable {
    case none
    case cancelPendingScroll
}

/// Side effect requested by `FeedScrollFollowState.handleTailChange`.
public enum FeedTailUpdateEffect: Equatable, Sendable {
    case none
    case scrollToBottom(isExplicitUserAction: Bool)
}

/// Pure anti-yank bottom-follow state machine shared by Desk Mac (`MacFeedView`) and Desk iOS (`FeedTabView`).
///
/// Design invariants:
/// 1. Any upward scroll movement above the bottom rubber-band zone immediately disengages bottom-follow
///    and cancels any in-flight programmatic scroll — even when still close to the bottom.
/// 2. While disengaged (`isFollowingBottom == false`), incoming assistant messages, live voice turns,
///    tool updates, or `isWorking` phase flips NEVER auto-scroll; meaningful incoming updates raise
///    `hasUnreadBelow` so the minimalist "Jump to latest" pill appears.
/// 3. Bottom-follow only re-engages when the user actively scrolls downward back within 32 pt of the
///    bottom, taps "Jump to latest", explicitly submits a composer prompt, switches Space, or when all
///    content fits inside the viewport without scrolling.
public struct FeedScrollFollowState: Equatable, Sendable {
    public static let reLatchBottomThreshold: Double = 32
    public static let disengageUpwardDistanceThreshold: Double = 40
    public static let scrollDeltaEpsilon: Double = 0.5
    public static let bottomRubberBandTolerance: Double = 2
    public static let viewportResizeEpsilon: Double = 1

    public private(set) var isFollowingBottom: Bool
    public private(set) var hasUnreadBelow: Bool
    public private(set) var pendingScrollToBottom: Bool

    public init(
        isFollowingBottom: Bool = true,
        hasUnreadBelow: Bool = false,
        pendingScrollToBottom: Bool = false
    ) {
        self.isFollowingBottom = isFollowingBottom
        self.hasUnreadBelow = hasUnreadBelow
        self.pendingScrollToBottom = pendingScrollToBottom
    }

    /// Whether the minimalist floating "Jump to latest" pill should be presented.
    public var shouldShowJumpToLatestPill: Bool {
        hasUnreadBelow && !isFollowingBottom
    }

    /// Processes a scroll geometry transition from SwiftUI's `onScrollGeometryChange`.
    public mutating func handleScrollMetrics(
        from old: FeedScrollMetrics,
        to new: FeedScrollMetrics,
        isUserScrollActive: Bool
    ) -> FeedScrollGeometryEffect {
        // Ignore unlaid-out frames or the initial measurement where `old` is empty.
        guard new.contentHeight > 0, new.visibleHeight > 0 else { return .none }
        guard old.contentHeight > 0, old.visibleHeight > 0 else { return .none }

        // If the entire feed fits inside the visible viewport, there is no scrollable history below.
        if new.contentHeight <= new.visibleHeight + Self.viewportResizeEpsilon {
            isFollowingBottom = true
            hasUnreadBelow = false
            return .none
        }

        let didViewportResize = abs(new.visibleHeight - old.visibleHeight) > Self.viewportResizeEpsilon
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

        let isScrollingUpward = !didViewportResize && isAboveBottom && movedUpward
        let isScrollingDownward = !didViewportResize && movedDownward

        // 1. Upward scroll ALWAYS disengages immediately (even when distanceFromBottom <= 32)
        //    and cancels any scheduled scroll-to-bottom task.
        if isScrollingUpward {
            isFollowingBottom = false
            pendingScrollToBottom = false
            return .cancelPendingScroll
        }

        // 2. Active user scroll gesture positioned clearly away from bottom without scrolling downward.
        if isUserScrollActive
            && !didViewportResize
            && !isScrollingDownward
            && new.distanceFromBottom > Self.disengageUpwardDistanceThreshold
        {
            isFollowingBottom = false
            pendingScrollToBottom = false
            return .cancelPendingScroll
        }

        // 3. Re-latch ONLY when the user actively scrolls downward back to the bottom threshold.
        if !isFollowingBottom
            && isScrollingDownward
            && new.distanceFromBottom <= Self.reLatchBottomThreshold
        {
            isFollowingBottom = true
            hasUnreadBelow = false
        }

        return .none
    }

    /// Processes a change in the feed tail signature (incoming messages, voice turns, tool activity,
    /// optimistic sends, or working-state flips).
    public mutating func handleTailChange(
        from old: FeedTailSignature,
        to new: FeedTailSignature,
        hasVisibleContent: Bool,
        isUserScrollActive: Bool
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
            guard !isUserScrollActive else { return .none }
            hasUnreadBelow = false
            return .scrollToBottom(isExplicitUserAction: false)
        }

        if !new.isOnlyStatusOrPhaseChange(from: old) {
            hasUnreadBelow = true
        }
        return .none
    }

    /// Called when the user explicitly taps the "Jump to latest" pill.
    public mutating func jumpToLatest() {
        isFollowingBottom = true
        hasUnreadBelow = false
        pendingScrollToBottom = false
    }

    /// Called when the user explicitly submits a new message from the composer.
    public mutating func userSubmittedPrompt() {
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
    }
}
