import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// Feed-like content for the macOS harness: the six messages the JND-132 layout probe used to
/// reproduce the Desk 1.5.2 overlap, and one message holding every link form Desk must open.
enum FeedFixtures {
    static let messages: [String] = [
        "I wrote the plan to /Users/demo/scratch/plan.md and the review to [the HTML review](file:///Users/demo/Demo Notes/review.html). " + String(repeating: "The Feed column widens when the Agenda rail closes, so every line must reflow to the new width. ", count: 6),
        "## Summary\n\n- First item that is long enough to wrap across more than one line at the narrow width of the column\n- Second item with `inline code` and **bold** text that also wraps when narrow\n\n" + String(repeating: "Another paragraph of reasonably long assistant prose. ", count: 9),
        "Short reply.",
        "```\nlet x = 1\nlet y = 2\n```\n\n" + String(repeating: "After the code block comes more text to wrap. ", count: 12),
        String(repeating: "A long single paragraph that keeps going and going so it wraps many times. ", count: 14),
        "See https://example.com/docs and /Users/demo/Code/app/Feed.swift:42 for details. " + String(repeating: "Filler words. ", count: 30),
    ]

    /// Every link form Desk opens in its own viewer, plus two schemes it must drop.
    static let linkMessage = "Plan in [vault plan](file:///Users/demo/01 JN VAULT/Plan Notes/plan.md), "
        + "review in [html review](file:///Users/demo/Demo%20Notes/review.html), "
        + "code at [feed source](file:///Users/demo/Code/app/Feed.swift#L10-L20). "
        + "Bare paths /Users/demo/scratch/notes.md and /Users/demo/scratch/report.html here. "
        + "Web [docs](https://example.com/docs). "
        + "Blocked [script link](javascript:alert) and [custom app](deskevil://open/thing). "
        + "Plain words for drag selection come last in this message."

    struct ExpectedLink {
        let label: String
        let scheme: String
        /// The decoded file path for `file://` links.
        let path: String?
        let fragment: String?
        /// Desk opens it (file preview or browser); false means it must be dropped.
        let routable: Bool
    }

    static let expectedLinks: [ExpectedLink] = [
        ExpectedLink(label: "vault plan", scheme: "file", path: "/Users/demo/01 JN VAULT/Plan Notes/plan.md", fragment: nil, routable: true),
        ExpectedLink(label: "html review", scheme: "file", path: "/Users/demo/Demo Notes/review.html", fragment: nil, routable: true),
        ExpectedLink(label: "feed source", scheme: "file", path: "/Users/demo/Code/app/Feed.swift", fragment: "L10-L20", routable: true),
        ExpectedLink(label: "notes.md", scheme: "file", path: "/Users/demo/scratch/notes.md", fragment: nil, routable: true),
        ExpectedLink(label: "report.html", scheme: "file", path: "/Users/demo/scratch/report.html", fragment: nil, routable: true),
        ExpectedLink(label: "docs", scheme: "https", path: nil, fragment: nil, routable: true),
        ExpectedLink(label: "script link", scheme: "javascript", path: nil, fragment: nil, routable: false),
        ExpectedLink(label: "custom app", scheme: "deskevil", path: nil, fragment: nil, routable: false),
    ]

    /// The `.link` runs in `text`, keyed by their visible label.
    static func links(in text: NSAttributedString) -> [String: (range: NSRange, value: Any)] {
        var found: [String: (range: NSRange, value: Any)] = [:]
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let value else { return }
            let label = (text.string as NSString).substring(with: range)
            found[label] = (range, value)
        }
        return found
    }

    /// Checks a native `.link` value against the expectation, as Desk's link rules read it.
    static func assertLink(_ value: Any, matches expected: ExpectedLink, file: StaticString = #filePath, line: UInt = #line) {
        guard let url = FeedSelectableLinkRules.url(fromLinkAttribute: value) else {
            return XCTFail("\(expected.label): link attribute \(value) is not a URL", file: file, line: line)
        }
        XCTAssertEqual(url.scheme?.lowercased(), expected.scheme, "\(expected.label) scheme", file: file, line: line)
        if let path = expected.path {
            XCTAssertEqual(url.path, path, "\(expected.label) path", file: file, line: line)
        }
        XCTAssertEqual(url.fragment, expected.fragment, "\(expected.label) fragment", file: file, line: line)
        XCTAssertEqual(
            FeedSelectableLinkRules.routableURL(fromLinkAttribute: value) != nil,
            expected.routable,
            "\(expected.label) routable",
            file: file,
            line: line
        )
    }
}

/// The Feed column: message bubbles in a scroll view, beside the Agenda rail's lane while the rail is open,
/// placed by the app's own `MacEdgeSlideLayout`.
struct FeedColumnView: View {
    let messages: [String]
    let rail: RailState
    let openURL: OpenURLAction

    var body: some View {
        MacEdgeSlideLayout(
            edge: .trailing,
            panelWidth: rail.width,
            progress: rail.reservesLane ? 1 : 0
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, text in
                        FeedBubble(text: text).equatable()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
            }
            Color.clear
        }
        .environment(\.openURL, openURL)
    }
}

@MainActor @Observable
final class RailState {
    var reservesLane = true
    var width = CGFloat(SidebarSlidePolicy.agendaRailWidth)
}

/// The Feed column inside the app's width hold, nested as in `MacWorkspaceView`, with the rail closed.
struct HeldFeedColumnView: View {
    let messages: [String]
    let drag: DragState
    let openURL: OpenURLAction

    var body: some View {
        MacFeedWidthHold(isDividerMoving: drag.isDividerMoving, isVisible: true) {
            FeedColumnView(messages: messages, rail: drag.rail, openURL: openURL)
        }
    }
}

@MainActor @Observable
final class DragState {
    var isDividerMoving = false
    let rail = RailState()

    init() {
        rail.reservesLane = false
    }
}

/// A settled Feed message: an `Equatable` row (as the Feed's rows are), so SwiftUI only re-proposes
/// sizes when the column width changes and never rebuilds the text view.
struct FeedBubble: View, Equatable {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MacSelectableRichTextView(text: text, isLocal: false, fontSize: 13.5, foregroundColor: .labelColor, isDark: false)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One message at a fixed width, for link and selection gestures.
struct SingleMessageView: View {
    let text: String
    let isLocal: Bool
    let openURL: OpenURLAction

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacSelectableRichTextView(text: text, isLocal: isLocal, fontSize: 13.5, foregroundColor: .labelColor, isDark: false)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 720, height: 600, alignment: .topLeading)
        .environment(\.openURL, openURL)
    }
}
