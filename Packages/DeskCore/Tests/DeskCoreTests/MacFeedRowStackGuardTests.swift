import Foundation
import Testing

/// Regression guard for the macOS Feed going blank (only the live "AGENT WORKING" card visible)
/// while an agent runs a tool call.
///
/// Cause: `MacFeedEntriesListView` rendered its rows in a `LazyVStack`. When the Space flips to
/// working, the live status card is inserted below the list and `ScrollViewReader.scrollTo` jumps
/// to the bottom anchor while the content height changes. The lazy stack places rows from
/// estimated heights and can leave the viewport with no realized rows; the `.equatable()` list is
/// not rebuilt again until the next feed row bumps `entriesRevision`, so the Feed stays blank
/// until the agent's next message. The feed is bounded (<= 150 rows from the server) and every
/// row is `.equatable()`, so the Mac list renders eagerly with a plain `VStack` (as in 1.4.4).
///
/// SwiftUI rendering cannot run inside `swift test`, so this test pins the container choice in
/// the Mac view source. It fails if the Feed row list goes back to a lazy stack.
@Suite("Mac Feed row list renders eagerly (blank Feed regression)")
struct MacFeedRowStackGuardTests {
    /// Comment-free source of `MacFeedEntriesListView` (declaration through its balanced closing brace).
    private static func entriesListSource() throws -> String {
        try MacSourceGuard.structSource(named: "MacFeedEntriesListView", in: "DeskMacApp/Views/MacFeedView.swift")
    }

    @Test("Feed rows use an eager VStack, never LazyVStack")
    func feedRowsAreNotLazy() throws {
        let body = try Self.entriesListSource()
        #expect(
            body.range(of: #"\bLazyVStack\b"#, options: .regularExpression) == nil,
            "MacFeedEntriesListView must not render Feed rows in a LazyVStack"
        )
        #expect(body.range(of: #"\bVStack\s*\("#, options: .regularExpression) != nil)
    }
}
