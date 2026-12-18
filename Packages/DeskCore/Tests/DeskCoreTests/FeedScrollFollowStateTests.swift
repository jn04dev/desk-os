import Foundation
import Testing
@testable import DeskCore

@Suite("FeedScrollFollowState")
struct FeedScrollFollowStateTests {
    private func metrics(
        content: Double,
        visible: Double = 600,
        minY: Double,
        insetBottom: Double = 0
    ) -> FeedScrollMetrics {
        FeedScrollMetrics(
            contentHeight: content,
            visibleHeight: visible,
            visibleMinY: minY,
            visibleMaxY: minY + visible,
            contentInsetBottom: insetBottom
        )
    }

    private func signature(
        spaceKey: String = "athena",
        count: Int = 20,
        firstItemID: String = "m-1",
        lastItemID: String = "m-20",
        lastTextLength: Int = 42,
        contentFingerprint: UInt64 = 100,
        optimisticCount: Int = 0,
        lastOptimisticID: String = "",
        lastOptimisticPhase: OptimisticSendPhase? = nil,
        isWorking: Bool = false
    ) -> FeedTailSignature {
        FeedTailSignature(
            spaceKey: spaceKey,
            count: count,
            firstItemID: firstItemID,
            lastItemID: lastItemID,
            lastTextLength: lastTextLength,
            contentFingerprint: contentFingerprint,
            optimisticCount: optimisticCount,
            lastOptimisticID: lastOptimisticID,
            lastOptimisticPhase: lastOptimisticPhase,
            isWorking: isWorking
        )
    }

    private func feedItem(id: String, text: String, role: FeedRole = .assistant) -> FeedItem {
        FeedItem(id: id, paneId: "w1:p1", role: role, text: text, at: "2026-12-10T10:00:00Z", local: false)
    }

    @Test("Active user upward scroll immediately disengages bottom-follow and clears programmatic scroll")
    func activeUserUpwardScrollNearBottomDisengagesImmediately() {
        var state = FeedScrollFollowState()
        state.beginProgrammaticScroll()
        #expect(state.isFollowingBottom)
        #expect(state.isProgrammaticScrollInFlight)

        // User starts touching/dragging: phase transitions to `.interacting`.
        let phaseEffect = state.handleScrollPhaseChange(from: .animating, to: .interacting)
        #expect(phaseEffect == .cancelPendingScroll)
        #expect(state.isUserScrollActive)
        #expect(!state.isProgrammaticScrollInFlight)

        // User scrolls up by just 8 pt from the bottom (well inside 32pt re-latch zone).
        let old = metrics(content: 2000, visible: 600, minY: 1400) // distanceFromBottom = 0
        let new = metrics(content: 2000, visible: 600, minY: 1392) // distanceFromBottom = 8

        let effect = state.handleScrollMetrics(from: old, to: new)
        #expect(effect == .cancelPendingScroll)
        #expect(!state.isFollowingBottom)
        #expect(!state.pendingScrollToBottom)
        #expect(!state.isProgrammaticScrollInFlight)
    }

