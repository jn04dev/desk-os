import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI

/// The state behind `SlidingWorkspaceView`: DeskCore's own sidebar rules, as the app's router holds them.
@MainActor @Observable
final class WorkspaceState {
    enum Panel: String, CaseIterable { case spaces, agenda, preview }

    var sidebars = WorkspaceSidebars()
    /// Stands in for `DeskStore.activeFilePreviewRequest != nil`.
    var hasPreviewRequest = false
    var isFeedVisible = true
    /// The widths the user chose; the Spaces panel is these 244 pt and its divider.
    var widths = SidebarWidths(spaces: 244)
    var isDividerMoving = false
    /// The sidebars whose width was saved, in order.
    @ObservationIgnored var saved: [WorkspaceSidebars.Sidebar] = []
    /// Set: the slides stand still at these steps instead of animating.
    var progress: [Panel: CGFloat]?
    let scrollController = FeedScrollController()

    func isOpen(_ panel: Panel) -> Bool {
        switch panel {
        case .spaces: return sidebars.isExpanded(.spaces)
        case .agenda: return sidebars.isExpanded(.agenda)
        case .preview: return sidebars.isPreviewOpen
        }
    }
}

/// The three slides of `MacWorkspaceView`, nested as there around the real width hold, dividers and text views. Each
/// panel and the workspace column carry a marker view, so tests can read where they are.
struct SlidingWorkspaceView: View {
    let messages: [String]
    @Bindable var state: WorkspaceState

    var body: some View {
        MacSidebarFitReader(chosen: state.widths, sidebars: state.sidebars, previewFraction: 0.5) { fit in
            workspace(fit)
        }
        // As `MacRootView` does with the store's preview request.
        .onChange(of: state.hasPreviewRequest) { _, isOpen in
            state.sidebars.filePreviewChanged(isOpen: isOpen, autoHides: true)
        }
    }

    private func workspace(_ fit: SidebarFit) -> some View {
        slide(.spaces, edge: .leading, width: CGFloat(fit.spaces) + MacEdgeResizeDivider.hitWidth, fit: fit) {
            GeometryReader { geo in
                let split = SplitPreviewWidths(containerWidth: Double(geo.size.width), fraction: 0.5, dividerWidth: 6)
                slide(.preview, edge: .trailing, width: CGFloat(split.preview) + 6, fit: fit) {
                    slide(.agenda, edge: .trailing, width: CGFloat(fit.agenda), fit: fit) {
                        MacFeedWidthHold(isDividerMoving: state.isDividerMoving, isVisible: state.isFeedVisible) {
                            SlidingFeedList(messages: messages, scrollController: state.scrollController)
                        }
                        .background(MarkerView(name: "column"))
                    }
                    .clipped()
                }
            }
        }
    }

    /// A panel's marker, with the divider on the edge where the app has it.
    @ViewBuilder
    private func panelView(_ panel: WorkspaceState.Panel, _ fit: SidebarFit) -> some View {
        switch panel {
        case .spaces: MarkerView(name: panel.rawValue).overlay(alignment: .trailing) { divider(.spaces, fit) }
        case .agenda: MarkerView(name: panel.rawValue).overlay(alignment: .leading) { divider(.agenda, fit) }
        case .preview: MarkerView(name: panel.rawValue)
        }
    }

    /// Off while its sidebar is closed, as `MacClosedPanel` does it.
    private func divider(_ sidebar: WorkspaceSidebars.Sidebar, _ fit: SidebarFit) -> some View {
        MacEdgeResizeDivider(sidebar: sidebar, fit: fit, widths: $state.widths, isMoving: $state.isDividerMoving) {
            state.saved.append($0)
        }
        .disabled(!state.sidebars.isExpanded(sidebar))
    }

    @ViewBuilder
    private func slide(
        _ panel: WorkspaceState.Panel,
        edge: EdgeSlideGeometry.Edge,
        width: CGFloat,
        fit: SidebarFit,
        @ViewBuilder content: () -> some View
    ) -> some View {
        if let progress = state.progress {
            MacEdgeSlideLayout(edge: edge, panelWidth: width, progress: progress[panel] ?? 0) {
                ZStack { content() }
                panelView(panel, fit)
            }
        } else {
            MacEdgeSlide(edge: edge, panelWidth: width, isOpen: state.isOpen(panel), content: content) {
                panelView(panel, fit)
            }
        }
    }
}

/// The Feed's scroll view, with the parts of `MacFeedView` that act during a slide.
private struct SlidingFeedList: View {
    let messages: [String]
    let scrollController: FeedScrollController
    @State private var position = ScrollPosition()

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, text in
                        FeedBubble(text: text).equatable()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(MacFeedSlideColumn(columnWidth: geo.size.width, sidePadding: 24))
                .padding(.vertical, 18)
            }
            .modifier(MacFeedBottomHold(scrollController: scrollController))
            .scrollPosition($position)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
        }
    }
}

/// An empty AppKit view that can be found by name.
struct MarkerView: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier(name)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension HostedWindow {
    func marker(_ name: String) -> NSView? {
        func find(_ view: NSView) -> NSView? {
            if view.identifier?.rawValue == name { return view }
            for sub in view.subviews {
                if let found = find(sub) { return found }
            }
            return nil
        }
        return find(host)
    }

    func scrollView() -> NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for sub in view.subviews {
                if let found = find(sub) { return found }
            }
            return nil
        }
        return find(host)
    }
}
