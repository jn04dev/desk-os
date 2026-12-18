import Foundation
import Testing
@testable import DeskCore

/// Scroll anchoring for the two reports of 2026-12-17 (JND-120):
/// 1. Mac: opening the split file preview halves the Feed's width, every bubble rewraps, and the
///    Feed jumped far up the history (the scroll view keeps its offset from the top).
/// 2. iOS: reading higher up while a reply streams, or sending while scrolled up, the Feed jumped
///    around instead of staying where the reader was.
@Suite("Feed scroll anchoring: width rewrap, rows above the reader, streaming and send while reading")
struct FeedScrollReadingAnchorTests {
    static func metrics(
        content: Double,
        minY: Double,
        visible: Double = 600,
        width: Double = 785
    ) -> FeedScrollMetrics {
        FeedScrollMetrics(
            contentHeight: content,
            visibleHeight: visible,
            visibleMinY: minY,
            visibleMaxY: minY + visible,
            contentWidth: width
        )
    }

    static func signature(
        count: Int = 150,
        firstItemID: String = "m-1",
        lastItemID: String = "m-150",
        lastTextLength: Int = 400,
        fingerprint: UInt64 = 1,
        optimisticCount: Int = 0,
        lastOptimisticID: String = "",
        phase: OptimisticSendPhase? = nil,
        isWorking: Bool = true
    ) -> FeedTailSignature {
        FeedTailSignature(
            spaceKey: "athena",
            count: count,
            firstItemID: firstItemID,
            lastItemID: lastItemID,
            lastTextLength: lastTextLength,
            contentFingerprint: fingerprint,
            optimisticCount: optimisticCount,
            lastOptimisticID: lastOptimisticID,
            lastOptimisticPhase: phase,
            isWorking: isWorking
        )
    }

    /// A controller whose reader has scrolled up with a real drag (the only way it disengages).
    @MainActor
    static func readingController(
        content: Double = 4275,
        minY: Double = 2142,
        nonAnimated: Duration = .milliseconds(45),
        animated: Duration = .milliseconds(250)
    ) -> FeedScrollController {
        let controller = FeedScrollController(nonAnimatedSettleDuration: nonAnimated, animatedSettleDuration: animated)
        controller.handleScrollPhaseChange(from: .idle, to: .interacting)
        controller.handleScrollMetrics(
            from: metrics(content: content, minY: content - 600),
            to: metrics(content: content, minY: minY)
        )
        controller.handleScrollPhaseChange(from: .interacting, to: .idle)
        return controller
    }

    @MainActor
    static func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - 1. Width rewrap (Mac split preview)

