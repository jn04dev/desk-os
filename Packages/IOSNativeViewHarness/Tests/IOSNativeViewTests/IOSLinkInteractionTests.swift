import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// Link taps and the long-press link menu. UIKit's own Open Link cannot open `file://` URLs, so the
/// view's `UITextViewDelegate` must route every link tap and the menu's Open to Desk's `openURL`
/// action. UIKit has no public way to build a `UITextItem`, so these tests run the coordinator
/// methods the delegate methods hand each link to (`linkPrimaryAction(for:)`, `linkMenu(for:)`); a
/// DeskCore source guard pins that hand-off.
@MainActor
final class IOSLinkInteractionTests: XCTestCase {
    private func hostedCoordinator(
        recorder: LinkRecorder,
        isLocal: Bool = false
    ) throws -> (HostedController<SingleMessageView>, UITextView, IOSSelectableRichTextView.Coordinator) {
        let hosted = HostedController(SingleMessageView(text: LinkFixtures.message, isLocal: isLocal, openURL: recorder.action))
        let textView = try XCTUnwrap(hosted.textViews.first, "expected one text view")
        let coordinator = try XCTUnwrap(
            textView.delegate as? IOSSelectableRichTextView.Coordinator,
            "the Feed text view's delegate must be the view's coordinator"
        )
        return (hosted, textView, coordinator)
    }

    func testDelegateInterceptsLinkTapsAndLongPresses() throws {
        let (hosted, textView, _) = try hostedCoordinator(recorder: LinkRecorder())
        defer { hosted.close() }
        let delegate = try XCTUnwrap(textView.delegate)
        XCTAssertTrue(delegate.responds(to: #selector(UITextViewDelegate.textView(_:primaryActionFor:defaultAction:))))
        XCTAssertTrue(delegate.responds(to: #selector(UITextViewDelegate.textView(_:menuConfigurationFor:defaultMenu:))))
    }

    func testTappingALinkRunsDesksOpenURLActionAndDropsOtherSchemes() throws {
        let recorder = LinkRecorder()
        let (hosted, textView, coordinator) = try hostedCoordinator(recorder: recorder)
        defer { hosted.close() }
        let links = LinkFixtures.links(in: textView.attributedText)

        for expected in LinkFixtures.expected {
            let url = try XCTUnwrap(links[expected.label], "\(expected.label) is not a link")
            let before = recorder.urls.count
            coordinator.linkPrimaryAction(for: url).performWithSender(nil, target: nil)
            if expected.routable {
                XCTAssertEqual(recorder.urls.count, before + 1, "tapping \(expected.label) must reach Desk's openURL action once")
                if recorder.urls.count == before + 1, let opened = recorder.urls.last {
                    LinkFixtures.assertLink(opened, matches: expected)
                }
            } else {
                XCTAssertEqual(recorder.urls.count, before, "\(expected.label) (\(expected.scheme):) must be dropped, never opened")
            }
        }
    }

    func testLongPressMenuOffersOpenAndCopyLinkOnlyForRoutableLinks() throws {
        DeskIOSClipboard.reset()
        let recorder = LinkRecorder()
        let (hosted, textView, coordinator) = try hostedCoordinator(recorder: recorder, isLocal: true)
        defer { hosted.close() }
        let links = LinkFixtures.links(in: textView.attributedText)

        for expected in LinkFixtures.expected {
            let url = try XCTUnwrap(links[expected.label], "\(expected.label) is not a link")
            let actions = coordinator.linkMenu(for: url).children.compactMap { $0 as? UIAction }
            let titles = actions.map(\.title)
            if expected.routable {
                XCTAssertEqual(titles, ["Open", "Copy Link"], "\(expected.label) menu")
                let before = recorder.urls.count
                actions.first { $0.title == "Open" }?.performWithSender(nil, target: nil)
                XCTAssertEqual(recorder.urls.count, before + 1, "Open on \(expected.label) must reach Desk's openURL action")
            } else {
                XCTAssertEqual(titles, ["Copy Link"], "\(expected.label) menu must not offer Open")
            }
            DeskIOSClipboard.reset()
            actions.first { $0.title == "Copy Link" }?.performWithSender(nil, target: nil)
            XCTAssertEqual(
                DeskIOSClipboard.copies,
                [DeskIOSClipboard.Copy(text: url.absoluteString, isLocal: true)],
                "Copy Link on \(expected.label) copies the link with the Space's privacy flag"
            )
        }
    }

    /// Temporary (JND-135 bring-up): lists `UITextItem`'s Objective-C surface on this runtime.
    func testDumpTextItemRuntime() {
        var count: UInt32 = 0
        if let ivars = class_copyIvarList(UITextItem.self, &count) {
            for index in 0..<Int(count) {
                print("[UITextItem ivar] \(String(cString: ivar_getName(ivars[index])!))")
            }
            free(ivars)
        }
        if let methods = class_copyMethodList(UITextItem.self, &count) {
            for index in 0..<Int(count) {
                print("[UITextItem method] \(NSStringFromSelector(method_getName(methods[index])))")
            }
            free(methods)
        }
    }
}
