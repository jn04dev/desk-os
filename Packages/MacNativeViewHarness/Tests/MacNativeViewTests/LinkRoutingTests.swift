import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The Desk 1.5.2 link break (JND-132): the native Feed text view built links without Desk's
/// `file://` preparation and let AppKit open them in another app. These tests click real links in a
/// hosted `MacSelectableRichTextView` and check they reach Desk's `openURL` action and nothing else.
@MainActor
final class LinkRoutingTests: XCTestCase {
    func testEveryLinkFormIsAClickableLinkAttribute() throws {
        let hosted = Self.host(recorder: LinkRecorder())
        defer { hosted.close() }
        let textView = try Self.onlyTextView(in: hosted)
        let links = FeedFixtures.links(in: textView.attributedString())

        for expected in FeedFixtures.expectedLinks {
            guard let link = links[expected.label] else {
                XCTFail("\(expected.label) is not a link; links found: \(links.keys.sorted())")
                continue
            }
            FeedFixtures.assertLink(link.value, matches: expected)
        }
        XCTAssertEqual(links.count, FeedFixtures.expectedLinks.count, "unexpected links: \(links.keys.sorted())")
    }

    func testClickingLinksRoutesOnlyToDesksOpenURLActionAndNeverAutoCopies() throws {
        DeskMacClipboard.reset()
        let recorder = LinkRecorder()
        let hosted = Self.host(recorder: recorder)
        defer { hosted.close() }
        let textView = try Self.onlyTextView(in: hosted)
        let links = FeedFixtures.links(in: textView.attributedString())

        for expected in FeedFixtures.expectedLinks {
            guard let link = links[expected.label] else {
                XCTFail("\(expected.label) is not a link")
                continue
            }
            let before = recorder.urls.count
            let middle = link.range.location + link.range.length / 2
            MacHarness.click(textView, at: MacHarness.windowPoint(ofCharacterAt: middle, in: textView))
            MacHarness.settle(hosted.host, minimum: 0.05)

            if expected.routable {
                XCTAssertEqual(recorder.urls.count, before + 1, "clicking \(expected.label) must reach Desk's openURL action once")
                if let opened = recorder.urls.last, recorder.urls.count == before + 1 {
                    FeedFixtures.assertLink(opened, matches: expected)
                }
            } else {
                XCTAssertEqual(recorder.urls.count, before, "\(expected.label) (\(expected.scheme):) must be dropped, never opened")
            }
        }
        XCTAssertEqual(DeskMacClipboard.copies, [], "a link click must never auto-copy")
    }

    /// AppKit hands a link to `NSWorkspace` (another app) whenever the delegate returns false, so the
    /// view must claim every link, routable or not.
    func testDelegateClaimsEveryLinkSoAppKitNeverOpensOne() throws {
        let recorder = LinkRecorder()
        let hosted = Self.host(recorder: recorder)
        defer { hosted.close() }
        let textView = try Self.onlyTextView(in: hosted)
        let links = FeedFixtures.links(in: textView.attributedString())
        guard let delegate = textView.delegate else {
            return XCTFail("the Feed text view has no delegate, so AppKit opens links itself")
        }

        for expected in FeedFixtures.expectedLinks {
            guard let link = links[expected.label] else {
                XCTFail("\(expected.label) is not a link")
                continue
            }
            let handled = delegate.textView?(textView, clickedOnLink: link.value, at: link.range.location) ?? false
            XCTAssertTrue(handled, "\(expected.label): the delegate must handle the click so AppKit never opens it")
        }
        XCTAssertEqual(recorder.urls.count, FeedFixtures.expectedLinks.filter(\.routable).count)
        XCTAssertFalse(recorder.urls.contains { ["javascript", "deskevil"].contains($0.scheme?.lowercased() ?? "") })
    }

    // MARK: - Helpers

    static func host(recorder: LinkRecorder, isLocal: Bool = false) -> HostedWindow<SingleMessageView> {
        HostedWindow(
            SingleMessageView(text: FeedFixtures.linkMessage, isLocal: isLocal, openURL: recorder.action),
            size: NSSize(width: 720, height: 600)
        )
    }

    static func onlyTextView(in hosted: HostedWindow<SingleMessageView>, line: UInt = #line) throws -> NSTextView {
        let views = hosted.textViews
        XCTAssertEqual(views.count, 1, "expected one text view", line: line)
        return try XCTUnwrap(views.first, "the hosted message has no text view", line: line)
    }
}
