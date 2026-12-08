import Foundation
import Testing
@testable import DeskCore

@Suite("FeedScrollFollowState")
struct FeedScrollFollowStateTests {
    private func metrics(
        content: Double,
        visible: Double = 600,
        minY: Double
    ) -> FeedScrollMetrics {
        FeedScrollMetrics(
            contentHeight: content,
            visibleHeight: visible,
            visibleMinY: minY,
            visibleMaxY: minY + visible
        )
    }

    private func signature(
        spaceKey: String = "athena",
        count: Int = 20,
        lastItemID: String = "m-20",
        lastTextLength: Int = 42,
        optimisticCount: Int = 0,
        lastOptimisticID: String = "",
        lastOptimisticPhase: OptimisticSendPhase? = nil,
        isWorking: Bool = false
    ) -> FeedTailSignature {
        FeedTailSignature(
            spaceKey: spaceKey,
            count: count,
            lastItemID: lastItemID,
            lastTextLength: lastTextLength,
            optimisticCount: optimisticCount,
            lastOptimisticID: lastOptimisticID,
            lastOptimisticPhase: lastOptimisticPhase,
            isWorking: isWorking
        )
    }

    @Test("Upward scroll immediately disengages bottom-follow and cancels pending scroll even near bottom")
    func upwardScrollNearBottomDisengagesImmediately() {
        var state = FeedScrollFollowState()
        #expect(state.isFollowingBottom)

        // User starts scrolling up by just 8 pt from the bottom (well inside old 96pt and new 32pt zones).
        let old = metrics(content: 2000, visible: 600, minY: 1400) // distanceFromBottom = 0
        let new = metrics(content: 2000, visible: 600, minY: 1392) // distanceFromBottom = 8

        let effect = state.handleScrollMetrics(from: old, to: new, isUserScrollActive: false)
        #expect(effect == .cancelPendingScroll)
        #expect(!state.isFollowingBottom)
        #expect(!state.pendingScrollToBottom)
    }

    @Test("Continued upward scroll through <= 32pt zone never re-latches bottom-follow")
    func continuedUpwardScrollNeverRelatches() {
        var state = FeedScrollFollowState()

        let steps: [(Double, Double)] = [
            (1400, 1390), // dist 0 -> 10
            (1390, 1375), // dist 10 -> 25
            (1375, 1368), // dist 25 -> 32
            (1368, 1320), // dist 32 -> 80
        ]
        for (oldMinY, newMinY) in steps {
            let effect = state.handleScrollMetrics(
                from: metrics(content: 2000, visible: 600, minY: oldMinY),
                to: metrics(content: 2000, visible: 600, minY: newMinY),
                isUserScrollActive: true
            )
            #expect(effect == .cancelPendingScroll)
            #expect(!state.isFollowingBottom)
        }
    }

