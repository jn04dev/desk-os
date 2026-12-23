import Foundation
import Observation
import Testing
@testable import DeskCore

/// The iPhone shelf stays mounted while closed. Its Agenda and Fleet pages copy what they show into a value
/// (`ShelfAgendaContent`, `ShelfFleetContent`) and keep that copy until the shelf shows again.
@Suite("iPhone shelf pages stop following the store while the shelf is closed")
@MainActor
struct ShelfPageContentTests {
    typealias F = DeskChromeStateTests
    typealias Agenda = AgendaRailIsolationTests

    /// How many of 20 streamed updates to the viewed Space run a page body.
    static func pageRuns(store: DeskStore, _ body: () -> Void) -> Int {
        var runs = 0
        var probe = ObservationProbe()
        probe.track("page", body)
        for n in 0..<20 {
            store.handleSnapshotEvent(.snapshot(Agenda.queuedFleet(alphaTail: "reply \(n)", generatedAt: 2_000 + Double(n))))
            if probe.count > 0 {
                runs += 1
                probe = ObservationProbe()
                probe.track("page", body)
            }
        }
        return runs
    }

    @Test("Agenda: every update runs the open page, none runs the closed one")
    func closedAgendaPageIsStill() {
        let store = Agenda.pairedStore()
        let cache = HiddenContentCache<ShelfAgendaContent>()
        func body(isShown: Bool) -> ShelfAgendaContent {
            cache.content(isShown: isShown, store: store) { ShelfAgendaContent(store: store) }
        }
        #expect(Self.pageRuns(store: store) { _ = body(isShown: true) } == 20)
        #expect(Self.pageRuns(store: store) { _ = body(isShown: false) } == 0)

        store.handleSnapshotEvent(.snapshot(Agenda.queuedFleet(permissions: [], decisions: [], generatedAt: 3_000)))
        #expect(body(isShown: false).permissions.count == 1)
        let reopened = body(isShown: true)
        #expect(reopened.permissions.isEmpty)
        #expect(reopened.openDecisions.isEmpty)
    }

    @Test("Fleet: every update runs the open page, none runs the closed one")
    func closedFleetPageIsStill() {
        let store = Agenda.pairedStore()
        let cache = HiddenContentCache<ShelfFleetContent>()
        func body(isShown: Bool) -> ShelfFleetContent {
            cache.content(isShown: isShown, store: store) { ShelfFleetContent(store: store) }
        }
        #expect(Self.pageRuns(store: store) { _ = body(isShown: true) } == 20)
        #expect(Self.pageRuns(store: store) { _ = body(isShown: false) } == 0)

        let smaller = F.snapshot([F.space("alpha", number: 1, feed: F.feed("alpha"), updatedAt: 3_000)], generatedAt: 3_000)
        store.handleSnapshotEvent(.snapshot(smaller))
        #expect(body(isShown: false).spaceCount == 3)
        #expect(body(isShown: true).spaceCount == 1)
    }

    @Test("The Agenda page lists what the store lists")
    func agendaContentMatchesStore() {
        let store = Agenda.pairedStore()
        let content = ShelfAgendaContent(store: store)
        #expect(content.permissions == store.visiblePermissions)
        #expect(content.openDecisions == store.openDecisions)
        #expect(content.openReviewItems == store.deduplicatedOpenReviewQueueItems)
        #expect(content.resolvedDecisions == store.resolvedDecisions)
        #expect(content.completedReviewItems == store.deduplicatedCompletedReviewQueueItems)
        #expect(content.needsApprovalCount == store.unifiedQueueNeedsApprovalCount)
        #expect(content.historyCount == 2)
        #expect(!content.isClear)
    }

    @Test("Review rows find their Space by key, workspace or label")
    func reviewRowSpace() {
        let content = ShelfAgendaContent(store: Agenda.pairedStore())
        func spaceKey(id: String?, label: String?) -> String? {
            content.space(for: ReviewQueueItem(id: "r", title: "t", spaceId: id, spaceLabel: label))?.spaceKey
        }
        #expect(spaceKey(id: "beta", label: nil) == "beta")
        #expect(spaceKey(id: "w-beta", label: nil) == "beta")
        #expect(spaceKey(id: "gone", label: "alpha") == "alpha")
        #expect(spaceKey(id: "gone", label: nil) == nil)
        #expect(spaceKey(id: nil, label: nil) == nil)
    }
}
