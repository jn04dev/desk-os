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
    /// The Agenda rail with its 1 pt hairline, until the user drags it to another width (`SidebarWidthPolicy`).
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

// MARK: - Desk 1.6.1 (JND-202): both Mac sidebars can be resized

/// The limits, defaults and drag arithmetic of the two sidebars' widths.
public enum SidebarWidthPolicy {
    /// The workspace between the sidebars keeps at least this much.
    public static let minimumCenter: Double = 360
    /// The strip that takes the mouse. The Spaces sidebar has it beside its width, the Agenda rail inside.
    public static let dividerWidth: Double = 6

    public static func defaultWidth(_ sidebar: WorkspaceSidebars.Sidebar) -> Double {
        switch sidebar {
        case .spaces: return 245
        case .agenda: return SidebarSlidePolicy.agendaRailWidth
        }
    }

    public static func range(_ sidebar: WorkspaceSidebars.Sidebar) -> ClosedRange<Double> {
        switch sidebar {
        case .spaces: return 200...440
        case .agenda: return 260...520
        }
    }

    public static func storageKey(_ sidebar: WorkspaceSidebars.Sidebar) -> String {
        switch sidebar {
        case .spaces: return "desk.mac.spacesSidebarWidth"
        case .agenda: return "desk.mac.agendaRailWidth"
        }
    }

    /// `width` in whole points and inside the sidebar's range.
    public static func clamped(_ width: Double, _ sidebar: WorkspaceSidebars.Sidebar) -> Double {
        guard width.isFinite else { return defaultWidth(sidebar) }
        let range = range(sidebar)
        return min(range.upperBound, max(range.lowerBound, width.rounded()))
    }

    /// The width a drag asks for. Dragging right widens the Spaces sidebar and narrows the Agenda rail.
    /// - Parameters:
    ///   - start: the width on screen when the drag began, which a small window can hold below the minimum.
    ///   - translation: how far the mouse has moved to the right since then.
    ///   - limit: the widest the window allowed when the drag began (`SidebarFit.limit`).
    public static func dragged(
        _ sidebar: WorkspaceSidebars.Sidebar, from start: Double, translation: Double, limit: Double
    ) -> Double {
        let asked = sidebar == .spaces ? start + translation : start - translation
        return min(limit, clamped(asked, sidebar))
    }
}

/// The widths the user gave the two sidebars. A window too small for them shows less (`SidebarFit`) and leaves
/// these as they are, so they come back with the room.
public struct SidebarWidths: Equatable, Sendable {
    private var spaces: Double
    private var agenda: Double
    /// Gets its width first when there is not enough room for both, so a divider stays under the mouse. Not
    /// kept across launches.
    public private(set) var lastResized: WorkspaceSidebars.Sidebar = .spaces

    public init(
        spaces: Double = SidebarWidthPolicy.defaultWidth(.spaces),
        agenda: Double = SidebarWidthPolicy.defaultWidth(.agenda)
    ) {
        self.spaces = SidebarWidthPolicy.clamped(spaces, .spaces)
        self.agenda = SidebarWidthPolicy.clamped(agenda, .agenda)
    }

    public subscript(sidebar: WorkspaceSidebars.Sidebar) -> Double {
        sidebar == .spaces ? spaces : agenda
    }

    public mutating func resize(_ sidebar: WorkspaceSidebars.Sidebar, to width: Double) {
        switch sidebar {
        case .spaces: spaces = SidebarWidthPolicy.clamped(width, .spaces)
        case .agenda: agenda = SidebarWidthPolicy.clamped(width, .agenda)
        }
        lastResized = sidebar
    }

    public mutating func reset(_ sidebar: WorkspaceSidebars.Sidebar) {
        resize(sidebar, to: SidebarWidthPolicy.defaultWidth(sidebar))
    }

    /// A width that was never saved, or is not a number, is the default.
    public static func load(from defaults: UserDefaults) -> SidebarWidths {
        func saved(_ sidebar: WorkspaceSidebars.Sidebar) -> Double {
            let number = defaults.object(forKey: SidebarWidthPolicy.storageKey(sidebar)) as? NSNumber
            return number?.doubleValue ?? SidebarWidthPolicy.defaultWidth(sidebar)
        }
        return SidebarWidths(spaces: saved(.spaces), agenda: saved(.agenda))
    }

    public func save(_ sidebar: WorkspaceSidebars.Sidebar, to defaults: UserDefaults) {
        defaults.set(self[sidebar], forKey: SidebarWidthPolicy.storageKey(sidebar))
    }
}

/// The widths the sidebars have in a window of a given size.
///
/// The workspace keeps `SidebarWidthPolicy.minimumCenter`. When the window is too small for both chosen widths,
/// the sidebar that was not resized last gives way first, down to its minimum, then the other one. A window too
/// small even for both minimums narrows them together.
public struct SidebarFit: Equatable, Sendable {
    public var spaces: Double
    public var agenda: Double
    private let spacesLimit: Double
    private let agendaLimit: Double

