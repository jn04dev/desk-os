import AppKit
import DeskCore
import SwiftUI

/// Gives the Feed the width of its lane, and keeps that width still while a divider or the window edge is
/// dragged (`FeedWidthHold`), so that a drag does not lay out every message again at each step.
struct MacFeedWidthHold<Content: View>: View {
    /// A sidebar or split divider is being dragged. The window edge is watched here.
    let isDividerMoving: Bool
    /// False while another tab or page covers the Feed.
    let isVisible: Bool
    @ViewBuilder let content: Content

    @State private var isWindowResizing = false
    @State private var hold = HoldBox()

    private final class HoldBox {
        var value = FeedWidthHold()
    }

    var body: some View {
        GeometryReader { lane in
            let width = CGFloat(hold.value.width(
                lane: Double(lane.size.width),
                isResizing: isDividerMoving || isWindowResizing,
                isVisible: isVisible
            ))
            content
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
