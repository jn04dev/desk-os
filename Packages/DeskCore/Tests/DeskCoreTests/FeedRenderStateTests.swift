import Foundation
import Observation
import Testing
@testable import DeskCore

/// The iPhone Feed draws from `FeedRenderState`. These tests cover which changes reach the conversation
/// rows; `IOSFeedIsolationGuardTests` checks that the views really use it.
@Suite("iPhone Feed render state")
@MainActor
struct FeedRenderStateTests {
    typealias F = DeskChromeStateTests

    static func optimistic(_ text: String, phase: OptimisticSendPhase = .sending) -> OptimisticFeedSend {
        OptimisticFeedSend(
            spaceKey: "alpha",
            paneId: "w-alpha:p1",
            text: text,
            isLocal: false,
            sentAt: Date(timeIntervalSince1970: 1_796_000_000),
            baselineFeedIds: [],
            phase: phase
        )
    }

    static func update(_ slice: SpaceFeedSlice, _ space: Space, sends: [OptimisticFeedSend] = []) {
        slice.update(space: space, optimisticSends: sends, canAccessLocalSpaces: true, showTurnReceipts: true)
    }

    // MARK: - Which changes reach the list

    @Test("Sends, status flips and progress lines leave the rows alone")
    func changesOutsideTheListKeepIt() {
        let slice = SpaceFeedSlice(spaceKey: "alpha")
        let feed = F.feed("alpha", count: 19) // ends on the user's own message, so no row is streaming
        #expect(feed.last?.role == .user)
        Self.update(slice, F.space("alpha", number: 1, status: .idle, feed: feed))
        let before = FeedRenderState(slice: slice)

        Self.update(slice, F.space("alpha", number: 1, status: .idle, feed: feed), sends: [Self.optimistic("Ship it")])
        let sending = FeedRenderState(slice: slice)
        #expect(sending.optimisticSends.count == 1)
        #expect(sending.hasSameList(as: before))

        Self.update(slice, F.space("alpha", number: 1, status: .working, feed: feed, lastLine: "Running tests"))
        let working = FeedRenderState(slice: slice)
        #expect(working.isActivelyWorking)
        #expect(working.hasSameList(as: before))

        Self.update(slice, F.space("alpha", number: 1, status: .idle, feed: feed, lastFinishedAt: "2026-12-16T10:05:00Z"))
        let finished = FeedRenderState(slice: slice)
        #expect(finished.lastFinishedAt != before.lastFinishedAt)
        #expect(finished.hasSameList(as: before))
    }

    @Test("Everything the list draws makes it draw again")
    func changesInsideTheListReachIt() {
        let slice = SpaceFeedSlice(spaceKey: "alpha")
        let feed = F.feed("alpha", count: 20)
        Self.update(slice, F.space("alpha", number: 1, status: .idle, feed: feed))
        var last = FeedRenderState(slice: slice)
        func changed(_ space: Space, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
            Self.update(slice, space)
            let next = FeedRenderState(slice: slice)
            #expect(!next.hasSameList(as: last), comment, sourceLocation: sourceLocation)
            last = next
        }

        // The last row is a reply: it starts to stream when the Space works.
        changed(F.space("alpha", number: 1, status: .working, feed: feed), "row starts streaming")
        changed(F.space("alpha", number: 1, status: .working, feed: F.feed("alpha", count: 20, tail: "Tail grows")), "streamed text")
        let longer = F.feed("alpha", count: 21)
        changed(F.space("alpha", number: 1, status: .working, feed: longer), "new row")
        changed(F.space("alpha", number: 1, status: .working, feed: Array(longer.dropFirst())), "oldest row dropped")
        changed(F.space("alpha", number: 1, status: .working, feed: Array(longer.dropFirst()), openDecisionCount: 1), "decision banner")
        changed(F.space("alpha", number: 1, status: .working, feed: []), "cleared")
        changed(F.space("alpha", number: 1, status: .idle, feed: []), "empty placeholder")
        changed(F.space("alpha", number: 1, status: .idle, feed: [], local: true), "became private")

        let other = SpaceFeedSlice(spaceKey: "beta")
        Self.update(other, F.space("beta", number: 2, status: .idle, feed: []))
        #expect(!FeedRenderState(slice: other).hasSameList(as: last), "another Space")
    }

    @Test("The placeholder shows only when nothing is there and nothing is on its way")
    func emptyPlaceholder() {
        #expect(!FeedRenderState(slice: nil).hasSlice)

        let slice = SpaceFeedSlice(spaceKey: "alpha")
        Self.update(slice, F.space("alpha", number: 1, status: .idle, feed: []))
        #expect(FeedRenderState(slice: slice).showsEmptyPlaceholder)

        Self.update(slice, F.space("alpha", number: 1, status: .idle, feed: []), sends: [Self.optimistic("First")])
        #expect(!FeedRenderState(slice: slice).showsEmptyPlaceholder)

        Self.update(slice, F.space("alpha", number: 1, status: .working, feed: []))
        #expect(!FeedRenderState(slice: slice).showsEmptyPlaceholder)
    }
    // MARK: - Composer

    @Test("100 keystrokes run the composer 100 times and the Feed never")
    func keystrokesStayInTheComposer() {
        let store = F.viewingAlpha()
        var feedRuns = 0
        var composerRuns = 0
        for n in 0..<100 {
            let probe = ObservationProbe()
            probe.track("Feed") { _ = FeedRenderState(slice: store.currentFeedSlice) }
            probe.track("Composer") { _ = FeedComposerInputs(store: store) }
            store.setComposerDraft(String(repeating: "x", count: n + 1), for: "alpha")
            feedRuns += probe.firedNames.filter { $0 == "Feed" }.count
            composerRuns += probe.firedNames.filter { $0 == "Composer" }.count
        }
        #expect(feedRuns == 0)
        #expect(composerRuns == 100)
        #expect(FeedComposerInputs(store: store).draft.count == 100)
    }

    @Test("The composer follows the viewed Space: its draft, busy state and privacy")
    func composerFollowsViewedSpace() {
        let store = F.makeStore()
        store.setPairedForTesting(true)
        store.handleSnapshotEvent(.snapshot(F.snapshot([
            F.space("alpha", number: 1, status: .working, feed: F.feed("alpha")),
            F.space("vault", number: 2, status: .idle, feed: F.feed("vault"), local: true),
        ])))
        store.selectedSpaceKey = "alpha"
        store.setComposerDraft("for alpha", for: "alpha")
        let alpha = FeedComposerInputs(store: store)
        #expect(alpha.spaceKey == "alpha")
        #expect(alpha.spaceLabel == "ALPHA")
        #expect(alpha.draft == "for alpha")
        #expect(alpha.isBusyTarget)
        #expect(!alpha.isPrivateLocal)

        store.selectedSpaceKey = "vault"
        let vault = FeedComposerInputs(store: store)
        #expect(vault.spaceKey == "vault")
        #expect(vault.draft.isEmpty)
        #expect(!vault.isBusyTarget)
        #expect(vault.isPrivateLocal)
        #expect(vault.voiceEligibility == .privateLocal)
    }
}
