import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// Claude-CLI-style auto-copy (Desk 1.5.2): releasing a drag selection copies it once, with the
/// Space's privacy flag; plain clicks and link clicks never copy.
@MainActor
final class AutoCopyTests: XCTestCase {
    func testDragSelectingPlainTextCopiesOncePerGestureWithThePrivacyFlag() throws {
        DeskMacClipboard.reset()
        let recorder = LinkRecorder()
        let hosted = LinkRoutingTests.host(recorder: recorder, isLocal: true)
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        let target = (textView.string as NSString).range(of: "drag selection")
        guard target.location != NSNotFound else { return XCTFail("fixture text has no \"drag selection\"") }

        let start = MacHarness.windowPoint(ofCharacterAt: target.location, in: textView, edge: .leading)
        let end = MacHarness.windowPoint(ofCharacterAt: NSMaxRange(target) - 1, in: textView, edge: .trailing)
        MacHarness.drag(textView, from: start, to: end)

        XCTAssertEqual(DeskMacClipboard.copies.count, 1, "one drag gesture copies exactly once")
        let copy = try XCTUnwrap(DeskMacClipboard.copies.first)
        XCTAssertEqual(copy.text, "drag selection")
        XCTAssertTrue(copy.isLocal, "a private Space's copy keeps isLocal so the clipboard is concealed and transient")
        XCTAssertEqual(recorder.urls, [], "selecting text opens nothing")

        // AppKit can report the same release twice (after mouseDown's tracking loop, then mouseUp).
        let window = try XCTUnwrap(textView.window)
        textView.mouseUp(with: MacHarness.mouseEvent(.leftMouseUp, at: end, in: window))
        XCTAssertEqual(DeskMacClipboard.copies.count, 1, "a second release report must not copy again")

        // A plain click elsewhere clears the selection and copies nothing.
        let plain = (textView.string as NSString).range(of: "Plain words")
        guard plain.location != NSNotFound else { return XCTFail("fixture text has no \"Plain words\"") }
        MacHarness.click(textView, at: MacHarness.windowPoint(ofCharacterAt: plain.location + 2, in: textView))
        XCTAssertEqual(textView.selectedRange().length, 0, "a plain click leaves no selection")
        XCTAssertEqual(DeskMacClipboard.copies.count, 1, "a plain click never copies")
    }

    func testCommandCCopiesTheSelectionThroughTheDeskClipboard() throws {
        DeskMacClipboard.reset()
        let hosted = LinkRoutingTests.host(recorder: LinkRecorder(), isLocal: true)
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        let target = (textView.string as NSString).range(of: "Plain words")
        guard target.location != NSNotFound else { return XCTFail("fixture text has no \"Plain words\"") }
        textView.setSelectedRange(target)
        textView.copy(nil)
        XCTAssertEqual(DeskMacClipboard.copies, [DeskMacClipboard.Copy(text: "Plain words", isLocal: true)])
    }

    /// A Space can turn private, or open again, while its messages stay on screen with the same text.
    func testAPrivacyChangeAloneChangesHowTheSameTextIsCopied() throws {
        FeedFinishedTextStore.shared.removeAll()
        let privacy = PrivacyState()
        let hosted = HostedWindow(ChangingPrivacyMessage(privacy: privacy), size: NSSize(width: 720, height: 600))
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        let target = (textView.string as NSString).range(of: "drag selection")
        guard target.location != NSNotFound else { return XCTFail("fixture text has no \"drag selection\"") }
        XCTAssertEqual(FeedFinishedTextStore.shared.stats.count, 1)

        for isLocal in [true, false, true] {
            privacy.isLocal = isLocal
            MacHarness.settle(hosted.host)
            XCTAssertTrue(try LinkRoutingTests.onlyTextView(in: hosted) === textView, "the row must stay mounted")
            if isLocal {
                XCTAssertEqual(FeedFinishedTextStore.shared.stats.count, 0, "text that turned private leaves the shared store")
            }

            DeskMacClipboard.reset()
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            let start = MacHarness.windowPoint(ofCharacterAt: target.location, in: textView, edge: .leading)
            let end = MacHarness.windowPoint(ofCharacterAt: NSMaxRange(target) - 1, in: textView, edge: .trailing)
            MacHarness.drag(textView, from: start, to: end)
            textView.copy(nil)
            let copy = DeskMacClipboard.Copy(text: "drag selection", isLocal: isLocal)
            XCTAssertEqual(DeskMacClipboard.copies, [copy, copy], "one copy from the drag, one from Command-C")
        }
    }
}

@MainActor @Observable
private final class PrivacyState {
    var isLocal = false
}

private struct ChangingPrivacyMessage: View {
    let privacy: PrivacyState

    var body: some View {
        SingleMessageView(text: FeedFixtures.linkMessage, isLocal: privacy.isLocal, openURL: LinkRecorder().action)
    }
}
