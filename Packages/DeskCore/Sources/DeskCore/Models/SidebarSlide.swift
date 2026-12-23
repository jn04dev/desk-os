import Foundation

// MARK: - Desk 1.5.4 (JND-137): the Mac sidebars slide in lockstep with the workspace beside them

/// A panel that slides in over one edge of a container, and the content that fills the rest.
///
/// One number, `progress`, places both: the panel's inner edge and the content's outer edge are the same
/// seam at every step, so there is never an empty strip between them and never any overlap.
public struct EdgeSlideGeometry: Equatable, Sendable {
    public enum Edge: Sendable {
        case leading
        case trailing
    }

    /// The panel keeps its full width and moves; it is never squeezed, so its own text never rewraps.
    public let panelMinX: Double
    public let contentMinX: Double
    public let contentWidth: Double

    /// - Parameters:
    ///   - laneWidth: the width the content gives up, when that is less than the panel: a Full Width preview
    ///     covers the Feed, which keeps its split width underneath. Nil: the panel's own width.
    ///   - progress: 0 when the panel is fully away, 1 when it is fully in.
    public init(edge: Edge, containerWidth: Double, panelWidth: Double, laneWidth: Double? = nil, progress: Double) {
        let container = max(0, containerWidth)
        let panel = max(0, panelWidth)
        let shown = Self.part(progress, of: panel)
        let lane = laneWidth.map { Self.part(progress, of: min(max(0, $0), panel)) } ?? shown
        contentWidth = max(0, container - lane)
        switch edge {
        case .leading:
            panelMinX = shown - panel
            contentMinX = lane
        case .trailing:
            panelMinX = container - shown
            contentMinX = 0
        }
    }

    /// Whole points between the ends, so the seam stays crisp; exactly 0 or `width` at them.
    private static func part(_ progress: Double, of width: Double) -> Double {
        if progress <= 0 { return 0 }
        if progress >= 1 { return width }
        return min(width, (width * progress).rounded())
    }
}

/// How the sidebars and the split file preview move.
public enum SidebarSlidePolicy {
    /// The Agenda rail (304 pt) plus its 1 pt hairline.
    public static let agendaRailWidth: Double = 305
    /// Every slide uses this one duration and curve (ease out), so slides that start together end together.
    public static let duration: Double = 0.2

    /// Seconds a slide takes; nil with Reduce Motion, when panels change place at once.
    public static func duration(reduceMotion: Bool) -> Double? {
        reduceMotion ? nil : duration
    }

    /// A slide is under way while its progress is strictly between its two ends.
    public static func isSliding(progress: Double) -> Bool {
        progress > 0 && progress < 1
    }
}

/// Where the Feed's text column ends while its lane slides.
///
/// Wrapping 150 messages at a width nobody has seen yet takes several frames' worth of time; at a known width
/// (`FeedTextHeightCache`) almost none. A slide would show different widths every time, so its text column snaps
/// to the nearest `step`. The Feed itself, with its composer and scroll view, follows the slide exactly; the snap
/// takes from or gives to the padding beside the text and is gone when the slide ends.
public enum FeedSlideColumn {
    public static let step: Double = 16

    /// Points to add to the column's trailing padding: at most half a step either way.
    public static func trailingInset(columnWidth: Double, isSliding: Bool) -> Double {
        isSliding ? columnWidth - (columnWidth / step).rounded() * step : 0
    }
}

/// The widths of the Feed and the file preview beside it.
///
/// The minimums shrink steadily in a narrow container, with no threshold to cross: the container's width
/// changes with every frame of a sidebar slide, and the split must not jump on the way.
public struct SplitPreviewWidths: Equatable, Sendable {
    public let content: Double
    public let preview: Double
    public let minimumContent: Double
    public let minimumPreview: Double

    /// - Parameter fraction: the share of the width the user gave the Feed by dragging the divider.
    public init(containerWidth: Double, fraction: Double, dividerWidth: Double) {
        let container = max(1, containerWidth)
        let usable = max(1, container - dividerWidth)
        minimumContent = min(340, max(180, usable * 0.35, container - 370))
        minimumPreview = min(360, max(200, usable * 0.40, container - 350))
        content = min(max(minimumContent, usable * fraction), max(minimumContent, usable - minimumPreview))
        preview = max(1, usable - content)
    }
}