    @Test("Programmatic scroll bounce (guarded) and .animating phase NEVER disengage")
    func nonUserAndProgrammaticScrollNeverDisengage() {
        var state = FeedScrollFollowState()
        #expect(state.isFollowingBottom)

        // 1. Non-animated programmatic scroll settling upward by 12pt (guarded by beginProgrammaticScroll).
        state.beginProgrammaticScroll()
        let guardedProgrammaticShift = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1400),
            to: metrics(content: 2000, visible: 600, minY: 1388),
            isUserScrollActive: false
        )
        #expect(guardedProgrammaticShift == .none)
        #expect(state.isFollowingBottom)

        // 2. Programmatic scroll in `.animating` phase with temporary upward bounce.
        _ = state.handleScrollPhaseChange(from: .idle, to: .animating)
        #expect(!state.isUserScrollActive)
        let animatingBounce = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1400),
            to: metrics(content: 2000, visible: 600, minY: 1320),
            isUserScrollActive: true // even if a stale flag were passed, `.animating` blocks disengagement
        )
        #expect(animatingBounce == .none)
        #expect(state.isFollowingBottom)

        // 3. Deceleration following `.animating` (not user-initiated) while programmatic scroll is in flight never disengages.
        _ = state.handleScrollPhaseChange(from: .animating, to: .decelerating)
        #expect(!state.isUserScrollActive)
        let postAnimDecel = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1350),
            to: metrics(content: 2000, visible: 600, minY: 1340)
        )
        #expect(postAnimDecel == .none)
        #expect(state.isFollowingBottom)

        // 4. Phase returns to `.idle` -> clears programmatic scroll cleanly.
        _ = state.handleScrollPhaseChange(from: .decelerating, to: .idle)
        #expect(!state.isProgrammaticScrollInFlight)
        #expect(state.isFollowingBottom)
    }

    @Test("macOS keyboard Page Up (.animating without programmatic guard) and idle wheel/scrollbar scrolls disengage cleanly")
    func macNonGestureKeyboardAndWheelScrollsDisengageCleanly() {
        // 1. Discrete mouse wheel / scrollbar click in `.idle` with zero layout shift disengages immediately.
        var wheelState = FeedScrollFollowState()
        let wheelEffect = wheelState.handleScrollMetrics(
            from: metrics(content: 2400, visible: 600, minY: 1800),
            to: metrics(content: 2400, visible: 600, minY: 1680),
            isUserScrollActive: false
        )
        #expect(wheelEffect == .cancelPendingScroll)
        #expect(!wheelState.isFollowingBottom)

        // Subsequent content growth while disengaged does NOT repin back to bottom.
        let growthAfterWheel = wheelState.handleScrollMetrics(
            from: metrics(content: 2400, visible: 600, minY: 1680),
            to: metrics(content: 2560, visible: 600, minY: 1680),
            isUserScrollActive: false
        )
        #expect(growthAfterWheel == .none)
        #expect(!wheelState.isFollowingBottom)

        // 2. Keyboard Page Up firing `.animating` WITHOUT `beginProgrammaticScroll()` also disengages.
        var keyState = FeedScrollFollowState()
        _ = keyState.handleScrollPhaseChange(from: .idle, to: .animating)
        #expect(!keyState.isProgrammaticScrollInFlight)
        let pageUpEffect = keyState.handleScrollMetrics(
            from: metrics(content: 2400, visible: 600, minY: 1800),
            to: metrics(content: 2400, visible: 600, minY: 1260),
            isUserScrollActive: false
        )
        #expect(pageUpEffect == .cancelPendingScroll)
        #expect(!keyState.isFollowingBottom)

        // Discrete Page Down / scrollbar drag back within 32pt re-latches cleanly.
        let pageDownEffect = keyState.handleScrollMetrics(
            from: metrics(content: 2400, visible: 600, minY: 1260),
            to: metrics(content: 2400, visible: 600, minY: 1785), // dist = 15 <= 32
            isUserScrollActive: false
        )
        #expect(pageDownEffect == .none)
        #expect(keyState.isFollowingBottom)
    }

    @Test("150-item top eviction, status-card resize, and contentInsetBottom shift never falsely disengage and request repin when bottom drifts")
    func layoutEvictionAndInsetShiftsPreserveFollowAndRepin() {
        var state = FeedScrollFollowState()
        #expect(state.isFollowingBottom)

        // 1. 150-item top eviction shrinks contentHeight and shifts visibleMinY upward while idle.
        let eviction = state.handleScrollMetrics(
            from: metrics(content: 4200, visible: 600, minY: 3600), // dist = 0
            to: metrics(content: 4050, visible: 600, minY: 3440),   // minY moved up 160pt, dist = 10
            isUserScrollActive: false
        )
        #expect(eviction == .none)
        #expect(state.isFollowingBottom)

        // 2. Status card appears / message expands while following and idle -> bottom drifts -> requests `.repinToBottom`.
        let growth = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1400), // dist = 0
            to: metrics(content: 2140, visible: 600, minY: 1400),   // dist = 140
            isUserScrollActive: false
        )
        #expect(growth == .repinToBottom)
        #expect(state.isFollowingBottom)

        // 3. Same content growth while a programmatic scroll is already in flight -> no duplicate `.repinToBottom`.
        state.beginProgrammaticScroll()
        let growthWhileProgrammatic = state.handleScrollMetrics(
            from: metrics(content: 2140, visible: 600, minY: 1400),
            to: metrics(content: 2220, visible: 600, minY: 1400),
            isUserScrollActive: false
        )
        #expect(growthWhileProgrammatic == .none)
        #expect(state.isFollowingBottom)
        state.endProgrammaticScroll()

        // 4. Content grows AND SwiftUI's defaultScrollAnchor(.bottom) already pinned it -> `.none`.
        let growthAlreadyPinned = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1400),
            to: metrics(content: 2140, visible: 600, minY: 1540), // dist = 0
            isUserScrollActive: false
        )
        #expect(growthAlreadyPinned == .none)
        #expect(state.isFollowingBottom)

        // 5. Bottom contentInset increases (e.g. safe area / composer inset grows 0 -> 34pt) -> requests `.repinToBottom`.
        let insetGrowth = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1400, insetBottom: 0),  // dist = 0
            to: metrics(content: 2000, visible: 600, minY: 1400, insetBottom: 34),   // dist = 34
            isUserScrollActive: false
        )
        #expect(insetGrowth == .repinToBottom)
        #expect(state.isFollowingBottom)

        // 6. Viewport shrinks (keyboard / taller composer) while following -> requests `.repinToBottom` and preserves follow.
        let viewportShrink = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1400),
            to: metrics(content: 2000, visible: 500, minY: 1400), // dist = 100
            isUserScrollActive: false
        )
        #expect(viewportShrink == .repinToBottom)
        #expect(state.isFollowingBottom)
    }

    @Test("FeedScrollMetrics accurately incorporates contentInsetBottom in distanceFromBottom and re-latch math")
    func contentInsetBottomMath() {
        // At bottom with 40pt bottom inset: visibleMaxY == contentHeight + contentInsetBottom == 2040.
        let atBottom = metrics(content: 2000, visible: 600, minY: 1440, insetBottom: 40)
        #expect(atBottom.distanceFromBottom == 0)
        #expect(atBottom.totalScrollableHeight == 2040)

        // User scrolls up 20pt from bottom -> distanceFromBottom == 20 (NOT -20!).
        let scrolledUp = metrics(content: 2000, visible: 600, minY: 1420, insetBottom: 40)
        #expect(scrolledUp.distanceFromBottom == 20)

        var state = FeedScrollFollowState()
        _ = state.handleScrollPhaseChange(from: .idle, to: .interacting)
        let effect = state.handleScrollMetrics(from: atBottom, to: scrolledUp)
        #expect(effect == .cancelPendingScroll)
        #expect(!state.isFollowingBottom)

        // User scrolls back down within 32pt of bottom with inset -> re-latches cleanly.
        let scrolledDown = metrics(content: 2000, visible: 600, minY: 1428, insetBottom: 40) // dist = 12
        _ = state.handleScrollMetrics(from: scrolledUp, to: scrolledDown)
        #expect(state.isFollowingBottom)
    }

    @Test("handleBecameActive re-pins without animation when following, and never yanks when scrolled up")
    func handleBecameActiveBehavior() {
        // Following bottom -> clears stale phase/programmatic state and requests non-animated re-pin.
        var following = FeedScrollFollowState(
            isFollowingBottom: true,
            hasUnreadBelow: true,
            pendingScrollToBottom: true,
            scrollPhase: .animating,
            isProgrammaticScrollInFlight: true
        )
        let wakeEffect = following.handleBecameActive()
        #expect(wakeEffect == .repinToBottomWithoutAnimation)
        #expect(following.isFollowingBottom)
        #expect(!following.hasUnreadBelow)
        #expect(!following.pendingScrollToBottom)
        #expect(following.scrollPhase == .idle)
        #expect(!following.isProgrammaticScrollInFlight)

        // Scrolled up reading history -> stays disengaged, preserves unread pill, returns `.none`.
        var readingHistory = FeedScrollFollowState(
            isFollowingBottom: false,
            hasUnreadBelow: true,
            pendingScrollToBottom: false,
            scrollPhase: .decelerating,
            isProgrammaticScrollInFlight: false
        )
        let readingEffect = readingHistory.handleBecameActive()
        #expect(readingEffect == .none)
        #expect(!readingHistory.isFollowingBottom)
        #expect(readingHistory.hasUnreadBelow)
        #expect(readingHistory.scrollPhase == .idle)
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

    @Test("FeedTailSignature detects mid-turn insertions, edits, and top evictions at the 150-item cap")
    func tailSignatureDetectsMidTurnInsertionsAndCapEvictions() {
        let baseItems = (1...150).map { feedItem(id: "m-\($0)", text: "Message \($0)") }
        let sig1 = FeedTailSignature.make(spaceKey: "desk", items: baseItems, optimisticSends: [], isWorking: true)

        // 1. Mid-turn insertion while staying at 150 items: item 1 evicted, new item inserted before m-150.
        //    Notice count (150), lastItemID ("m-150"), and lastTextLength all remain IDENTICAL!
        var midTurnItems = Array(baseItems.dropFirst())
        midTurnItems.insert(feedItem(id: "act-mid-1", text: "Tool call finished", role: .activity), at: 148)
        let sig2 = FeedTailSignature.make(spaceKey: "desk", items: midTurnItems, optimisticSends: [], isWorking: true)

        #expect(sig1.count == 150 && sig2.count == 150)
        #expect(sig1.lastItemID == sig2.lastItemID)
        #expect(sig1.lastTextLength == sig2.lastTextLength)
        #expect(sig1.firstItemID != sig2.firstItemID)
        #expect(sig1.contentFingerprint != sig2.contentFingerprint)
        #expect(sig1 != sig2)
        #expect(!sig2.isOnlyStatusOrPhaseChange(from: sig1))

        // While scrolled up, this mid-turn insertion must raise `hasUnreadBelow`.
        var scrolledUp = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: false)
        let effect = scrolledUp.handleTailChange(from: sig1, to: sig2, hasVisibleContent: true, isUserScrollActive: false)
        #expect(effect == .none)
        #expect(scrolledUp.hasUnreadBelow)

        // 2. Same-length in-place edit of last message text ("Message 150" -> "Message 999").
        var editedItems = baseItems
        editedItems[149] = feedItem(id: "m-150", text: "Message 999")
        let sigEdited = FeedTailSignature.make(spaceKey: "desk", items: editedItems, optimisticSends: [], isWorking: true)
        #expect(sigEdited.lastTextLength == sig1.lastTextLength)
        #expect(sigEdited.contentFingerprint != sig1.contentFingerprint)
        #expect(!sigEdited.isOnlyStatusOrPhaseChange(from: sig1))

        // 3. Working-only flip with identical items is still recognized as status-only.
        let sigIdle = FeedTailSignature.make(spaceKey: "desk", items: baseItems, optimisticSends: [], isWorking: false)
        #expect(sigIdle.isOnlyStatusOrPhaseChange(from: sig1))
    }

    @Test("Incoming voice turn, assistant message, tool update, and isWorking flip NEVER auto-scroll while scrolled up")
    func incomingUpdatesWhileScrolledUpNeverAutoScroll() {
        var state = FeedScrollFollowState()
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
        let s2 = signature(count: 21, lastItemID: "voice-u-21", lastTextLength: 30, contentFingerprint: 102, isWorking: true)
        #expect(state.handleTailChange(from: s1, to: s2, hasVisibleContent: true, isUserScrollActive: false) == .none)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)
        #expect(state.shouldShowJumpToLatestPill)

        // 3. Tool activity update appends -> still NEVER auto-scrolls, keeps pill visible.
        let s3 = signature(count: 22, lastItemID: "act-22", lastTextLength: 64, contentFingerprint: 103, isWorking: true)
        #expect(state.handleTailChange(from: s2, to: s3, hasVisibleContent: true, isUserScrollActive: false) == .none)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)

        // 4. Assistant message streams longer text -> still NEVER auto-scrolls.
        let s4 = signature(count: 23, lastItemID: "m-23", lastTextLength: 180, contentFingerprint: 104, isWorking: false)
        #expect(state.handleTailChange(from: s3, to: s4, hasVisibleContent: true, isUserScrollActive: false) == .none)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)

        // 5. Window full at 150 items and new message slides in (count stays 150, lastItemID changes).
        let sFull1 = signature(count: 150, firstItemID: "m-1", lastItemID: "m-150", lastTextLength: 50, contentFingerprint: 201, isWorking: false)
        let sFull2 = signature(count: 150, firstItemID: "m-2", lastItemID: "m-151", lastTextLength: 50, contentFingerprint: 202, isWorking: false)
        var scrolledUpFull = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: false)
        #expect(
            scrolledUpFull.handleTailChange(from: sFull1, to: sFull2, hasVisibleContent: true, isUserScrollActive: false)
                == .none
        )
        #expect(scrolledUpFull.hasUnreadBelow)
        #expect(!scrolledUpFull.isFollowingBottom)
    }

    @Test("Jump to latest stays available for an idle reader with or without unread content")
    func jumpPillShowsForIdleScrollUp() {
        let quiet = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: false)
        #expect(quiet.shouldShowJumpToLatestPill)

        let unread = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)
        #expect(unread.shouldShowJumpToLatestPill)
    }

    @Test("Content growth or shrinkage alone while scrolled up never silently re-latches bottom-follow")
    func contentShrinkOrGrowthDoesNotRelatch() {
        var state = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)

        let beforeShrink = metrics(content: 2070, visible: 600, minY: 1400) // dist = 70
        let afterShrink = metrics(content: 2014, visible: 600, minY: 1400)  // dist = 14
        let effect = state.handleScrollMetrics(from: beforeShrink, to: afterShrink, isUserScrollActive: false)
        #expect(effect == .none)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)

        let beforeResize = metrics(content: 2000, visible: 500, minY: 1380) // maxY = 1880, dist = 120
        let afterResize = metrics(content: 2000, visible: 600, minY: 1380)  // maxY = 1980, dist = 20
        _ = state.handleScrollMetrics(from: beforeResize, to: afterResize, isUserScrollActive: false)
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)
    }

    @Test("Actively scrolling downward to within 32pt of bottom re-latches bottom-follow and clears unread pill")
    func activeDownwardScrollWithin32Relatches() {
        var state = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)

        _ = state.handleScrollMetrics(
            from: metrics(content: 2000, visible: 600, minY: 1200), // dist = 200
            to: metrics(content: 2000, visible: 600, minY: 1350),   // dist = 50
            isUserScrollActive: true
        )
        #expect(!state.isFollowingBottom)
        #expect(state.hasUnreadBelow)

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
        var state = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)
        state.jumpToLatest()
        #expect(state.isFollowingBottom)
        #expect(!state.hasUnreadBelow)
        #expect(!state.shouldShowJumpToLatestPill)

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

        var steerState = FeedScrollFollowState(isFollowingBottom: false, hasUnreadBelow: true)
        let steerEffect = steerState.handleTailChange(from: before, to: after, hasVisibleContent: true, isUserScrollActive: false)
        #expect(steerEffect == .scrollToBottom(isExplicitUserAction: true))
        #expect(steerState.isFollowingBottom)
        #expect(!steerState.hasUnreadBelow)
    }

    @Test("Bottom rubber-band bounce and status card removal at bottom preserve follow")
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

        // 3. Incoming message while following bottom and user is idle triggers auto-scroll.
        let s0 = signature(count: 20, lastItemID: "m-20", contentFingerprint: 1)
        let s1 = signature(count: 21, lastItemID: "m-21", contentFingerprint: 2)
        #expect(
            state.handleTailChange(from: s0, to: s1, hasVisibleContent: true, isUserScrollActive: false)
                == .scrollToBottom(isExplicitUserAction: false)
        )

        // 4. Incoming message while user's fingers are actively scrolling does not hijack gesture.
        let s2 = signature(count: 22, lastItemID: "m-22", contentFingerprint: 3)
        #expect(
            state.handleTailChange(from: s1, to: s2, hasVisibleContent: true, isUserScrollActive: true)
                == .none
        )
    }

    @Test("Context change resets cleanly and non-scrollable content clears unread state")
    func resetAndNonScrollableContent() {
        var state = FeedScrollFollowState(
            isFollowingBottom: false,
            hasUnreadBelow: true,
            pendingScrollToBottom: true,
            scrollPhase: .interacting,
            isProgrammaticScrollInFlight: true
        )
        state.resetForContextChange()
        #expect(state.isFollowingBottom)
        #expect(!state.hasUnreadBelow)
        #expect(!state.pendingScrollToBottom)
        #expect(state.scrollPhase == .idle)
        #expect(!state.isProgrammaticScrollInFlight)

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
