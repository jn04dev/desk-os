import DeskCore
import SwiftUI

/// Content with a panel that slides in and out over one edge: the Spaces sidebar, the Agenda rail and the
/// split file preview (JND-137).
///
/// Both stay mounted, so nothing inside loses its state when the panel goes. The layout itself is animated:
/// each frame it places the panel and gives the content exactly the width that is left
/// (`EdgeSlideGeometry`). Animating a frame or an offset instead would lay the content out at its final width at
/// once and only move pictures of it, which is how text ends up under a moving panel or beside an empty strip.
struct MacEdgeSlide<Content: View, Panel: View>: View {
    let edge: EdgeSlideGeometry.Edge
    let panelWidth: CGFloat
    /// The width the content gives up when the panel covers it instead (`EdgeSlideGeometry`).
    var laneWidth: CGFloat? = nil
    let isOpen: Bool
    @ViewBuilder let content: Content
    @ViewBuilder let panel: Panel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MacEdgeSlideLayout(edge: edge, panelWidth: panelWidth, laneWidth: laneWidth, progress: isOpen ? 1 : 0) {
            // Only the layout is animated. If a slide starts while another one moves this view, SwiftUI would
            // also glide everything in here to its place, and it would trail behind the seam.
            ZStack { content }
                .animation(nil, value: isOpen)
            ZStack { panel }
                .animation(nil, value: isOpen)
        }
        .modifier(MacSlideActivity(progress: isOpen ? 1 : 0))
        .animation(
            SidebarSlidePolicy.duration(reduceMotion: reduceMotion).map { .easeOut(duration: $0) },
            value: isOpen
        )
    }
}

/// Places the content (first) and the panel (second) for one step of a slide.
struct MacEdgeSlideLayout: Layout {
    let edge: EdgeSlideGeometry.Edge
    let panelWidth: CGFloat
    var laneWidth: CGFloat? = nil
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let slide = EdgeSlideGeometry(
            edge: edge,
            containerWidth: Double(bounds.width),
            panelWidth: Double(panelWidth),
            laneWidth: laneWidth.map { Double($0) },
            progress: Double(progress)
        )
        subviews[0].place(
            at: CGPoint(x: bounds.minX + slide.contentMinX, y: bounds.minY),
            proposal: ProposedViewSize(width: slide.contentWidth, height: bounds.height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + slide.panelMinX, y: bounds.minY),
            proposal: ProposedViewSize(width: panelWidth, height: bounds.height)
        )
    }
}

private struct DeskLaneIsSlidingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while a panel around this view is sliding, so its width changes with every frame.
    var deskLaneIsSliding: Bool {
        get { self[DeskLaneIsSlidingKey.self] }
        set { self[DeskLaneIsSlidingKey.self] = newValue }
    }
}

/// Tells the views inside a slide that it is under way. It follows the animation itself, so it ends with it,
/// however often the slide is interrupted.
private struct MacSlideActivity: ViewModifier, Animatable {
    var progress: CGFloat
    @Environment(\.deskLaneIsSliding) private var isOuterLaneSliding

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(
            \.deskLaneIsSliding,
            isOuterLaneSliding || SidebarSlidePolicy.isSliding(progress: Double(progress))
        )
    }
}

/// Gives `content` the widths the sidebars have in this window (`SidebarFit`).
///
/// In a small window a sidebar takes back its chosen width when the other one closes. That change runs with the
/// slide, on the same curve; a drag or a window resize is followed at once.
struct MacSidebarFitReader<Content: View>: View {
    let chosen: SidebarWidths
    let sidebars: WorkspaceSidebars
    let previewFraction: CGFloat
    @ViewBuilder let content: (SidebarFit) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { window in
            MacSidebarFitAnimator(
                fit: SidebarFit(
                    containerWidth: Double(window.size.width),
                    chosen: chosen,
                    sidebars: sidebars,
                    previewFraction: Double(previewFraction)
                ),
                sidebars: sidebars,
                content: content
            )
            .animation(
                SidebarSlidePolicy.duration(reduceMotion: reduceMotion).map { .easeOut(duration: $0) },
                value: sidebars
            )
        }
    }
}

private struct MacSidebarFitAnimator<Content: View>: View, Animatable {
    var fit: SidebarFit
    let sidebars: WorkspaceSidebars
    let content: (SidebarFit) -> Content

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(fit.spaces, fit.agenda) }
        set {
            // Whole points, so the seams stay crisp on the way.
            fit.spaces = newValue.first.rounded()
            fit.agenda = newValue.second.rounded()
        }
    }

    var body: some View {
        // Only the widths are animated here. Each slide inside adds its own animation back (`MacEdgeSlide`).
        content(fit)
            .animation(nil, value: sidebars)
    }
}
