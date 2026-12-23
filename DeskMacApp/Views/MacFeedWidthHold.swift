import AppKit
import DeskCore
import SwiftUI

/// Gives the Feed the width of its lane, and keeps that width still while a divider or the window edge is
/// dragged (`FeedWidthHold`), so that a drag does not lay out every message again at each step. In a sidebar
/// slide the Feed goes with its lane instead, unless another page covers it.
struct MacFeedWidthHold<Content: View>: View {
    /// A sidebar or split divider is being dragged. The window edge is watched here.
    let isDividerMoving: Bool
    /// False while another tab or page covers the Feed.
    let isVisible: Bool
    @ViewBuilder let content: Content

    @Environment(\.deskLaneIsSliding) private var isLaneSliding
    @State private var isWindowResizing = false
    @State private var hold = HoldBox()

    private final class HoldBox {
        var value = FeedWidthHold()
    }

    var body: some View {
        GeometryReader { lane in
            let isHolding = FeedWidthHold.holds(
                isDragging: isDividerMoving || isWindowResizing,
                isSliding: isLaneSliding,
                isVisible: isVisible
            )
            let width = CGFloat(hold.value.width(
                lane: Double(lane.size.width),
                isResizing: isHolding,
                isVisible: isVisible
            ))
            content
                .environment(\.deskLaneIsSliding, isLaneSliding && !isHolding)
                .frame(width: width, height: lane.size.height)
                // The split divider's double-click reset is animated; an animated width is a new width per frame.
                .animation(nil, value: width)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willStartLiveResizeNotification)) { _ in
            isWindowResizing = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { _ in
            isWindowResizing = false
        }
    }
}

/// The padding beside the Feed's text column, which snaps to a few widths while its lane slides
/// (`FeedSlideColumn`).
struct MacFeedSlideColumn: ViewModifier {
    let columnWidth: CGFloat
    let sidePadding: CGFloat
    @Environment(\.deskLaneIsSliding) private var isLaneSliding

    func body(content: Content) -> some View {
        let inset = FeedSlideColumn.trailingInset(columnWidth: Double(columnWidth), isSliding: isLaneSliding)
        content
            .padding(.leading, sidePadding)
            .padding(.trailing, sidePadding + CGFloat(inset))
    }
}

/// Keeps a Feed that follows the latest message at its bottom in every frame of a slide.
///
/// Each frame wraps the messages anew and changes the height of everything above. The Feed's own re-pin
/// (`FeedScrollController`) runs a turn later, so without this the bottom trails by a line or more per frame. A
/// reader who has scrolled up needs nothing here: their place is restored within the frame.
struct MacFeedSlideFollow: ViewModifier {
    let scrollController: FeedScrollController
    @Environment(\.deskLaneIsSliding) private var isLaneSliding
    /// The slide is over in the same frame that brings the last change of width, which must still be anchored.
    @State private var isSettling = false

    func body(content: Content) -> some View {
        content
            .defaultScrollAnchor(
                (isLaneSliding || isSettling) && scrollController.isFollowingBottom ? .bottom : nil,
                for: .sizeChanges
            )
            .task(id: isLaneSliding) {
                if isLaneSliding {
                    isSettling = true
                } else if isSettling {
                    try? await Task.sleep(for: .milliseconds(100))
                    if !Task.isCancelled { isSettling = false }
                }
            }
    }
}
