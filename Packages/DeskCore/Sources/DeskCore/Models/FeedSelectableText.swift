import Foundation

// MARK: - Desk 1.5.3 (JND-132): rules for the native selectable Feed text views
//
// Desk 1.5.2 (JND-129) moved settled Feed text from SwiftUI `Text` into one native text view per
// message (`MacSelectableRichTextView` on macOS, `IOSSelectableRichTextView` on iOS) so selection
// spans lines. The views live in the app targets; every decision they make lives here so
// `swift test` can pin it:
// - links are built exactly as the pre-1.5.2 `Text` path built them, and a clicked or tapped link
//   is turned back into a URL for Desk's own link handler (`DeskStore.openFileLink`);
// - releasing the mouse copies a new selection, never a link click;
// - SwiftUI sizing measures at the width it proposes and re-measures on every new width, so text
//   reflows when the Feed column widens or narrows (Agenda rail closed or opened);
// - the Feed takes back the Agenda rail's lane only after the rail has slid away.

/// Link rules shared by the macOS and iOS selectable Feed text views.
public enum FeedSelectableLinkRules {
    /// Parses one inline markdown piece (heading, paragraph or list item) the way the pre-1.5.2 Feed
    /// `Text` path did (`MacInlineMarkdownCache` / `IOSInlineMarkdownCache`):
    /// `FileLinkParser.prepareInlineMarkdown` runs first, so `[label](file:///path with spaces.md)`
    /// stays a link and bare `/Users/...` file paths become links. Returns nil when the markdown
    /// parser rejects the text; callers then show it plain.
    public static func inlineAttributedString(_ value: String) -> AttributedString? {
        try? AttributedString(
            markdown: FileLinkParser.prepareInlineMarkdown(value),
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )
    }

    /// The URL behind a native `.link` attribute value, as AppKit's `textView(_:clickedOnLink:at:)`
    /// or UIKit's text item hands it over (`URL`, `NSURL` or `String`). Nil when it is not a link.
    public static func url(fromLinkAttribute value: Any?) -> URL? {
        switch value {
        case let url as URL:
            return url
        case let string as String:
            return url(fromLinkString: string)
        default:
            return nil
        }
    }

    /// The URL to hand to the SwiftUI `openURL` action for a clicked or tapped native link: only a
    /// local file Desk can preview or a web, mail or phone link (`FileLinkRouter`). Anything else
    /// (`javascript:`, custom app schemes, `file://` on another host) is dropped here, so a view whose
    /// environment still has the system's default action can never launch it.
    public static func routableURL(fromLinkAttribute value: Any?) -> URL? {
        guard let url = url(fromLinkAttribute: value) else { return nil }
        switch FileLinkRouter.classify(url) {
        case .openFilePreview, .openExternalInBrowser:
            return url
        case .unsupported:
            return nil
        }
    }

    static func url(fromLinkString raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") {
            guard let normalized = FileLinkParser.normalizeLocalPathString(trimmed),
                  let fileURL = FileLinkParser.fileURL(forLocalPath: normalized.path)
            else { return nil }
            guard let fragment = normalized.fragment else { return fileURL }
            var components = URLComponents(url: fileURL, resolvingAgainstBaseURL: false)
            components?.fragment = fragment
            return components?.url ?? fileURL
        }
        if trimmed.lowercased().hasPrefix("file://"), trimmed.contains(" ") {
            return URL(string: trimmed.replacingOccurrences(of: " ", with: "%20"))
        }
        guard let url = URL(string: trimmed), url.scheme != nil else { return nil }
        return url
    }
}

/// A text selection as a plain value (`NSRange` location and length).
public struct FeedTextSelection: Equatable, Sendable {
    public let location: Int
    public let length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}

/// One mouse gesture in the macOS selectable Feed text view, from mouse down to release.
///
/// Claude-CLI-style auto-copy (Desk 1.5.2): releasing the mouse copies the selection the gesture
/// made. A link click never copies, and a click that leaves the selection as it was (or empty)
/// never copies. `end` answers true at most once per gesture, so the two places AppKit can report
/// the release (after `mouseDown`'s own tracking loop returns, or a separate `mouseUp`) never copy
/// twice.
public struct FeedSelectionGesture: Equatable, Sendable {
    private var selectionAtStart: FeedTextSelection?
    private var didActivateLink = false
    public private(set) var isActive = false

    public init() {}

    public mutating func begin(selection: FeedTextSelection) {
        selectionAtStart = selection
        didActivateLink = false
        isActive = true
    }

    /// The gesture clicked a link; Desk's link handler opened it, so the release must not copy.
    public mutating func noteLinkActivated() {
        guard isActive else { return }
        didActivateLink = true
    }

    /// Ends the gesture and reports whether to copy `selection`. Later calls return false until the
    /// next `begin`.
    public mutating func end(selection: FeedTextSelection) -> Bool {
        guard isActive else { return false }
        isActive = false
        return Self.shouldCopy(
            selectionBefore: selectionAtStart,
            selectionAfter: selection,
            didActivateLink: didActivateLink
        )
    }

    public static func shouldCopy(
        selectionBefore: FeedTextSelection?,
        selectionAfter: FeedTextSelection,
        didActivateLink: Bool
    ) -> Bool {
        guard !didActivateLink, selectionAfter.length > 0 else { return false }
        return selectionBefore != selectionAfter
    }
}