    @Test("Incoming voice turn, assistant message, tool update, and isWorking flip NEVER auto-scroll while scrolled up")
    func incomingUpdatesWhileScrolledUpNeverAutoScroll() {
        var state = FeedScrollFollowState()
        // Disengage by scrolling up.
        _ = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1400),
            to: metrics(content: 2000, visible: 600, minY: 1000),
            isUserScrollActive: true
        )
        #expect(!state.isFollowingBottom)
        #expect(!state.hasUnreadBelow)

        // 1. Working state flips on with no new items -> no auto-scroll, no false unread pill.
        let s0 = signature(count: 20, lastItemID: "m-20", isWorking: false)
        let s1 = signature(count: 20, lastItemID: "m-20", isWorking: true)
        #expect(state.handleTailChange(from: s0, to: s1, hasVisibleContent: true, isUserScrollActive: false) == .none)
        #expect(!state.isFollowingBottom)
        #expect(!state.hasUnreadBelow)

        // 2. Incoming voice/user turn arrives -> NEVER auto-scrolls, sets hasUnreadBelow = true.
        let s2 = signature(count: 21, lastItemID: "voice-u-21", lastTextLength: 30, isWorking: true)
        #expect(state.handleTailChange(from: s1, to: s2, hasVisibleContent: true, isUserScrollActive: false) == .none)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)
        #expect(state.shouldShowJumpToLatestPill)

        // 3. Tool activity update appends -> still NEVER auto-scrolls, keeps pill visible.
        let s3 = signature(count: 22, lastItemID: "act-22", lastTextLength: 64, isWorking: true)
        #expect(state.handleTailChange(from: s2, to: s3, hasVisibleContent: true, isUserScrollActive: false) == .none)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)

        // 4. Assistant message streams longer text -> still NEVER auto-scrolls.
        let s4 = signature(count: 23, lastItemID: "m-23", lastTextLength: 180, isWorking: false)
        #expect(state.handleTailChange(from: s3, to: s4, hasVisibleContent: true, isUserScrollActive: false) == .none)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)

        // 5. Window full at 150 items and new message slides in (count stays 150, lastItemID changes).
        let sFull1 = signature(count: 150, lastItemID: "m-150", lastTextLength: 50, isWorking: false)
        let sFull2 = signature(count: 150, lastItemID: "m-151", lastTextLength: 50, isWorking: false)
        var scrolledUpFull = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: false)
        #expect(
            scrolledUpFull.handleTailChange(from: sFull1, to: sFull2, hasVisibleContent: true, isUserScrollActive: false)
                == .none
        )
        #expect(scrolledUpFull.hasUnreadBelow)
        #expect(!scrolledUpFull.isFollowingBottom)
    }

    @Test("Content growth or shrinkage alone while scrolled up never silently re-latches bottom-follow")
    func contentShrinkOrGrowthDoesNotRelatch() {
        var state = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)

        // Live status card disappears, shrinking content height so distanceFromBottom drops from 70 -> 14 without user scrolling down.
        let beforeShrink = metrics(content: 2070, visible: 600, minY: 1400) // dist = 70
        let afterShrink = metrics(content: 2014, visible: 600, minY: 1400)  // dist = 14
        let effect = state.handleScrollMetrics(from: beforeShrink, to: afterShrink, isUserScrollActive: false)
        #expect(effect == .none)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)

        // Composer / viewport grows taller by 100pt (keyboard dismissed), dropping dist 120 -> 20 without scrolling.
        let beforeResize = metrics(content: 2000, visible: 500, minY: 1380) // maxY = 1880, dist = 120
        let afterResize = metrics(content: 2000, visible: 600, minY: 1380)  // maxY = 1980, dist = 20
        _ = state.handleScrollMetrics(from: beforeResize, to: afterResize, isUserScrollActive: false)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)
    }

    @Test("Actively scrolling downward to within 32pt of bottom re-latches bottom-follow and clears unread pill")
    func activeDownwardScrollWithin32Relatches() {
        var state = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)

        // Scrolling down but still 50pt away -> stays disengaged.
        _ = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1200), // dist = 200
            to: metrics(content: 2000, visible: 600, minY: 1350),   // dist = 50
            isUserScrollActive: true
        )
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)

        // Scrolling down into <= 32pt zone -> re-latches cleanly.
        let effect = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1350), // dist = 50
            to: metrics(content: 2000, visible: 600, minY: 1372),   // dist = 28
            isUserScrollActive: true
        )
        #expect(effect == .none)
        #expect(state.isFollowingBottom)
        #expect(!state.hasUnreadBelow)
        #expect(!state.shouldShowJumpToLatestPill)
    }

    @Test("Explicit Jump to latest and composer Submit re-engage bottom-follow cleanly")
    func explicitJumpAndUserSendReengage() {
        // 1. Jump to latest button
        var state = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)
        state.jumpToLatest()
        #expect(state.isFollowingBottom)
        #expect(!state.hasUnreadBelow)
        #expect(!state.shouldShowJumpToLatestPill)

        // 2. Composer Send while scrolled up
        var sendState = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)
        sendState.userSubmittedPrompt()
        #expect(sendState.isFollowingBottom)
        #expect(!sendState.hasUnreadBelow)
        #expect(sendState.pendingScrollToBottom)

        let before = signature(count: 20, optimisticCount: 0)
        let after = signature(count: 20, optimisticCount: 1, lastOptimisticID: "opt-1", lastOptimisticPhase: .sending)
        let effect = sendState.handleTailChange(from: before, to: after, hasVisibleContent: true, isUserScrollActive: false)
        #expect(effect == .scrollToBottom(isExplicitUserAction: true))
        #expect(!sendState.pendingScrollToBottom)
        #expect(sendState.isFollowingBottom)

        // 3. Optimistic Steer added while scrolled up also scrolls as explicit user submission
        var steerState = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)
        let steerEffect = steerState.handleTailChange(from: before, to: after, hasVisibleContent: true, isUserScrollActive: false)
        #expect(steerEffect == .scrollToBottom(isExplicitUserAction: true))
        #expect(steerState.isFollowingBottom)
        #expect(!steerState.hasUnreadBelow)
    }

    @Test("Bottom rubber-band bounce, status card removal at bottom, and composer resize do not falsely disengage")
    func benignBottomEventsPreserveFollow() {
        var state = FeedScrollFollowState()

        // 1. Overscroll down past bottom, then bounce back to bottom (dist -30 -> 0).
        _ = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1400),
            to: metrics(content: 2000, visible: 600, minY: 1430),
            isUserScrollActive: true
        )
        let bounceBack = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1430),
            to: metrics(content: 2000, visible: 600, minY: 1400),
            isUserScrollActive: false
        )
        #expect(bounceBack == .none)
        #expect(state.isFollowingBottom)

        // 2. Live status card disappears at bottom (contentHeight 2060 -> 2000, visibleMaxY 2060 -> 2000).
        let shrink = state.handleScrollMetrics(
            from: metrics(content: 2060, visible: 600, minY: 1460),
            to: metrics(content: 2000, visible: 600, minY: 1400),
            isUserScrollActive: false
        )
        #expect(shrink == .none)
        #expect(state.isFollowingBottom)

        // 3. Composer grows taller / keyboard appears (visibleHeight 600 -> 500).
        let resize = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1400),
            to: metrics(content: 2000, visible: 500, minY: 1400),
            isUserScrollActive: false
        )
        #expect(resize == .none)
        #expect(state.isFollowingBottom)

        // 4. Incoming message while following bottom and user is idle triggers auto-scroll.
        let s0 = signature(count: 20, lastItemID: "m-20")
        let s1 = signature(count: 21, lastItemID: "m-21")
        #expect(
            state.handleTailChange(from: s0, to: s1, hasVisibleContent: true, isUserScrollActive: false)
                == .scrollToBottom(isExplicitUserAction: false)
        )

        // 5. Incoming message while user's fingers are actively scrolling does not hijack gesture.
        let s2 = signature(count: 22, lastItemID: "m-22")
        #expect(
            state.handleTailChange(from: s1, to: s2, hasVisibleContent: true, isUserScrollActive: true)
                == .none
        )
    }

    @Test("Context change resets cleanly and non-scrollable content clears unread state")
    func resetAndNonScrollableContent() {
        var state = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true, pendingScrollToBottom: true)
        state.resetForContextChange()
        #expect(state.isFollowingBottom)
        #expect(!state.hasUnreadBelow)
        #expect(!state.pendingScrollToBottom)

        var shortState = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)
        let effect = shortState.handleScrollMetrics(
            from: metrics(content: 1000, visible: 600, minY: 200),
            to: metrics(content: 400, visible: 600, minY: 0),
            isUserScrollActive: false
        )
        #expect(effect == .none)
        #expect(shortState.isFollowingBottom)
        #expect(!shortState.hasUnreadBelow)
    }
}
