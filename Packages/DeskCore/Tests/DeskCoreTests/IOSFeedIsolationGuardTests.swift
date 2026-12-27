import Foundation
import Testing

/// Pins how the iPhone Feed is split into views. SwiftUI cannot run inside `swift test`, so these read the
/// source, as `MacFeedRowStackGuardTests` does for the Mac.
@Suite("iPhone Feed stays split into isolated views")
struct IOSFeedIsolationGuardTests {
    private static let feedFile = "DeskApp/Views/FeedTabView.swift"

    @Test("The conversation rows are one Equatable view that FeedTabView does not walk")
    func rowsAreAnEquatableView() throws {
        let feed = try MacSourceGuard.structSource(named: "FeedTabView", in: Self.feedFile)
        #expect(feed.range(of: #"FeedEntriesListView\([^)]*\([^)]*\)[^)]*\)\s*\.equatable\(\)"#, options: .regularExpression) != nil)
        #expect(!feed.contains("FeedBubbleView("))
        #expect(!feed.contains("groupedEntries"))

        let list = try MacSourceGuard.structSource(named: "FeedEntriesListView", in: Self.feedFile)
        #expect(list.contains("hasSameList(as:"))
        #expect(list.contains("bookmarkedEntryIDs == rhs.bookmarkedEntryIDs"))
        // A lazy stack can leave the Feed blank (see `MacFeedRowStackGuardTests`).
        #expect(!list.contains("LazyVStack"))
        #expect(list.range(of: #"\bVStack\s*\("#, options: .regularExpression) != nil)
    }

    @Test("FeedTabView reads neither the draft, the composer's focus, the voice state nor the queued prompts")
    func composerStateStaysInItsOwnViews() throws {
        let feed = try MacSourceGuard.structSource(named: "FeedTabView", in: Self.feedFile)
        for read in ["composerDraft", "composerFocused", "@FocusState", "store.voice", "queuedPrompts", "store.snapshot"] {
            #expect(!feed.contains(read), "FeedTabView must not read \(read)")
        }
        let composer = try MacSourceGuard.structSource(named: "FeedComposerSection", in: Self.feedFile)
        #expect(composer.contains("FeedComposerInputs(store: store)"))
        // JND-172: the composer is a `UITextView`, which `@FocusState` cannot drive, so its focus is `@State`.
        #expect(composer.contains("@State private var composerFocused"))
        #expect(composer.contains("isFocused: $composerFocused"))
    }

    @Test("Behind Terminal or Files, every part of the Feed keeps what it last showed")
    func hiddenFeedKeepsItsContent() throws {
        let feed = try MacSourceGuard.structSource(named: "FeedTabView", in: Self.feedFile)
        #expect(feed.contains("hiddenState.content(isShown: isActive, store: store)"))
        #expect(feed.range(of: #"if isActive \{\s*FeedBookmarkObserver\("#, options: .regularExpression) != nil)
        for (view, cache) in [("FeedComposerSection", "hiddenInputs"), ("FeedQueuedPromptsSection", "hiddenQueue")] {
            let source = try MacSourceGuard.structSource(named: view, in: Self.feedFile)
            #expect(source.contains("\(cache).content(isShown: isActive, store: store)"), "\(view)")
        }
    }
}
