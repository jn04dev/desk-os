import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// Desk 1.5.5 (JND-144): Feed link drag-out to Safari and clickable project reference codes
/// in the real hosted `MacSelectableRichTextView`.
@MainActor
final class LinkDragAndReferenceCodeTests: XCTestCase {
    private static let referenceCodeMessage =
        "Review JND-143 and `PAT-42` alongside J-029. "
        + "Do not steal [JND-999](https://linear.app/team/issue/JND-999) or ignore UTF-8 / SHA-256 / 2026-12-24.\n\n"
        + "```\nlet ignored = \"JND-888\"\n```\n\n"
        + "Plain words after `JND-144` for drag selection."

    func testDraggingRoutableLinkStartsExternalDragWithoutOpeningOrCopying() throws {
        DeskMacClipboard.reset()
        let recorder = LinkRecorder()
        let hosted = LinkRoutingTests.host(recorder: recorder)
        defer { hosted.close() }
        let textView = try XCTUnwrap(
            try LinkRoutingTests.onlyTextView(in: hosted) as? MacSelectableRichTextView.AutoCopyTextView
        )
        let links = FeedFixtures.links(in: textView.attributedString())

        XCTAssertEqual(
            MacSelectableRichTextView.AutoCopyTextView.linkDragOperationMask(for: .outsideApplication),
            .copy
        )
        XCTAssertEqual(
            MacSelectableRichTextView.AutoCopyTextView.linkDragOperationMask(for: .withinApplication),
            []
        )

        var startedDrags: [(url: URL, items: [NSDraggingItem])] = []
        textView.beginLinkDragHandler = { url, items, _ in
            startedDrags.append((url: url, items: items))
            return true
        }

        for label in ["docs", "html review"] {
            let link = try XCTUnwrap(links[label], "\(label) link missing")
            let middle = link.range.location + link.range.length / 2
            let start = MacHarness.windowPoint(ofCharacterAt: middle, in: textView)
            let end = NSPoint(x: start.x + 24, y: start.y - 12)
            MacHarness.drag(textView, from: start, to: end)
        }

        XCTAssertEqual(startedDrags.count, 2, "dragging both routable links must start drag sessions")
        XCTAssertEqual(startedDrags[0].url.absoluteString, "https://example.com/docs")
        XCTAssertEqual(startedDrags[1].url.scheme, "file")
        XCTAssertEqual(startedDrags[1].url.path, "/Users/demo/Demo Notes/review.html")
        for drag in startedDrags {
            let item = try XCTUnwrap(drag.items.first)
            XCTAssertEqual((item.item as? NSURL) as URL?, drag.url)
            XCTAssertGreaterThan(item.draggingFrame.width, 0)
            XCTAssertGreaterThan(item.draggingFrame.height, 0)
        }
        XCTAssertEqual(recorder.urls, [], "dragging a link must not trigger Desk's openURL click handler")
        XCTAssertEqual(DeskMacClipboard.copies, [], "dragging a link must never auto-copy")
    }

    func testBlockedSchemeLinksAreNeverDraggable() throws {
        DeskMacClipboard.reset()
        let recorder = LinkRecorder()
        let hosted = LinkRoutingTests.host(recorder: recorder)
        defer { hosted.close() }
        let textView = try XCTUnwrap(
            try LinkRoutingTests.onlyTextView(in: hosted) as? MacSelectableRichTextView.AutoCopyTextView
        )
        let links = FeedFixtures.links(in: textView.attributedString())

        var dragCount = 0
        textView.beginLinkDragHandler = { _, _, _ in
            dragCount += 1
            return true
        }

        for label in ["script link", "custom app"] {
            let link = try XCTUnwrap(links[label], "\(label) link missing")
            let middle = link.range.location + link.range.length / 2
            let start = MacHarness.windowPoint(ofCharacterAt: middle, in: textView)
            let end = NSPoint(x: start.x + 28, y: start.y)
            MacHarness.drag(textView, from: start, to: end)
        }

        XCTAssertEqual(dragCount, 0, "unsafe schemes must never start a drag session")
        XCTAssertEqual(recorder.urls, [], "unsafe schemes must never open")
        XCTAssertEqual(DeskMacClipboard.copies, [], "dragging blocked links must not auto-copy")
    }

    func testClickingEmptyMarginBesideALinkDoesNotTriggerLinkOrDrag() throws {
        let recorder = LinkRecorder()
        let hosted = HostedWindow(
            SingleMessageView(text: "Open [docs](https://example.com/docs)", isLocal: false, openURL: recorder.action),
            size: NSSize(width: 720, height: 300)
        )
        defer { hosted.close() }
        let textView = try XCTUnwrap(
            try LinkRoutingTests.onlyTextView(in: hosted) as? MacSelectableRichTextView.AutoCopyTextView
        )
        var dragCount = 0
        textView.beginLinkDragHandler = { _, _, _ in
            dragCount += 1
            return true
        }

        let lastChar = (textView.string as NSString).length - 1
        let endOfText = MacHarness.windowPoint(ofCharacterAt: lastChar, in: textView, edge: .trailing)
        let emptyMargin = NSPoint(x: endOfText.x + 80, y: endOfText.y)
        MacHarness.click(textView, at: emptyMargin)
        MacHarness.settle(hosted.host, minimum: 0.05)

        XCTAssertEqual(recorder.urls, [], "clicking empty margin must not open a link")
        XCTAssertEqual(dragCount, 0)
    }