    /// - Parameter previewFraction: the Feed's share of the split beside an open file preview.
    public init(containerWidth: Double, chosen: SidebarWidths, sidebars: WorkspaceSidebars, previewFraction: Double = 0.5) {
        guard containerWidth.isFinite, containerWidth > 0 else {
            // Nothing has been laid out yet.
            spaces = chosen[.spaces]
            agenda = chosen[.agenda]
            spacesLimit = spaces
            agendaLimit = agenda
            return
        }
        let open = Set(WorkspaceSidebars.Sidebar.allCases.filter { sidebars.isExpanded($0) })
        // A closed sidebar already has the width it opens at, so it slides in and out without changing.
        let spaces = Self.widths(containerWidth, chosen, open: open.union([.spaces])).spaces
        var agenda = Self.widths(containerWidth, chosen, open: open.union([.agenda])).agenda
        let besideSpaces = containerWidth - (open.contains(.spaces) ? spaces + SidebarWidthPolicy.dividerWidth : 0)
        var agendaRoom = besideSpaces - SidebarWidthPolicy.minimumCenter
        if sidebars.isPreviewOpen, open.contains(.agenda) {
            // The rail shares the Feed's half of the split. It gives way to the Feed, but only to its minimum.
            let split = SplitPreviewWidths(
                containerWidth: besideSpaces, fraction: previewFraction, dividerWidth: SidebarWidthPolicy.dividerWidth
            )
            agendaRoom = split.content - SidebarWidthPolicy.minimumCenter
            agenda = min(agenda, max(SidebarWidthPolicy.range(.agenda).lowerBound, agendaRoom.rounded(.down)))
        }
        let spacesRoom = containerWidth - SidebarWidthPolicy.minimumCenter - SidebarWidthPolicy.dividerWidth
            - (open.contains(.agenda) ? agenda : 0)
        self.spaces = spaces
        self.agenda = agenda
        spacesLimit = Self.limit(.spaces, at: spaces, room: spacesRoom)
        agendaLimit = Self.limit(.agenda, at: agenda, room: agendaRoom)
    }

    /// A sidebar the window holds below its minimum does not move at all: the points lost to rounding would
    /// otherwise let a drag replace the chosen width with the minimum.
    private static func limit(_ sidebar: WorkspaceSidebars.Sidebar, at width: Double, room: Double) -> Double {
        let range = SidebarWidthPolicy.range(sidebar)
        return width < range.lowerBound ? width : min(range.upperBound, max(width, room.rounded(.down)))
    }

    public subscript(sidebar: WorkspaceSidebars.Sidebar) -> Double {
        sidebar == .spaces ? spaces : agenda
    }

    /// The widest a drag can make this sidebar while the other one keeps its width.
    public func limit(_ sidebar: WorkspaceSidebars.Sidebar) -> Double {
        sidebar == .spaces ? spacesLimit : agendaLimit
    }

    private static func widths(
        _ containerWidth: Double, _ chosen: SidebarWidths, open: Set<WorkspaceSidebars.Sidebar>
    ) -> (spaces: Double, agenda: Double) {
        func ifOpen(_ sidebar: WorkspaceSidebars.Sidebar, _ width: Double) -> Double { open.contains(sidebar) ? width : 0 }
        let room = max(0, containerWidth - SidebarWidthPolicy.minimumCenter - ifOpen(.spaces, SidebarWidthPolicy.dividerWidth))
        let first = chosen.lastResized
        let second: WorkspaceSidebars.Sidebar = first == .spaces ? .agenda : .spaces
        let firstMinimum = ifOpen(first, SidebarWidthPolicy.range(first).lowerBound)
        let secondMinimum = ifOpen(second, SidebarWidthPolicy.range(second).lowerBound)
        var firstWidth = ifOpen(first, chosen[first])
        var secondWidth = ifOpen(second, chosen[second])
        if room < firstMinimum + secondMinimum {
            let scale = room / (firstMinimum + secondMinimum)
            firstWidth = (firstMinimum * scale).rounded(.down)
            secondWidth = (secondMinimum * scale).rounded(.down)
        } else if firstWidth + secondWidth > room {
            secondWidth = max(secondMinimum, (room - firstWidth).rounded(.down))
            firstWidth = min(firstWidth, (room - secondWidth).rounded(.down))
        }
        return first == .spaces ? (firstWidth, secondWidth) : (secondWidth, firstWidth)
    }
}

/// Keeps the pushes and pops of the resize cursor in pairs, whatever order hover and drag end in.
public struct ResizeCursorBalance: Equatable, Sendable {
    public enum Change: Sendable {
        case push
        case pop
    }

    public private(set) var isPushed = false

    public init() {}

    /// What to do to the cursor stack now, if anything.
    public mutating func update(isHovering: Bool, isDragging: Bool) -> Change? {
        let isWanted = isHovering || isDragging
        guard isWanted != isPushed else { return nil }
        isPushed = isWanted
        return isWanted ? .push : .pop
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
