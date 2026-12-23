import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// Link taps and the long-press link menu. UIKit's own Open Link cannot open `file://` URLs, so the
/// view's `UITextViewDelegate` must route every link tap and the menu's Open to Desk's `openURL`
/// action. UIKit has no public way to build a `UITextItem`, so most tests run the coordinator methods
/// the delegate methods hand each link to (`linkPrimaryAction(for:)`, `linkMenu(for:)`; a DeskCore
/// source guard pins that hand-off), and one builds items through UIKit's private initializer to run
/// the delegate entry points themselves.
@MainActor
final class IOSLinkInteractionTests: XCTestCase {
    private func hostedCoordinator(
        recorder: LinkRecorder,
        isLocal: Bool = false
    ) throws -> (HostedController<SingleMessageView>, UITextView, IOSSelectableRichTextView.Coordinator) {
        let hosted = HostedController(SingleMessageView(text: LinkFixtures.message, isLocal: isLocal, openURL: recorder.action))
        do {
            let textView = try XCTUnwrap(hosted.textViews.first, "expected one text view")
            let coordinator = try XCTUnwrap(
                textView.delegate as? IOSSelectableRichTextView.Coordinator,
                "the Feed text view's delegate must be the view's coordinator"
            )
            return (hosted, textView, coordinator)
        } catch {
            hosted.close()
            throw error
        }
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
                if recorder.urls.count == before + 1, let opened = recorder.urls.last {
                    LinkFixtures.assertLink(opened, matches: expected)
                }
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

    /// A Space can turn private while its messages stay on screen: copies made after that, of text or of a
    /// link, carry the new flag although the text is the same.
    func testAPrivacyChangeAloneChangesHowTheSameTextIsCopied() throws {
        let (hosted, textView, coordinator) = try hostedCoordinator(recorder: LinkRecorder())
        defer { hosted.close() }
        let url = try XCTUnwrap(URL(string: "https://example.com/docs"))
        for isLocal in [true, false] {
            coordinator.isLocal = isLocal
            DeskIOSClipboard.reset()
            textView.selectedRange = NSRange(location: 0, length: 4)
            textView.copy(nil)
            coordinator.linkMenu(for: url).children.compactMap { $0 as? UIAction }
                .first { $0.title == "Copy Link" }?
                .performWithSender(nil, target: nil)
            XCTAssertEqual(DeskIOSClipboard.copies.map(\.isLocal), [isLocal, isLocal])
        }
    }

    /// The real `UITextViewDelegate` entry points UIKit calls on a tap and a long press: a link gets
    /// Desk's action (never UIKit's default, which hands the link to `UIApplication.open`) and Desk's
    /// menu; a non-link item keeps UIKit's default action and menu.
    func testPrimaryActionDelegateEntryPointInterceptsLinksAndKeepsDefaultsForOtherItems() throws {
        let recorder = LinkRecorder()
        let (hosted, textView, _) = try hostedCoordinator(recorder: recorder)
        defer { hosted.close() }
        let delegate = try XCTUnwrap(textView.delegate)
        let links = LinkFixtures.links(in: textView.attributedText)
        let defaultActionRuns = RunCounter()
        let defaultAction = UIAction { _ in defaultActionRuns.count += 1 }
        let systemMenu = UIMenu(children: [UIAction(title: "System Open Link") { _ in defaultActionRuns.count += 1 }])

        for expected in LinkFixtures.expected {
            let url = try XCTUnwrap(links[expected.label], "\(expected.label) is not a link")
            let item = try TextItemFactory.make(type: .link, link: url)
            guard case .link(let carried) = item.content, carried == url else {
                return XCTFail("the built UITextItem does not carry \(url)")
            }
            let before = recorder.urls.count
            let action = try XCTUnwrap(delegate.textView?(textView, primaryActionFor: item, defaultAction: defaultAction))
            XCTAssertFalse(action === defaultAction, "\(expected.label): a link tap must not fall through to UIKit's default action")
            action.performWithSender(nil, target: nil)
            XCTAssertEqual(recorder.urls.count, before + (expected.routable ? 1 : 0), "\(expected.label) tap")
            let configuration = delegate.textView?(textView, menuConfigurationFor: item, defaultMenu: systemMenu)
            if let titles = TextItemFactory.menuTitles(of: configuration) {
                XCTAssertEqual(
                    titles,
                    expected.routable ? ["Open", "Copy Link"] : ["Copy Link"],
                    "\(expected.label): a long press gets Desk's link menu, not the system one"
                )
            }
        }
        XCTAssertEqual(defaultActionRuns.count, 0, "UIKit's default link action never runs")

        let tag = try TextItemFactory.make(type: .tag, tag: "not-a-link")
        let tagAction = delegate.textView?(textView, primaryActionFor: tag, defaultAction: defaultAction)
        XCTAssertTrue(tagAction === defaultAction, "items that are not links keep UIKit's default action")
        let tagMenu = delegate.textView?(textView, menuConfigurationFor: tag, defaultMenu: systemMenu)
        if let titles = TextItemFactory.menuTitles(of: tagMenu) {
            XCTAssertEqual(titles, ["System Open Link"], "items that are not links keep UIKit's menu")
        }
    }
}

@MainActor
final class RunCounter {
    var count = 0
}

/// Builds a `UITextItem`, which UIKit gives no public initializer, through UIKit's private
/// `_initWithType:range:`. Test-only: the app never does this. If a future UIKit drops it, the test
/// skips with this message, and `linkPrimaryAction(for:)` / `linkMenu(for:)` still cover the logic.
enum TextItemFactory {
    /// `UITextItemContentType` raw values (UIKit's `UITextItem.h`).
    enum Kind: Int {
        case link = 0
        case tag = 2
    }