    func testReferenceCodesAreStyledWithoutUnderlineAndNeverStealLinksOrCodeBlocks() throws {
        FeedFinishedTextStore.shared.removeAll()
        let recorder = LinkRecorder()
        let hosted = HostedWindow(
            ReferenceCodeMessageView(text: Self.referenceCodeMessage, openURL: recorder.action, onReferenceCodeTapped: { _ in }),
            size: NSSize(width: 720, height: 600)
        )
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        let attributed = textView.attributedString()

        var foundCodes: [String: NSRange] = [:]
        attributed.enumerateAttribute(
            MacSelectableRichTextView.AutoCopyTextView.referenceCodeAttributeKey,
            in: NSRange(location: 0, length: attributed.length)
        ) { value, range, _ in
            guard let code = value as? String else { return }
            foundCodes[code] = range
            XCTAssertNil(attributed.attribute(.underlineStyle, at: range.location, effectiveRange: nil), "\(code) must not be underlined")
            XCTAssertNil(attributed.attribute(.link, at: range.location, effectiveRange: nil), "\(code) must not use .link")
            XCTAssertNotNil(attributed.attribute(.backgroundColor, at: range.location, effectiveRange: nil), "\(code) needs subtle tinted background")
            let cursor = attributed.attribute(.cursor, at: range.location, effectiveRange: nil) as? NSCursor
            XCTAssertEqual(cursor, NSCursor.pointingHand, "\(code) needs pointing hand cursor")
            let font = attributed.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
            XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true, "\(code) should use monospaced font")
        }

        XCTAssertEqual(Set(foundCodes.keys), Set(["JND-143", "PAT-42", "J-029", "JND-144"]))
        XCTAssertNil(foundCodes["JND-999"], "markdown link containing a code must remain a link")
        XCTAssertNil(foundCodes["JND-888"], "fenced code block must not be turned into a clickable chip")

        let links = FeedFixtures.links(in: attributed)
        XCTAssertNotNil(links["JND-999"], "markdown link JND-999 must stay a clickable .link")
    }

    func testClickingReferenceCodeInvokesCallbackWithoutCopyingAndDraggingSelectsText() throws {
        FeedFinishedTextStore.shared.removeAll()
        DeskMacClipboard.reset()
        let recorder = LinkRecorder()
        var tappedCodes: [String] = []
        let hosted = HostedWindow(
            ReferenceCodeMessageView(
                text: Self.referenceCodeMessage,
                openURL: recorder.action,
                onReferenceCodeTapped: { tappedCodes.append($0) }
            ),
            size: NSSize(width: 720, height: 600)
        )
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        let nsText = textView.string as NSString

        // Single-click plain code and backticked code
        for code in ["JND-143", "PAT-42", "J-029"] {
            let range = nsText.range(of: code)
            XCTAssertNotEqual(range.location, NSNotFound)
            let point = MacHarness.windowPoint(ofCharacterAt: range.location + range.length / 2, in: textView)
            MacHarness.click(textView, at: point)
        }
        XCTAssertEqual(tappedCodes, ["JND-143", "PAT-42", "J-029"])
        XCTAssertEqual(recorder.urls, [], "clicking a reference code must never open a URL")
        XCTAssertEqual(DeskMacClipboard.copies, [], "clicking a reference code must never auto-copy")

        // Dragging across text starting ON a reference code still selects and auto-copies cleanly
        let dragRange = nsText.range(of: "JND-144 for drag selection")
        XCTAssertNotEqual(dragRange.location, NSNotFound)
        let start = MacHarness.windowPoint(ofCharacterAt: dragRange.location, in: textView, edge: .leading)
        let end = MacHarness.windowPoint(ofCharacterAt: NSMaxRange(dragRange) - 1, in: textView, edge: .trailing)
        MacHarness.drag(textView, from: start, to: end)

        XCTAssertEqual(tappedCodes, ["JND-143", "PAT-42", "J-029"], "dragging from a reference code must not trigger tap callback")
        XCTAssertEqual(DeskMacClipboard.copies.count, 1)
        XCTAssertEqual(DeskMacClipboard.copies.first?.text, "JND-144 for drag selection")

        // Shift-click and Control-click on a reference code or link must not activate it.
        let window = try XCTUnwrap(textView.window)
        let codeRange = nsText.range(of: "JND-143")
        let codePoint = MacHarness.windowPoint(ofCharacterAt: codeRange.location + 2, in: textView)
        for modifier in [NSEvent.ModifierFlags.shift, NSEvent.ModifierFlags.control] {
            let down = try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: codePoint,
                modifierFlags: modifier,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 9001,
                clickCount: 1,
                pressure: 1
            ))
            let up = try XCTUnwrap(NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: codePoint,
                modifierFlags: modifier,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 9002,
                clickCount: 1,
                pressure: 0
            ))
            NSApp.postEvent(up, atStart: false)
            textView.mouseDown(with: down)
        }
        XCTAssertEqual(tappedCodes, ["JND-143", "PAT-42", "J-029"], "modified clicks must not trigger reference code tap")
    }
}

private struct ReferenceCodeMessageView: View {
    let text: String
    let openURL: OpenURLAction
    let onReferenceCodeTapped: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacSelectableRichTextView(
                text: text,
                isLocal: false,
                fontSize: 13.5,
                foregroundColor: .labelColor,
                isDark: false,
                onReferenceCodeTapped: onReferenceCodeTapped
            )
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 720, height: 600, alignment: .topLeading)
        .environment(\.openURL, openURL)
    }
}
