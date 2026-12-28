import Foundation
import Testing
@testable import DeskCore

/// When the scroll view itself keeps the bottom in place (JND-187): always for a follower, never against a reader,
/// a sent message on its way in, or a hand on the Feed.
@MainActor
@Suite("Feed scroll-follow: holding the bottom when the content changes size")
struct FeedScrollBottomHoldTests {
    private func signature(sends: Int = 0) -> FeedTailSignature {
        FeedTailSignature(
            spaceKey: "space", count: 1, lastItemID: "m1", lastTextLength: 1, optimisticCount: sends,
            lastOptimisticID: sends > 0 ? "send" : "", lastOptimisticPhase: sends > 0 ? .sending : nil, isWorking: false
        )
    }

    private func scheduleScroll(_ controller: FeedScrollController, explicit: Bool, reduceMotion: Bool = false) {
        controller.scheduleScrollToBottom(
            animated: explicit, isExplicitUserAction: explicit, reduceMotion: reduceMotion, isActive: { true }, performScroll: { _ in }
        )
    }

    @Test("A follower's bottom is held, also while an automatic scroll is on its way")
    func followerIsHeld() {
        let controller = FeedScrollController()
        #expect(controller.holdsBottomOnSizeChange)
        scheduleScroll(controller, explicit: false)
        #expect(controller.holdsBottomOnSizeChange)
    }

    @Test("A reader who scrolled up is not held; Jump to latest and a Space switch hold again")
    func readerIsNotHeld() {
        let controller = FeedScrollController()
        let bottom = FeedScrollMetrics(contentHeight: 2000, visibleHeight: 600, visibleMinY: 1400, visibleMaxY: 2000)
        let up = FeedScrollMetrics(contentHeight: 2000, visibleHeight: 600, visibleMinY: 900, visibleMaxY: 1500)
        controller.handleScrollMetrics(from: bottom, to: up)
        #expect(!controller.holdsBottomOnSizeChange)
        controller.jumpToLatest()
        #expect(controller.holdsBottomOnSizeChange)
        controller.handleScrollMetrics(from: bottom, to: up)
        controller.resetForContextChange()
        #expect(controller.holdsBottomOnSizeChange)
    }

    @Test("A sent message glides in: no hold from the send until the glide has settled")
    func sentMessageGlides() async throws {
        let controller = FeedScrollController(nonAnimatedSettleDuration: .milliseconds(5), animatedSettleDuration: .milliseconds(20))
        controller.userSubmittedPrompt()
        #expect(!controller.holdsBottomOnSizeChange)
        controller.handleTailChange(from: signature(), to: signature(sends: 1), hasVisibleContent: true)
        scheduleScroll(controller, explicit: true)
        #expect(!controller.holdsBottomOnSizeChange)
        for _ in 0..<200 where controller.hasPendingScrollTask { try await Task.sleep(for: .milliseconds(10)) }
        #expect(controller.holdsBottomOnSizeChange)
    }

    @Test("A send that adds nothing, or that does not glide under Reduce Motion, is held again at once")
    func noGlideHoldsAgain() {
        let controller = FeedScrollController()
        controller.userSubmittedPrompt()
        controller.clearPendingScrollIfUnused()
        #expect(controller.holdsBottomOnSizeChange)
        controller.userSubmittedPrompt()
        controller.handleTailChange(from: signature(), to: signature(sends: 1), hasVisibleContent: true)
        scheduleScroll(controller, explicit: true, reduceMotion: true)
        #expect(controller.holdsBottomOnSizeChange)
    }

    @Test("Nothing moves under a scrolling hand or a resting finger", arguments: [FeedScrollPhase.interacting, .tracking])
    func handOnTheFeed(phase: FeedScrollPhase) {
        let controller = FeedScrollController()
        controller.handleScrollPhaseChange(from: .idle, to: phase)
        #expect(!controller.holdsBottomOnSizeChange)
        controller.handleScrollPhaseChange(from: phase, to: .idle)
        #expect(controller.holdsBottomOnSizeChange)
    }
}
