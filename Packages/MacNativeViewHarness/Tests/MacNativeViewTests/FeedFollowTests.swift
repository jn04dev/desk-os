import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// JND-187: a Feed that follows the latest message flashed older messages for one frame when content above the
/// window grew. The server fills up the Feed with old messages as recent ones leave its window, so this happened
/// without anybody touching the app.
@MainActor
final class FeedFollowTests: XCTestCase {
    private static let tallMessage = String(repeating: "An old message that comes back at the top of the Feed. ", count: 160)

    func testOldMessagesAddedAboveNeverShowInAFollowingFeed() throws {
        let (hosted, state) = try host()
        defer { hosted.close() }
        for round in 0..<4 {
            let height = hosted.scrollView()?.documentView?.frame.height ?? 0
            let distances = try hosted.committedDistancesFromBottom {
                // As in one snapshot of the server: a short row leaves, an older and taller one takes its place.
                state.items.remove(at: 5)
                state.items.insert(FollowingFeedState.message("old\(round)", Self.tallMessage), at: 0)
            }
            let growth = (hosted.scrollView()?.documentView?.frame.height ?? 0) - height
            XCTAssertGreaterThan(growth, 500, "the new row must be about a window tall")
            let worst = distances.max() ?? .infinity
            XCTAssertLessThanOrEqual(worst, 2, "round \(round): a frame showed the Feed \(worst) pt above its bottom")
            XCTAssertTrue(state.scrollController.isFollowingBottom)
        }
    }

    func testANewMessageShowsAtTheBottomInItsFirstFrame() throws {
        let (hosted, state) = try host()
        defer { hosted.close() }
        let distances = try hosted.committedDistancesFromBottom {
            state.items.append(FollowingFeedState.message("new", FeedFixtures.messages[1]))
        }
        XCTAssertLessThanOrEqual(distances.max() ?? .infinity, 2)
    }

    /// The glide itself needs a running app. Here: the Feed is not put at its bottom at once, so there is a way to glide.
    func testASentMessageIsLeftToGlideIn() throws {
        let (hosted, state) = try host()
        defer { hosted.close() }
        state.scrollController.userSubmittedPrompt()
        let distances = try hosted.committedDistancesFromBottom(for: 0.1) {
            state.sends.append(OptimisticFeedSend(id: "send", spaceKey: "space", paneId: "p1", text: FeedFixtures.messages[1], isLocal: false))
        }
        XCTAssertGreaterThan(distances.max() ?? 0, 100)
    }

    func testAReaderStaysWhereTheyAreWhenAMessageArrives() throws {
        let (hosted, state) = try host()
        defer { hosted.close() }
        try hosted.park(atDistanceFromBottom: 900)
        XCTAssertFalse(state.scrollController.isFollowingBottom)
        let scroll = try XCTUnwrap(hosted.scrollView())
        let top = scroll.contentView.bounds.minY
        _ = try hosted.committedDistancesFromBottom {
            state.items.append(FollowingFeedState.message("new", Self.tallMessage))
        }
        XCTAssertEqual(scroll.contentView.bounds.minY, top, accuracy: 1)
        XCTAssertFalse(state.scrollController.isFollowingBottom)
    }

    private func host() throws -> (HostedWindow<some View>, FollowingFeedState) {
        let texts = (0..<8).flatMap { _ in FeedFixtures.messages }
        let state = FollowingFeedState(items: texts.enumerated().map { FollowingFeedState.message("m\($0)", $1) })
        let hosted = HostedWindow(FollowingFeedView(state: state), size: NSSize(width: 900, height: 700))
        // SwiftUI holds the initial bottom position by itself until the Feed's own first scroll, which a new message
        // brings. After that, only the Feed keeps itself at the bottom.
        state.items.append(FollowingFeedState.message("first", "A first new message."))
        MacHarness.settle(hosted.host)
        XCTAssertTrue(state.scrollController.isFollowingBottom, "the Feed must follow before the test starts")
        return (hosted, state)
    }
}
