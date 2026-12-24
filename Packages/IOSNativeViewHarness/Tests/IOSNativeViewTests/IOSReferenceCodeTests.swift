import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// Desk 1.5.5 (JND-144): Clickable Linear / project reference codes on iOS.
/// Verifies non-underlined monospaced styling, tap activation without interfering with links
/// or text selection, and zero false positives on links or fenced code blocks.
@MainActor
final class IOSReferenceCodeTests: XCTestCase {
    private static let message =
        "Review JND-143 and `PAT-42` alongside J-029. "
        + "Keep [JND-999](https://linear.app/team/issue/JND-999) as a link and ignore UTF-8 / SHA-256.\n\n"
        + "```\nlet ignored = \"JND-888\"\n```\n\n"
        + "Plain words at the end."

    func testReferenceCodesAreStyledDistinctlyWithoutUnderlineAndSkipLinksAndCodeBlocks() throws {
        FeedFinishedTextStore.shared.removeAll()
        let hosted = HostedController(
            ReferenceCodeMessageView(text: Self.message, openURL: LinkRecorder().action, onReferenceCodeTapped: { _ in })
        )
        defer { hosted.close() }
        let textView = try XCTUnwrap(hosted.textViews.first)
        let attributed = try XCTUnwrap(textView.attributedText)

        var foundCodes: [String: NSRange] = [:]
        attributed.enumerateAttribute(
            IOSSelectableRichTextView.SelectableTextView.referenceCodeAttributeKey,
            in: NSRange(location: 0, length: attributed.length)
        ) { value, range, _ in
            guard let code = value as? String else { return }
            foundCodes[code] = range
            XCTAssertNil(attributed.attribute(.underlineStyle, at: range.location, effectiveRange: nil), "\(code) must not be underlined")
            XCTAssertNil(attributed.attribute(.link, at: range.location, effectiveRange: nil), "\(code) must not use .link")
            XCTAssertNotNil(attributed.attribute(.backgroundColor, at: range.location, effectiveRange: nil), "\(code) needs subtle tinted background")
            let font = attributed.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
            XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true, "\(code) should use monospaced font")
        }

        XCTAssertEqual(Set(foundCodes.keys), Set(["JND-143", "PAT-42", "J-029"]))
        XCTAssertNil(foundCodes["JND-999"], "markdown link JND-999 must remain a link")
        XCTAssertNil(foundCodes["JND-888"], "fenced code block must not become a clickable chip")

        let links = LinkFixtures.links(in: attributed)
        XCTAssertNotNil(links["JND-999"], "markdown link JND-999 must stay a tappable link")
    }

    func testTappingReferenceCodeInvokesCallbackWithoutAffectingSelectionOrLinks() throws {
        FeedFinishedTextStore.shared.removeAll()
        DeskIOSClipboard.reset()
        let recorder = LinkRecorder()
        var tappedCodes: [String] = []
        let hosted = HostedController(
            ReferenceCodeMessageView(
                text: Self.message,
                openURL: recorder.action,
                onReferenceCodeTapped: { tappedCodes.append($0) }
            )
        )
        defer { hosted.close() }

        let textView = try XCTUnwrap(hosted.textViews.first as? IOSSelectableRichTextView.SelectableTextView)
        // Ensure tap recognizer does not cancel touches in UITextView (preserves selection handles and link taps).
        let refRecognizers = (textView.gestureRecognizers ?? []).compactMap { $0 as? UITapGestureRecognizer }
            .filter { $0.delegate === textView }
        XCTAssertEqual(refRecognizers.count, 1)
        XCTAssertFalse(try XCTUnwrap(refRecognizers.first).cancelsTouchesInView)

        let nsText = (textView.text ?? "") as NSString
        for code in ["JND-143", "PAT-42", "J-029"] {
            let range = nsText.range(of: code)
            XCTAssertNotEqual(range.location, NSNotFound)
            let point = try characterCenter(at: range.location + range.length / 2, in: textView)
            XCTAssertTrue(textView.handleReferenceCodeTap(at: point), "tap on \(code) should activate")
        }
        XCTAssertEqual(tappedCodes, ["JND-143", "PAT-42", "J-029"])
        XCTAssertEqual(recorder.urls, [], "tapping a reference code must never trigger openURL")
        XCTAssertEqual(DeskIOSClipboard.copies, [], "tapping a reference code must never copy")

        // Tapping a markdown link or plain words must not activate reference code callback.
        let linkRange = nsText.range(of: "JND-999")
        XCTAssertFalse(textView.handleReferenceCodeTap(at: try characterCenter(at: linkRange.location + 2, in: textView)))
        let plainRange = nsText.range(of: "Plain words")
        XCTAssertFalse(textView.handleReferenceCodeTap(at: try characterCenter(at: plainRange.location + 2, in: textView)))
        XCTAssertEqual(tappedCodes, ["JND-143", "PAT-42", "J-029"])

        // When text is selected, tapping does not fire the reference code callback.
        let codeRange = nsText.range(of: "JND-143")
        textView.selectedRange = plainRange
        XCTAssertFalse(textView.handleReferenceCodeTap(at: try characterCenter(at: codeRange.location + 2, in: textView)))
        XCTAssertEqual(tappedCodes, ["JND-143", "PAT-42", "J-029"])
    }

    private func characterCenter(at offset: Int, in textView: UITextView) throws -> CGPoint {
        let start = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: offset))
        let end = try XCTUnwrap(textView.position(from: start, offset: 1))
        let range = try XCTUnwrap(textView.textRange(from: start, to: end))
        let rect = textView.firstRect(for: range)
        return CGPoint(x: rect.midX, y: rect.midY)
    }
}

private struct ReferenceCodeMessageView: View {
    let text: String
    let openURL: OpenURLAction
    let onReferenceCodeTapped: (String) -> Void

    var body: some View {
        ScrollView {
            IOSSelectableRichTextView(
                text: text,
                isLocal: false,
                fontSize: 15,
                foregroundColor: .label,
                isDark: false,
                onReferenceCodeTapped: onReferenceCodeTapped
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
        }
        .environment(\.openURL, openURL)
    }
}