/// A measured text size in points.
public struct FeedTextSize: Equatable, Sendable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// How the selectable Feed text views answer SwiftUI's `sizeThatFits`.
///
/// 1.5.2 laid text out in the visible text view's own container at whatever width SwiftUI was
/// probing, and its `intrinsicContentSize` laid it out again at the view's old width. The view's
/// drawn text and the height SwiftUI gave the row could then disagree after the Feed column changed
/// width, and AppKit text views draw outside their frame, so lines overlapped the next row. The
/// fixed views measure on a separate layout copy, never touch the visible layout while measuring,
/// and lay the visible text out at the frame width SwiftUI sets, which is never narrower than the
/// measured width.
public enum FeedSelectableTextSizing {
    /// Points taken off the proposed width before measuring. SwiftUI snaps the frame it sets to
    /// device pixels, so the visible text view can end up a fraction of a point narrower than the
    /// proposal; measuring a little narrower than any such frame means the visible text never needs
    /// more lines than the height SwiftUI reserved.
    public static let pixelSnapMargin: Double = 1

    /// The width to measure the text at for a SwiftUI width proposal: the whole points of the
    /// proposal less `pixelSnapMargin`, at least 1. Nil (unconstrained: the ideal, unwrapped width)
    /// for a nil or infinite proposal.
    public static func measurementWidth(forProposedWidth proposed: Double?) -> Double? {
        guard let proposed, proposed.isFinite else { return nil }
        return max(1, proposed.rounded(.down) - pixelSnapMargin)
    }

    /// The size reported to SwiftUI: the proposed width when there is one, otherwise the used width;
    /// heights round up to whole points so the last line is never cut. A zero or negative proposal
    /// reports a width of 1.
    public static func reportedSize(proposedWidth: Double?, used: FeedTextSize) -> FeedTextSize {
        let width: Double
        if let proposedWidth, proposedWidth.isFinite {
            width = max(1, proposedWidth)
        } else {
            width = max(1, used.width.rounded(.up))
        }
        return FeedTextSize(width: width, height: max(0, used.height).rounded(.up))
    }
}

/// Measured sizes of one Feed message by layout width.
///
/// Keyed by the exact width: a width SwiftUI has not asked about before (the Feed column widening
/// when the Agenda rail closes, or narrowing when it opens) always re-measures. New text clears the
/// cache. A handful of widths is kept so switching back and forth does not lay the text out again.
public struct FeedTextHeightCache: Sendable {
    public let capacity: Int
    private var contentVersion: Int?
    private var entries: [(width: Double?, size: FeedTextSize)] = []

    public init(capacity: Int = 4) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }

    /// The size of the text at `contentVersion` laid out at `width` (nil: unconstrained), calling
    /// `measure` only when this text has not been measured at this width yet.
    public mutating func size(
        contentVersion: Int,
        width: Double?,
        measure: (Double?) -> FeedTextSize
    ) -> FeedTextSize {
        if self.contentVersion != contentVersion {
            self.contentVersion = contentVersion
            entries.removeAll(keepingCapacity: true)
        }
        if let hit = entries.first(where: { $0.width == width }) {
            return hit.size
        }
        let measured = measure(width)
        entries.append((width: width, size: measured))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        return measured
    }
}

/// When the macOS Feed gives the Agenda rail its lane and when it takes the lane back.
///
/// The rail slides over the Feed's trailing edge and the Feed keeps a 305 pt trailing inset while the
/// rail is open, so no Feed text sits under it. Opening reserves the lane at once (the rail then
/// slides into empty space). Closing must not release the lane until the slide has finished: the
/// native Feed text views would otherwise widen under the still-visible rail for the whole slide.
public enum AgendaRailLanePolicy {
    /// The rail (304 pt) plus its 1 pt hairline.
    public static let laneWidth: Double = 305
    /// Duration of the rail's slide in and out (`.easeOut(duration:)`).
    public static let slideDuration: Double = 0.16
    /// Margin after the slide before the Feed takes the lane back.
    public static let releaseMargin: Double = 0.03

    /// Seconds to wait before the Feed's lane follows the rail's new state.
    public static func laneChangeDelay(railExpanded: Bool) -> Double {
        railExpanded ? 0 : slideDuration + releaseMargin
    }

    /// Whether the Feed keeps the rail's lane: while the rail is open, and after it closes until its
    /// slide-out has finished. Read straight from the rail flag, so opening reserves the lane in the
    /// same frame and closing never drops it a frame early.
    public static func feedReservesLane(railExpanded: Bool, slideOutFinished: Bool) -> Bool {
        railExpanded || !slideOutFinished
    }

    /// The Feed's trailing inset for the current lane state.
    public static func feedTrailingInset(reservesLane: Bool) -> Double {
        reservesLane ? laneWidth : 0
    }
}

/// The width the macOS Feed uses while a divider or the window edge is dragged.
///
/// Each new width lays out every message again, so the Feed keeps the width it had and takes the lane's
/// once the drag ends. It can not keep a width the lane no longer has room for: the ends of the lines
/// would be cut off. It then steps below the lane's width, with room for the next part of the drag.
public struct FeedWidthHold: Equatable, Sendable {
    /// How far below a narrowing lane the Feed goes at once.
    public static let narrowingStep: Double = 48

    private var held: Double?

    public init() {}

    /// The Feed's width for its lane's current width. Asking again with the same values changes nothing.
    /// A Feed that is not visible has no text to cut off and just waits for the end of the drag.
    public mutating func width(lane: Double, isResizing: Bool, isVisible: Bool) -> Double {
        let width: Double
        if let held, isResizing, held <= lane || !isVisible {
            width = held
        } else if held != nil, isResizing {
            width = max(1, lane - Self.narrowingStep)
        } else {
            width = lane
        }
        held = width
        return width
    }
}