    @Test("Split preview narrows the Feed while pinned: stays pinned and re-pins, never detaches")
    func widthRewrapWhilePinnedRepins() {
        var state = FeedScrollFollowState()
        // Measured on macOS 27: 785 -> 385 pt content width, 4275 -> 7923 pt content, offset kept.
        let effect = state.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 3675, width: 785),
            to: Self.metrics(content: 7923, minY: 3675, width: 385)
        )
        #expect(effect == .repinToBottom)
        #expect(state.isFollowingBottom)
        #expect(!state.hasUnreadBelow)
    }

    @Test("Split preview opens during trackpad momentum while pinned: layout never reads as scrolling up")
    func widthRewrapDuringMomentumKeepsFollow() {
        var state = FeedScrollFollowState()
        _ = state.handleScrollPhaseChange(from: .idle, to: .interacting)
        _ = state.handleScrollPhaseChange(from: .interacting, to: .decelerating)
        #expect(state.isUserScrollActive)
        let effect = state.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 3675, width: 785),
            to: Self.metrics(content: 7923, minY: 3675, width: 385)
        )
        #expect(effect == .repinToBottom)
        #expect(state.isFollowingBottom)

        // The same rewrap during a finger drag waits (no fight with the drag), still following.
        var dragging = FeedScrollFollowState()
        _ = dragging.handleScrollPhaseChange(from: .idle, to: .interacting)
        let dragEffect = dragging.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 3675, width: 785),
            to: Self.metrics(content: 7923, minY: 3675, width: 385)
        )
        #expect(dragEffect == .none)
        #expect(dragging.isFollowingBottom)
        #expect(dragging.hasDeferredRepin)
    }

    @Test("Content growth alone during a user scroll phase never detaches a follower")
    func pureLayoutGrowthDuringUserPhaseKeepsFollow() {
        var state = FeedScrollFollowState()
        _ = state.handleScrollPhaseChange(from: .idle, to: .interacting)
        _ = state.handleScrollPhaseChange(from: .interacting, to: .decelerating)
        // Same width, content grew 300 pt below a still viewport (e.g. a streamed chunk, or the
        // rewrap when width is not reported).
        let effect = state.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 3675),
            to: Self.metrics(content: 4575, minY: 3675)
        )
        #expect(effect == .none)
        #expect(state.isFollowingBottom)
        // ... and it catches up once the phase returns to idle (never stranded above the bottom).
        #expect(state.hasDeferredRepin)
    }

    @Test("A follower whose own scroll phase hid streamed growth is re-pinned on idle, not stranded")
    @MainActor
    func followerCatchesUpAfterUserPhase() {
        let controller = FeedScrollController()
        controller.handleScrollPhaseChange(from: .idle, to: .interacting)
        controller.handleScrollPhaseChange(from: .interacting, to: .decelerating)
        let tail = controller.handleTailChange(
            from: Self.signature(lastTextLength: 400),
            to: Self.signature(lastTextLength: 437, fingerprint: 2),
            hasVisibleContent: true
        )
        #expect(tail == .none)
        let geometry = controller.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 3675),
            to: Self.metrics(content: 4375, minY: 3675)
        )
        #expect(geometry == .none)
        #expect(controller.isFollowingBottom)
        #expect(!controller.shouldShowJumpToLatestPill)
        #expect(controller.handleScrollPhaseChange(from: .decelerating, to: .idle) == .repinToBottom)
    }

    @Test("A width change that rewraps nothing taller asks for no restore")
    @MainActor
    func widthChangeWithoutRewrapDoesNothing() {
        let controller = Self.readingController()
        let effect = controller.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142, width: 785),
            to: Self.metrics(content: 4275, minY: 2142, width: 760)
        )
        #expect(effect == .none)
        #expect(controller.readingRestore == nil)
        #expect(!controller.isFollowingBottom)
    }

    @Test("Split preview opens and closes while reading: the reader keeps their place, follow stays off")
    func widthRewrapWhileReadingRestoresPlace() {
        var state = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)
        let open = state.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142, width: 785),
            to: Self.metrics(content: 7923, minY: 2142, width: 385)
        )
        // Same fraction of the content (2142 / 4275 of 7923); the measured row landed within 4 pt.
        guard case .restoreReadingPosition(let openMinY) = open else {
            Issue.record("expected a restore, got \(open)")
            return
        }
        #expect(abs(openMinY - 2142.0 / 4275.0 * 7923.0) < 0.001)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)
        #expect(!state.pendingScrollToBottom)

        let close = state.handleScrollMetrics(
            from: Self.metrics(content: 7923, minY: openMinY, width: 385),
            to: Self.metrics(content: 4275, minY: openMinY, width: 785)
        )
        guard case .restoreReadingPosition(let closeMinY) = close else {
            Issue.record("expected a restore, got \(close)")
            return
        }
        #expect(abs(closeMinY - 2142) < 0.5)
        #expect(!state.isFollowingBottom)
    }

    @Test("A reflow restore is clamped to the new scrollable range")
    func reflowRestoreIsClamped() {
        let deep = FeedReadingAnchor.reflowedMinY(
            from: Self.metrics(content: 4000, minY: 3390, width: 400),
            to: Self.metrics(content: 2000, minY: 3390, width: 800)
        )
        #expect(deep == 1400)
        let unknown = FeedReadingAnchor.reflowedMinY(
            from: FeedScrollMetrics(contentHeight: 0, visibleHeight: 600, visibleMinY: 0, visibleMaxY: 600),
            to: Self.metrics(content: 2000, minY: -20)
        )
        #expect(unknown == 0)
    }

    @Test("A reader's own drag during a width change is not overridden")
    func widthRewrapDuringReaderDragDoesNothing() {
        var state = FeedScrollFollowState(isFollowingBottom: false)
        _ = state.handleScrollPhaseChange(from: .idle, to: .interacting)
        let effect = state.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142, width: 785),
            to: Self.metrics(content: 7923, minY: 2142, width: 385)
        )
        #expect(effect == .none)
        #expect(!state.isFollowingBottom)
    }

    @Test("Metrics without a width (0) never take the rewrap path")
    func unknownWidthIsIgnored() {
        var state = FeedScrollFollowState(isFollowingBottom: false)
        let effect = state.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142, width: 0),
            to: Self.metrics(content: 7923, minY: 2142, width: 385)
        )
        #expect(effect == .none)
        #expect(Self.metrics(content: 4275, minY: 2142, width: 784.6).quantized().contentWidth == 784)
    }

    @Test("Controller publishes the width restore once and guards the jump it causes")
    @MainActor
    func controllerPublishesGuardedWidthRestore() {
        let controller = Self.readingController()
        #expect(!controller.isFollowingBottom)
        #expect(controller.readingRestore == nil)
        let effect = controller.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142, width: 785),
            to: Self.metrics(content: 7923, minY: 2142, width: 385)
        )
        guard case .restoreReadingPosition(let minY) = effect else {
            Issue.record("expected a restore, got \(effect)")
            return
        }
        #expect(controller.readingRestore?.visibleMinY == minY)
        #expect(controller.readingRestore?.sequence == 1)
        #expect(controller.isProgrammaticScrollInFlight)

        // The scroll view jumps to the restored offset: no layout shift, a downward move that ends
        // close to the bottom. Guarded, it neither re-latches nor disengages anything.
        let jump = controller.handleScrollMetrics(
            from: Self.metrics(content: 7923, minY: 2142, width: 385),
            to: Self.metrics(content: 7923, minY: 7300, width: 385)
        )
        #expect(jump == .none)
        #expect(!controller.isFollowingBottom)
        #expect(!controller.hasPendingScrollTask)
    }

    @Test("Live resize (10 frames, restores landing late) tracks the reader's first fraction exactly")
    @MainActor
    func multiFrameResizeDoesNotCompound() {
        let controller = Self.readingController(content: 4000, minY: 2000)
        var content = 4000.0
        var width = 800.0
        // Every frame reports the offset from before the last restore (it lands a frame later).
        for _ in 1...10 {
            let next = content + 400
            let effect = controller.handleScrollMetrics(
                from: Self.metrics(content: content, minY: 2000, width: width),
                to: Self.metrics(content: next, minY: 2000, width: width - 40)
            )
            #expect(effect == .restoreReadingPosition(visibleMinY: next / 2))
            content = next
            width -= 40
        }
        #expect(controller.readingRestore?.visibleMinY == 4000)
        // The last restore lands; a later unguarded change ends the run.
        controller.handleScrollMetrics(
            from: Self.metrics(content: 8000, minY: 2000, width: 400),
            to: Self.metrics(content: 8000, minY: 4000, width: 400)
        )
        controller.lapseProgrammaticGuardForTesting()
        controller.handleScrollMetrics(
            from: Self.metrics(content: 8000, minY: 4000, width: 400),
            to: Self.metrics(content: 8018, minY: 4000, width: 400)
        )
        // Widening now starts from where the reader is (4000 / 8018), not the old run's 50 %.
        let widen = controller.handleScrollMetrics(
            from: Self.metrics(content: 8018, minY: 4000, width: 400),
            to: Self.metrics(content: 4000, minY: 4000, width: 800)
        )
        guard case .restoreReadingPosition(let minY) = widen else {
            Issue.record("expected a restore, got \(widen)")
            return
        }
        #expect(abs(minY - 4000.0 / 8018.0 * 4000.0) < 0.001)
    }

    @Test("A run's fraction is dropped by a user drag, a follow re-engage or a context change")
    func reflowFractionClears() {
        var state = FeedScrollFollowState(isFollowingBottom: false)
        _ = state.handleScrollMetrics(
            from: Self.metrics(content: 4000, minY: 2000, width: 800),
            to: Self.metrics(content: 8000, minY: 2000, width: 400)
        )
        #expect(state.reflowReadingFraction == 0.5)
        _ = state.handleScrollPhaseChange(from: .idle, to: .interacting)
        #expect(state.reflowReadingFraction == nil)

        var jumped = FeedScrollFollowState(isFollowingBottom: false)
        _ = jumped.handleScrollMetrics(
            from: Self.metrics(content: 4000, minY: 2000, width: 800),
            to: Self.metrics(content: 8000, minY: 2000, width: 400)
        )
        jumped.jumpToLatest()
        #expect(jumped.reflowReadingFraction == nil)

        var reset = FeedScrollFollowState(isFollowingBottom: false)
        _ = reset.handleScrollMetrics(
            from: Self.metrics(content: 4000, minY: 2000, width: 800),
            to: Self.metrics(content: 8000, minY: 2000, width: 400)
        )
        reset.resetForContextChange()
        #expect(reset.reflowReadingFraction == nil)
    }

    @Test("An eviction settling before a width restore lands builds on that restore")
    @MainActor
    func evictionAfterPendingWidthRestoreBuildsOnIt() {
        let controller = Self.readingController()
        Self.seedProbes(controller)
        let width = controller.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142, width: 785),
            to: Self.metrics(content: 7923, minY: 2142, width: 385)
        )
        guard case .restoreReadingPosition(let restored) = width else {
            Issue.record("expected a restore, got \(width)")
            return
        }
        #expect(controller.settleReadingAnchor() == .none)  // the rewrap's own settle
        // A streamed chunk below arrives before the restore lands: still the old offset.
        controller.handleScrollMetrics(
            from: Self.metrics(content: 7923, minY: 2142, width: 385),
            to: Self.metrics(content: 7941, minY: 2142, width: 385)
        )
        // Then the oldest row is dropped: r3 540 -> 366 in the rewrapped layout.
        controller.removeReadingProbe(rowID: "r0")
        for (id, y) in [("r1", 18.0), ("r2", 192), ("r3", 366), ("r4", 540)] {
            controller.recordReadingProbe(rowID: id, minY: y)
        }
        controller.handleScrollMetrics(
            from: Self.metrics(content: 7941, minY: 2142, width: 385),
            to: Self.metrics(content: 7767, minY: 2142, width: 385)
        )
        #expect(controller.settleReadingAnchor() == .restoreReadingPosition(visibleMinY: restored - 174))
    }

    @Test("Growth deferred during a scroll animation waits for idle, then re-pins")
    @MainActor
    func deferralDuringAnimationWaitsForIdle() {
        let controller = FeedScrollController()
        controller.handleScrollPhaseChange(from: .idle, to: .animating)
        let effect = controller.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 3675),
            to: Self.metrics(content: 4335, minY: 3675)
        )
        #expect(effect == .none)
        #expect(controller.handleScrollPhaseChange(from: .animating, to: .idle) == .repinToBottom)
    }

    // MARK: - 2. Rows above the reader (150-row cap, summary card)

    @Test("Anchor: the reference is the lowest probed row at or above the reader")
    func anchorPicksNearestRowAboveReader() {
        var anchor = FeedReadingAnchor()
        for (id, y) in [("r0", 120.0), ("r1", 300), ("r2", 520), ("r3", 900)] {
            anchor.record(rowID: id, minY: y)
        }
        #expect(anchor.settle(readerMinY: 2142) == 0)

        // r0 (174 pt with spacing) is dropped at the cap; the others move up 174 pt; a row that
        // newly became one of the oldest reports for the first time.
        anchor.remove(rowID: "r0")
        anchor.record(rowID: "r1", minY: 126)
        anchor.record(rowID: "r2", minY: 346)
        anchor.record(rowID: "r3", minY: 726)
        anchor.record(rowID: "r4", minY: 1100)
        #expect(anchor.settle(readerMinY: 2142) == -174)

        // A reader between r1 and r2 follows r1 only: r2 growing below them is not a shift.
        anchor.record(rowID: "r3", minY: 800)
        #expect(anchor.settle(readerMinY: 200) == 0)

        // A reader above every probe (the header cards) has nothing above them to follow.
        anchor.record(rowID: "r1", minY: 226)
        anchor.record(rowID: "r2", minY: 446)
        #expect(anchor.settle(readerMinY: 50) == 0)
    }

    @Test("Anchor: sub-point moves are rounding, reset forgets everything")
    func anchorIgnoresNoiseAndResets() {
        var anchor = FeedReadingAnchor()
        anchor.record(rowID: "r0", minY: 100)
        _ = anchor.settle(readerMinY: 500)
        anchor.record(rowID: "r0", minY: 100.6)
        #expect(anchor.settle(readerMinY: 500) == 0)
        #expect(!anchor.hasPendingReadings)
        anchor.reset()
        anchor.record(rowID: "r0", minY: 400)
        #expect(anchor.settle(readerMinY: 500) == 0)
    }

    @Test("Rows dropped above a reader at the 150-row cap: restored exactly, no scroll to bottom")
    @MainActor
    func evictionAboveReaderRestoresExactly() {
        let controller = Self.readingController()
        controller.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142),
            to: Self.metrics(content: 4276, minY: 2142)
        )
        for (id, y) in [("r0", 18.0), ("r1", 192), ("r2", 366), ("r3", 540)] {
            controller.recordReadingProbe(rowID: id, minY: y)
        }
        #expect(controller.settleReadingAnchor() == .none)

        // r0 dropped, one activity row appended below: content shrinks 174 - 30 pt, offset kept.
        controller.removeReadingProbe(rowID: "r0")
        for (id, y) in [("r1", 18.0), ("r2", 192), ("r3", 366), ("r4", 540)] {
            controller.recordReadingProbe(rowID: id, minY: y)
        }
        let tail = controller.handleTailChange(
            from: Self.signature(firstItemID: "m-1", lastItemID: "m-150"),
            to: Self.signature(firstItemID: "m-2", lastItemID: "m-151", fingerprint: 2),
            hasVisibleContent: true
        )
        #expect(tail == .none)
        let geometry = controller.handleScrollMetrics(
            from: Self.metrics(content: 4276, minY: 2142),
            to: Self.metrics(content: 4132, minY: 2142)
        )
        #expect(geometry == .none)
        #expect(controller.settleReadingAnchor() == .restoreReadingPosition(visibleMinY: 1968))
        #expect(controller.readingRestore?.visibleMinY == 1968)
        #expect(!controller.isFollowingBottom)
        #expect(controller.shouldShowJumpToLatestPill)
        #expect(!controller.hasPendingScrollTask)
    }

    @Test("Rows above move while following, or during a width change: no reader restore")
    @MainActor
    func probeShiftIgnoredWhenFollowingOrRewrapping() {
        let following = FeedScrollController()
        following.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 3675),
            to: Self.metrics(content: 4276, minY: 3676)
        )
        following.recordReadingProbe(rowID: "r1", minY: 192)
        following.settleReadingAnchor()
        following.recordReadingProbe(rowID: "r1", minY: 18)
        #expect(following.settleReadingAnchor() == .none)
        #expect(following.readingRestore == nil)

        let reader = Self.readingController()
        reader.recordReadingProbe(rowID: "r1", minY: 192)
        reader.settleReadingAnchor()
        let width = reader.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142, width: 785),
            to: Self.metrics(content: 7923, minY: 2142, width: 385)
        )
        #expect(width != .none)
        let sequence = reader.readingRestore?.sequence
        // The rewrap moved the probe too; the width restore already covers the reader.
        reader.recordReadingProbe(rowID: "r1", minY: 340)
        #expect(reader.settleReadingAnchor() == .none)
        #expect(reader.readingRestore?.sequence == sequence)
    }

    /// Rows 1-4 move up 174 pt (row 0 dropped at the cap) with content shrinking to match.
    @MainActor
    static func evict(_ controller: FeedScrollController, width: Double = 785, from content: Double = 4276) {
        controller.removeReadingProbe(rowID: "r0")
        for (id, y) in [("r1", 18.0), ("r2", 192), ("r3", 366), ("r4", 540)] {
            controller.recordReadingProbe(rowID: id, minY: y)
        }
        controller.handleScrollMetrics(
            from: Self.metrics(content: content, minY: 2142, width: width),
            to: Self.metrics(content: content - 144, minY: 2142, width: width)
        )
    }

    @MainActor
    static func seedProbes(_ controller: FeedScrollController) {
        for (id, y) in [("r0", 18.0), ("r1", 192), ("r2", 366), ("r3", 540)] {
            controller.recordReadingProbe(rowID: id, minY: y)
        }
        controller.settleReadingAnchor()
    }

    @Test("A width change that moved no probe never swallows a later eviction restore")
    @MainActor
    func probeSilentWidthChangeKeepsLaterRestores() {
        let controller = Self.readingController()
        Self.seedProbes(controller)
        // Nothing rewraps taller (short rows): no restore, and no probe reports.
        _ = controller.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142, width: 785),
            to: Self.metrics(content: 4276, minY: 2142, width: 700)
        )
        #expect(controller.settleReadingAnchor() == .none)  // the scheduled next-turn settle
        let sequence = controller.readingRestore?.sequence
        Self.evict(controller, width: 700)
        #expect(controller.settleReadingAnchor() == .restoreReadingPosition(visibleMinY: 1968))
        #expect(controller.readingRestore?.sequence != sequence)
    }

    @Test("Probes that settle before the first metrics still anchor the first eviction")
    @MainActor
    func coldStartProbesAnchorFirstEviction() {
        let controller = FeedScrollController()
        Self.seedProbes(controller)
        controller.handleScrollPhaseChange(from: .idle, to: .interacting)
        controller.handleScrollMetrics(
            from: Self.metrics(content: 4276, minY: 3676),
            to: Self.metrics(content: 4276, minY: 2142)
        )
        controller.handleScrollPhaseChange(from: .interacting, to: .idle)
        #expect(!controller.isFollowingBottom)
        Self.evict(controller)
        #expect(controller.settleReadingAnchor() == .restoreReadingPosition(visibleMinY: 1968))
    }

    @Test("Probe moves while the Feed is covered only refresh the baseline")
    @MainActor
    func inactiveFeedProbesNeverRestore() {
        let controller = Self.readingController()
        Self.seedProbes(controller)
        controller.isFeedActive = false
        // The window is resized behind Queue: rows rewrap, geometry is not forwarded.
        for (id, y) in [("r0", 18.0), ("r1", 260), ("r2", 502), ("r3", 744)] {
            controller.recordReadingProbe(rowID: id, minY: y)
        }
        #expect(controller.settleReadingAnchor() == .none)
        #expect(controller.readingRestore == nil)

        controller.isFeedActive = true
        // Next eviction is measured from the refreshed positions: r3 744 -> 502.
        controller.removeReadingProbe(rowID: "r0")
        for (id, y) in [("r1", 18.0), ("r2", 260), ("r3", 502), ("r4", 744)] {
            controller.recordReadingProbe(rowID: id, minY: y)
        }
        controller.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 2142),
            to: Self.metrics(content: 4033, minY: 2142)
        )
        #expect(controller.settleReadingAnchor() == .restoreReadingPosition(visibleMinY: 1900))
    }

    // MARK: - 3. Streaming while reading

    @Test("Streamed chunks below a reader: zero scroll requests, zero restores, zero jumps")
    @MainActor
    func streamingWhileReadingNeverScrolls() {
        let controller = Self.readingController()
        controller.recordReadingProbe(rowID: "r0", minY: 18)
        controller.settleReadingAnchor()
        var content = 4275.0
        var length = 400
        for chunk in 1...40 {
            let tail = controller.handleTailChange(
                from: Self.signature(lastTextLength: length, fingerprint: UInt64(chunk)),
                to: Self.signature(lastTextLength: length + 37, fingerprint: UInt64(chunk + 1)),
                hasVisibleContent: true
            )
            #expect(tail == .none)
            length += 37
            let geometry = controller.handleScrollMetrics(
                from: Self.metrics(content: content, minY: 2142),
                to: Self.metrics(content: content + 18, minY: 2142)
            )
            #expect(geometry == .none)
            content += 18
            // The oldest rows do not move; probes report nothing, a settle finds nothing.
            #expect(controller.settleReadingAnchor() == .none)
        }
        #expect(controller.readingRestore == nil)
        #expect(!controller.hasPendingScrollTask)
        #expect(!controller.isFollowingBottom)
        #expect(controller.shouldShowJumpToLatestPill)
    }

    @Test("A resting finger holds back follow scrolls; they catch up once when it lifts")
    @MainActor
    func trackingDefersFollowScrollUntilIdle() {
        let controller = FeedScrollController()
        controller.handleScrollPhaseChange(from: .idle, to: .tracking)
        let tail = controller.handleTailChange(
            from: Self.signature(lastTextLength: 400),
            to: Self.signature(lastTextLength: 437, fingerprint: 2),
            hasVisibleContent: true
        )
        #expect(tail == .none)
        let geometry = controller.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 3675),
            to: Self.metrics(content: 4293, minY: 3675)
        )
        #expect(geometry == .none)
        #expect(controller.isFollowingBottom)

        #expect(controller.handleScrollPhaseChange(from: .tracking, to: .idle) == .repinToBottom)
        #expect(controller.handleScrollPhaseChange(from: .idle, to: .idle) == .none)

        // The finger turned into an upward drag instead: nothing is caught up.
        let dragged = FeedScrollController()
        dragged.handleScrollPhaseChange(from: .idle, to: .tracking)
        _ = dragged.handleTailChange(
            from: Self.signature(lastTextLength: 400),
            to: Self.signature(lastTextLength: 437, fingerprint: 2),
            hasVisibleContent: true
        )
        dragged.handleScrollPhaseChange(from: .tracking, to: .interacting)
        dragged.handleScrollMetrics(
            from: Self.metrics(content: 4275, minY: 3675),
            to: Self.metrics(content: 4275, minY: 3500)
        )
        #expect(!dragged.isFollowingBottom)
        #expect(dragged.handleScrollPhaseChange(from: .interacting, to: .idle) == .none)
    }

    // MARK: - 4. Send while reading

    @Test("Send while reading: one glide to the bottom; delivered and reconciled updates join it")
    @MainActor
    func sendWhileReadingScrollsOnceWithoutFighting() async {
        let controller = Self.readingController(animated: .milliseconds(200))
        var scrolls: [Bool] = []
        func schedule(_ effect: FeedTailUpdateEffect) {
            guard case .scrollToBottom(let explicit) = effect else { return }
            controller.scheduleScrollToBottom(
                animated: explicit,
                isExplicitUserAction: explicit,
                reduceMotion: false,
                isActive: { true },
                performScroll: { scrolls.append($0) }
            )
        }

        controller.userSubmittedPrompt()
        #expect(controller.isFollowingBottom)
        let sent = controller.handleTailChange(
            from: Self.signature(),
            to: Self.signature(optimisticCount: 1, lastOptimisticID: "o-1", phase: .sending),
            hasVisibleContent: true
        )
        #expect(sent == .scrollToBottom(isExplicitUserAction: true))
        schedule(sent)

        // Delivered flips before the glide has even started: it joins the scroll about to run.
        let delivered = controller.handleTailChange(
            from: Self.signature(optimisticCount: 1, lastOptimisticID: "o-1", phase: .sending),
            to: Self.signature(optimisticCount: 1, lastOptimisticID: "o-1", phase: .delivered),
            hasVisibleContent: true
        )
        #expect(delivered == .scrollToBottom(isExplicitUserAction: false))
        schedule(delivered)
        await Self.waitUntil { !scrolls.isEmpty }
        #expect(scrolls == [true])

        // Mid-glide the server's row replaces the optimistic bubble and the live card appears.
        let reconciled = controller.handleTailChange(
            from: Self.signature(optimisticCount: 1, lastOptimisticID: "o-1", phase: .delivered),
            to: Self.signature(count: 150, firstItemID: "m-2", lastItemID: "u-151", fingerprint: 9),
            hasVisibleContent: true
        )
        #expect(reconciled == .scrollToBottom(isExplicitUserAction: false))
        schedule(reconciled)
        #expect(controller.hasPendingScrollTask)
        #expect(scrolls == [true])

        await Self.waitUntil { !controller.hasPendingScrollTask }
        // One glide, never cut short, then one unanimated catch-up for what arrived during it.
        #expect(scrolls == [true, false])
        #expect(controller.isFollowingBottom)
        #expect(!controller.isProgrammaticScrollInFlight)

        // After the glide, follow scrolls run normally again.
        let streamed = controller.handleTailChange(
            from: Self.signature(count: 150, firstItemID: "m-2", lastItemID: "u-151", fingerprint: 9),
            to: Self.signature(count: 150, firstItemID: "m-2", lastItemID: "a-152", fingerprint: 10),
            hasVisibleContent: true
        )
        schedule(streamed)
        await Self.waitUntil { !controller.hasPendingScrollTask }
        #expect(scrolls == [true, false, false])
    }

    @Test("A reader who drags during the send glide stops it and stays put")
    @MainActor
    func dragDuringSendGlideWins() async {
        let controller = Self.readingController(animated: .milliseconds(400))
        var scrolls: [Bool] = []
        controller.userSubmittedPrompt()
        let sent = controller.handleTailChange(
            from: Self.signature(),
            to: Self.signature(optimisticCount: 1, lastOptimisticID: "o-1", phase: .sending),
            hasVisibleContent: true
        )
        #expect(sent == .scrollToBottom(isExplicitUserAction: true))
        controller.scheduleScrollToBottom(
            animated: true,
            isExplicitUserAction: true,
            reduceMotion: false,
            isActive: { true },
            performScroll: { scrolls.append($0) }
        )
        await Self.waitUntil { !scrolls.isEmpty }
        controller.handleScrollPhaseChange(from: .animating, to: .interacting)
        controller.handleScrollMetrics(
            from: Self.metrics(content: 4400, minY: 3000),
            to: Self.metrics(content: 4400, minY: 2800)
        )
        #expect(!controller.hasPendingScrollTask)
        #expect(!controller.isFollowingBottom)
        // Later updates neither scroll nor restart the glide.
        let later = controller.handleTailChange(
            from: Self.signature(optimisticCount: 1, lastOptimisticID: "o-1", phase: .sending),
            to: Self.signature(optimisticCount: 1, lastOptimisticID: "o-1", phase: .delivered),
            hasVisibleContent: true
        )
        #expect(later == .none)
        try? await Task.sleep(for: .milliseconds(450))
        #expect(scrolls == [true])
    }
}
