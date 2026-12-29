import Foundation
import Testing
@testable import DeskCore

/// Scroll-follow with the streaming reply's blocks published off the main actor (JND-113).
///
/// A tail update schedules a programmatic scroll to the bottom; the live row's new blocks (and so
/// the content growth) can land a moment later, inside that scroll's guard window, where growth
/// used to be ignored. The feed must still end pinned to the bottom.
@Suite("Feed scroll-follow: growth during a programmatic scroll (deferred repin)")
struct FeedScrollDeferredRepinTests {
    static func metrics(content: Double, minY: Double, visible: Double = 600) -> FeedScrollMetrics {
        FeedScrollMetrics(contentHeight: content, visibleHeight: visible, visibleMinY: minY, visibleMaxY: minY + visible)
    }

    @Test("Growth past the bottom while a programmatic scroll is in flight is remembered, not dropped")
    func stateRemembersGrowthDuringProgrammaticScroll() {
        var state = FeedScrollFollowState()
        state.beginProgrammaticScroll()
        let effect = state.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1400),
            isUserScrollActive: false
        )
        #expect(effect == .none)
        #expect(state.hasDeferredRepin)
        let first = state.takeDeferredRepin()
        let second = state.takeDeferredRepin()
        #expect(first)
        #expect(!second)
        #expect(!state.hasDeferredRepin)

        // Growth that is already pinned (distance 0) needs nothing.
        _ = state.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1460),
            isUserScrollActive: false
        )
        #expect(!state.hasDeferredRepin)
    }

    @Test("A user scroll or a scrolled-up reader never gets a deferred repin")
    func userIntentClearsDeferredRepin() {
        var state = FeedScrollFollowState()
        state.beginProgrammaticScroll()
        _ = state.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1400),
            isUserScrollActive: false
        )
        #expect(state.hasDeferredRepin)
        _ = state.handleScrollPhaseChange(from: .idle, to: .interacting)
        #expect(!state.hasDeferredRepin)

        var scrolledUp = FeedScrollFollowState(isFollowingBottom: false)
        scrolledUp.beginProgrammaticScroll()
        _ = scrolledUp.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1000),
            to: Self.metrics(content: 2060, minY: 1000),
            isUserScrollActive: false
        )
        #expect(!scrolledUp.hasDeferredRepin)

        var reset = FeedScrollFollowState()
        reset.beginProgrammaticScroll()
        _ = reset.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1400),
            isUserScrollActive: false
        )
        reset.resetForContextChange()
        #expect(!reset.hasDeferredRepin)
    }

    /// Polls `condition` (main actor) every 5 ms until it holds or `attempts` run out. The budget is
    /// counted in attempts, not wall-clock time: a stall of the whole test process costs one attempt,
    /// so the wait cannot give up while the scroll task it waits for is still queued behind it.
    @MainActor
    static func waitUntil(attempts: Int = 1_000, _ condition: () -> Bool) async {
        var remaining = attempts
        while !condition(), remaining > 0 {
            remaining -= 1
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("Blocks published after the tail scroll ran: the controller repins at once")
    @MainActor
    func growthAfterUnanimatedScrollRepinsImmediately() async {
        let controller = FeedScrollController(nonAnimatedSettleDuration: .milliseconds(300))
        var scrolls: [Bool] = []
        controller.scheduleScrollToBottom(
            animated: false,
            isExplicitUserAction: false,
            reduceMotion: false,
            isActive: { true },
            performScroll: { scrolls.append($0) }
        )
        await Self.waitUntil { !scrolls.isEmpty }
        #expect(scrolls == [false])

        // The live row's parse publishes: the reply grows 60 pt below the pinned bottom.
        let effect = controller.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1400)
        )
        #expect(effect == .repinToBottom)
        #expect(controller.isFollowingBottom)
        await Self.waitUntil { !controller.hasPendingScrollTask }
        // The view performs the repin; the controller adds no scroll of its own.
        #expect(scrolls == [false])
    }

    @Test("Growth before the pending scroll runs needs no extra scroll")
    @MainActor
    func growthBeforePendingScrollIsCoveredByIt() async {
        let controller = FeedScrollController(nonAnimatedSettleDuration: .milliseconds(45))
        var scrolls: [Bool] = []
        controller.scheduleScrollToBottom(
            animated: false,
            isExplicitUserAction: false,
            reduceMotion: false,
            isActive: { true },
            performScroll: { scrolls.append($0) }
        )
        // Same run-loop turn, before the scheduled scroll has run.
        let effect = controller.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1400)
        )
        #expect(effect == .none)
        await Self.waitUntil { !controller.hasPendingScrollTask }
        #expect(scrolls == [false])
        #expect(!controller.isProgrammaticScrollInFlight)
    }

    @Test("Growth during an animated scroll is caught up without cutting the animation short")
    @MainActor
    func growthDuringAnimatedScrollCatchesUpAfterSettle() async {
        let controller = FeedScrollController(
            nonAnimatedSettleDuration: .milliseconds(45),
            animatedSettleDuration: .milliseconds(400)
        )
        var scrolls: [Bool] = []
        controller.scheduleScrollToBottom(
            animated: true,
            isExplicitUserAction: true,
            reduceMotion: false,
            isActive: { true },
            performScroll: { scrolls.append($0) }
        )
        await Self.waitUntil { !scrolls.isEmpty }
        #expect(scrolls == [true])
        let effect = controller.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1400)
        )
        #expect(effect == .none)
        await Self.waitUntil { !controller.hasPendingScrollTask }
        #expect(scrolls == [true, false])
        #expect(!controller.isProgrammaticScrollInFlight)
    }

    @Test("The catch-up after an animated scroll is itself a guarded programmatic scroll")
    @MainActor
    func catchUpScrollIsGuarded() async {
        let controller = FeedScrollController(
            nonAnimatedSettleDuration: .milliseconds(45),
            animatedSettleDuration: .milliseconds(400)
        )
        var scrolls: [Bool] = []
        var catchUpWasGuarded: Bool?
        controller.scheduleScrollToBottom(
            animated: true,
            isExplicitUserAction: true,
            reduceMotion: false,
            isActive: { true },
            performScroll: { animated in
                scrolls.append(animated)
                if !animated {
                    catchUpWasGuarded = controller.stateMarksProgrammaticScroll
                }
            }
        )
        await Self.waitUntil { !scrolls.isEmpty }
        _ = controller.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1400)
        )
        // An `.idle` callback after the guard window clears the follow state's flag.
        controller.lapseProgrammaticGuardForTesting()
        #expect(!controller.stateMarksProgrammaticScroll)
        await Self.waitUntil { !controller.hasPendingScrollTask }
        #expect(scrolls == [true, false])
        #expect(catchUpWasGuarded == true)
        #expect(!controller.isProgrammaticScrollInFlight)
    }
}
