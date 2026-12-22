import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// The Desk 1.5.2 link break on iPhone (JND-132): the native Feed text view parsed markdown without
/// Desk's `file://` preparation, so vault paths with spaces and bare paths were not links at all.
/// These tests host the real `IOSSelectableRichTextView` and read the links its `UITextView` holds.
@MainActor
final class IOSLinkAttributeTests: XCTestCase {
    func testEveryLinkFormIsATappableLinkAttribute() throws {
        let hosted = HostedController(SingleMessageView(text: LinkFixtures.message, isLocal: false, openURL: LinkRecorder().action))
        defer { hosted.close() }
        XCTAssertEqual(hosted.textViews.count, 1, "expected one text view")
        let textView = try XCTUnwrap(hosted.textViews.first)
        let links = LinkFixtures.links(in: textView.attributedText)

        for expected in LinkFixtures.expected {
            guard let url = links[expected.label] else {
                XCTFail("\(expected.label) is not a link; links found: \(links.keys.sorted())")
                continue
            }
            LinkFixtures.assertLink(url, matches: expected)
        }
        XCTAssertEqual(links.count, LinkFixtures.expected.count, "unexpected links: \(links.keys.sorted())")
        XCTAssertNotNil(textView.linkTextAttributes[.foregroundColor], "links are drawn in the link colour")
    }

    func testPlainTextKeepsNativeSelectionAndCopiesThroughTheDeskClipboard() throws {
        DeskIOSClipboard.reset()
        let hosted = HostedController(SingleMessageView(text: LinkFixtures.message, isLocal: true, openURL: LinkRecorder().action))
        defer { hosted.close() }
        let textView = try XCTUnwrap(hosted.textViews.first)
        XCTAssertTrue(textView.isSelectable, "native word and sentence selection stays on")
        XCTAssertFalse(textView.isEditable)

        let target = (textView.text as NSString).range(of: "Plain words")
        XCTAssertNotEqual(target.location, NSNotFound)
        textView.selectedRange = target
        XCTAssertEqual(textView.selectedRange, target, "a plain-text selection holds")
        textView.copy(nil)
        XCTAssertEqual(DeskIOSClipboard.copies, [DeskIOSClipboard.Copy(text: "Plain words", isLocal: true)])
    }
}