    static func make(type: Kind, link: URL? = nil, tag: String? = nil) throws -> UITextItem {
        let itemClass: AnyClass = UITextItem.self
        let allocSelector = NSSelectorFromString("alloc")
        let initSelector = NSSelectorFromString("_initWithType:range:")
        guard class_getInstanceMethod(itemClass, initSelector) != nil,
              let metaclass = object_getClass(itemClass),
              let allocIMP = class_getMethodImplementation(metaclass, allocSelector),
              let initIMP = class_getMethodImplementation(itemClass, initSelector),
              let linkIvar = class_getInstanceVariable(itemClass, "_link"),
              let tagIvar = class_getInstanceVariable(itemClass, "_tagIdentifier")
        else {
            throw XCTSkip("UIKit changed UITextItem's private initializer or ivars; delegate entry points not exercised")
        }
        typealias Alloc = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
        typealias Initialize = @convention(c) (AnyObject, Selector, Int, NSRange) -> Unmanaged<UITextItem>?
        let allocated = unsafeBitCast(allocIMP, to: Alloc.self)(itemClass, allocSelector)
        // `init` consumes the +1 reference `alloc` returned and returns its own +1 reference.
        guard let initialized = unsafeBitCast(initIMP, to: Initialize.self)(
            allocated.takeUnretainedValue(), initSelector, type.rawValue, NSRange(location: 0, length: 1)
        ) else {
            throw XCTSkip("UIKit's private UITextItem initializer returned nil; delegate entry points not exercised")
        }
        let item = initialized.takeRetainedValue()
        if let link { object_setIvarWithStrongDefault(item, linkIvar, link as NSURL) }
        if let tag { object_setIvarWithStrongDefault(item, tagIvar, tag as NSString) }
        return item
    }

    /// The action titles of a `UITextItem.MenuConfiguration`'s menu, read through its private `menu`
    /// getter or `_menu` ivar (the type exposes neither publicly). Nil if a future UIKit drops both;
    /// `linkMenu(for:)` still covers the menu's content then.
    static func menuTitles(of configuration: UITextItem.MenuConfiguration?) -> [String]? {
        guard let configuration else { return [] }
        guard configuration.responds(to: NSSelectorFromString("menu"))
            || class_getInstanceVariable(type(of: configuration), "_menu") != nil
        else {
            print("[native-view harness] UITextItem.MenuConfiguration has no readable menu on this UIKit")
            return nil
        }
        let menu = configuration.value(forKey: "menu") as? UIMenu
        return menu?.children.compactMap { ($0 as? UIAction)?.title } ?? []
    }
}
