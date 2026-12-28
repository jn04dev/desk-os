import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

@MainActor @Observable
final class FollowingFeedState {
    var items: [FeedItem]
    var sends: [OptimisticFeedSend] = []
    let scrollController = FeedScrollController()

    init(items: [FeedItem]) {
        self.items = items
    }

    static func message(_ id: String, _ text: String) -> FeedItem {
        FeedItem(id: id, paneId: "p1", role: .assistant, text: text, at: "2026-12-28T15:00:00Z", local: false)
    }

    var tailSignature: FeedTailSignature {
        .make(spaceKey: "space", items: items, optimisticSends: sends, isWorking: false)
    }
}

/// The scroll view of `MacFeedView`, with its follow wiring: the real `MacFeedBottomHold` and `FeedScrollController`,
/// the scroll to the bottom after a new message, and the re-pin after a change of geometry.
struct FollowingFeedView: View {
    let state: FollowingFeedState
    @State private var position = ScrollPosition()
    private static let bottomAnchorID = "bottom"

    var body: some View {
        let controller = state.scrollController
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(state.items) { FeedBubble(text: $0.text).equatable() }
                        ForEach(state.sends) { FeedBubble(text: $0.text).equatable() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    Color.clear.frame(height: 1).id(Self.bottomAnchorID)
                }
            }
            .modifier(MacFeedBottomHold(scrollController: controller))
            .scrollPosition($position)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollPhaseChange { old, new in
                let effect = controller.handleScrollPhaseChange(from: Self.phase(old), to: Self.phase(new))
                if effect == .repinToBottom { scrollToBottom(proxy) }
            }
            .onScrollGeometryChange(for: FeedScrollMetrics.self) { geo in
                FeedScrollMetrics(
                    contentHeight: Double(geo.contentSize.height),
                    visibleHeight: Double(geo.visibleRect.height),
                    visibleMinY: Double(geo.visibleRect.minY),
                    visibleMaxY: Double(geo.visibleRect.maxY),
                    contentInsetBottom: Double(geo.contentInsets.bottom),
                    contentWidth: Double(geo.contentSize.width)
                ).quantized()
            } action: { old, new in
                if controller.handleScrollMetrics(from: old, to: new) == .repinToBottom { scrollToBottom(proxy) }
            }
            .onChange(of: state.tailSignature) { old, new in
                switch controller.handleTailChange(from: old, to: new, hasVisibleContent: true) {
                case .none: break
                case .scrollToBottom(let isExplicit): scrollToBottom(proxy, isExplicit: isExplicit)
                case .repinToBottomWithoutAnimation: scrollToBottom(proxy)
                }
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, isExplicit: Bool = false) {
        state.scrollController.scheduleScrollToBottom(
            animated: isExplicit,
            isExplicitUserAction: isExplicit,
            reduceMotion: false,
            isActive: { true },
            performScroll: { shouldAnimate in
                if shouldAnimate {
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom) }
                } else {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom) }
                }
            }
        )
    }

    private static func phase(_ phase: ScrollPhase) -> FeedScrollPhase {
        switch phase {
        case .idle: .idle
        case .tracking: .tracking
        case .interacting: .interacting
        case .decelerating: .decelerating
        case .animating: .animating
        }
    }
}

extension HostedWindow {
    func park(atDistanceFromBottom distance: CGFloat) throws {
        let scroll = try XCTUnwrap(scrollView())
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: (scroll.documentView?.frame.height ?? 0) - clip.bounds.height - distance))
        scroll.reflectScrolledClipView(clip)
        MacHarness.settle(host)
    }

    /// How far below the window the last message ends, in every frame committed to the screen during `change` and
    /// the `duration` after it.
    func committedDistancesFromBottom(for duration: TimeInterval = 0.6, _ change: () -> Void) throws -> [CGFloat] {
        let scroll = try XCTUnwrap(scrollView())
        var distances: [CGFloat] = []
        // Core Animation commits at order 2,000,000 of the same run-loop activities, so this reads what it committed.
        let observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity([.beforeWaiting, .exit]).rawValue, true, 2_000_001
        ) { _, _ in
            MainActor.assumeIsolated {
                distances.append((scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.maxY)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        change()
        let end = Date().addingTimeInterval(duration)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
        return distances
    }
}
