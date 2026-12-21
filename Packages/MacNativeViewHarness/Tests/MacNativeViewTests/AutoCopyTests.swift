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
}
