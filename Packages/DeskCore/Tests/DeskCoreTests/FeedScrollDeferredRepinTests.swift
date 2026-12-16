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

    @Test("Blocks published after the tail scroll ran: the controller repins at once")
    @MainActor
    func growthAfterUnanimatedScrollRepinsImmediately() async throws {
        let controller = FeedScrollController(nonAnimatedSettleDuration: .milliseconds(45))
        var scrolls: [Bool] = []
        controller.scheduleScrollToBottom(
            animated: false,
            isExplicitUserAction: false,
            reduceMotion: false,
            isActive: { true },
            performScroll: { scrolls.append($0) }
        )
        try await Task.sleep(for: .milliseconds(10))
        #expect(scrolls == [false])
        #expect(controller.isProgrammaticScrollInFlight)

        // The live row's parse publishes: the reply grows 60 pt below the pinned bottom.
        let effect = controller.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1400)
        )
        #expect(effect == .repinToBottom)
        #expect(controller.isFollowingBottom)
        try await Task.sleep(for: .milliseconds(80))
        #expect(scrolls == [false])
    }

    @Test("Growth before the pending scroll runs needs no extra scroll")
    @MainActor
    func growthBeforePendingScrollIsCoveredByIt() async throws {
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
        try await Task.sleep(for: .milliseconds(100))
        #expect(scrolls == [false])
        #expect(!controller.isProgrammaticScrollInFlight)
    }

    @Test("Growth during an animated scroll is caught up without cutting the animation short")
    @MainActor
    func growthDuringAnimatedScrollCatchesUpAfterSettle() async throws {
        let controller = FeedScrollController(
            nonAnimatedSettleDuration: .milliseconds(45),
            animatedSettleDuration: .milliseconds(60)
        )
        var scrolls: [Bool] = []
        controller.scheduleScrollToBottom(
            animated: true,
            isExplicitUserAction: true,
            reduceMotion: false,
            isActive: { true },
            performScroll: { scrolls.append($0) }
        )
        try await Task.sleep(for: .milliseconds(10))
        #expect(scrolls == [true])
        let effect = controller.handleScrollMetrics(
            from: Self.metrics(content: 2000, minY: 1400),
            to: Self.metrics(content: 2060, minY: 1400)
        )
        #expect(effect == .none)
        try await Task.sleep(for: .milliseconds(200))
        #expect(scrolls == [true, false])
        #expect(!controller.isProgrammaticScrollInFlight)
        #expect(!controller.hasPendingScrollTask)
    }
}
