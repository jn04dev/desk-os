import Foundation
import Testing
@testable import DeskCore

/// A Space that leaves the snapshot and comes back (Herdr restarts) gets a new slice. Its revisions can reach the
/// number the Mac Feed last drew, and the Feed then kept the old rows.
@Suite("The Mac Feed redraws a Space that went away and came back")
@MainActor
struct MacFeedStaleRowsTests {
    typealias F = DeskChromeStateTests

    @Test("Two slices of one Space can share a revision, never a generation")
    func generationsDiffer() {
        func slice(tail: String) -> SpaceFeedSlice {
            let slice = SpaceFeedSlice(spaceKey: "alpha")
            slice.update(
                space: F.space("alpha", number: 1, status: .idle, feed: F.feed("alpha", count: 5, tail: tail)),
                optimisticSends: [],
                canAccessLocalSpaces: true,
                showTurnReceipts: true
            )
            return slice
        }
        let before = slice(tail: "Old reply")
        let after = slice(tail: "New reply")
        #expect(before.entriesRevision == after.entriesRevision)
        #expect(before.metadataRevision == after.metadataRevision)
        #expect(before.items != after.items)
        #expect(before.generation != after.generation)
    }

    @Test("The Mac row list compares the generation")
    func rowListComparesGeneration() throws {
        let source = try MacSourceGuard.structSource(named: "MacFeedEntriesListView", in: "DeskMacApp/Views/MacFeedView.swift")
        #expect(source.contains("lhs.sliceGeneration == rhs.sliceGeneration"))
    }
}
