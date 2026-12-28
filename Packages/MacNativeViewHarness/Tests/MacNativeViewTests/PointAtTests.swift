import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The test process is never the active app, and a plain view then ignores the press that would activate it.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Drawing a box on an image with a real mouse drag (JND-146).
@MainActor
final class PointAtTests: XCTestCase {
    /// A 200 x 100 image in a 400 x 400 frame: it is drawn 400 x 200, with 100 pt free above and below it.
    private func withImage(_ tool: PointAtTool, _ body: (NSWindow) -> Void) {
        MacHarness.bootstrap()
        let image = NSImage(size: NSSize(width: 200, height: 100), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            return true
        }
        let view = FirstMouseHostingView(rootView: Image(nsImage: image).pointable(with: tool).frame(width: 400, height: 400))
        let window = HarnessWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.close() }
        spin()
        body(window)
    }

    private func spin(_ seconds: TimeInterval = 0.2) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Points count from the top left of the frame, as SwiftUI counts them.
    private func drag(in window: NSWindow, from start: CGPoint, to end: CGPoint) {
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            window.sendEvent(MacHarness.mouseEvent(type, at: NSPoint(x: point.x, y: 400 - point.y), in: window))
            spin(0.05)
        }
        send(.leftMouseDown, start)
        send(.leftMouseDragged, CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2))
        send(.leftMouseDragged, end)
        send(.leftMouseUp, end)
    }

    func testADragDrawsTheBoxWhereTheImageIsNotWhereItsFrameIs() throws {
        let tool = PointAtTool()
        withImage(tool) { window in
            drag(in: window, from: CGPoint(x: 100, y: 150), to: CGPoint(x: 200, y: 250))
            XCTAssertNil(tool.box, "the tool is off")
            tool.start()
            spin()
            drag(in: window, from: CGPoint(x: 100, y: 150), to: CGPoint(x: 200, y: 250))
        }
        let box = try XCTUnwrap(tool.box).unit
        XCTAssertEqual(box.minX, 0.25, accuracy: 0.01)
        XCTAssertEqual(box.minY, 0.25, accuracy: 0.01)
        XCTAssertEqual(box.width, 0.25, accuracy: 0.01)
        XCTAssertEqual(box.height, 0.5, accuracy: 0.01)
    }

    func testANewDragReplacesTheBoxAndAClickTakesItAway() {
        let tool = PointAtTool()
        tool.start()
        withImage(tool) { window in
            drag(in: window, from: CGPoint(x: 10, y: 110), to: CGPoint(x: 100, y: 200))
            // Past the edge of the image: the box ends at the edge.
            drag(in: window, from: CGPoint(x: 300, y: 250), to: CGPoint(x: 398, y: 390))
            XCTAssertEqual(tool.box?.unit.maxY ?? 0, 1, accuracy: 0.001)
            XCTAssertEqual(tool.box?.unit.minX ?? 0, 0.75, accuracy: 0.01)
            drag(in: window, from: CGPoint(x: 50, y: 150), to: CGPoint(x: 50, y: 150))
            XCTAssertNil(tool.box)
        }
    }

    func testTheRowUnderTheImageKeepsItsHeightThroughEveryStep() {
        MacHarness.bootstrap()
        let tool = PointAtTool()
        let view = NSHostingView(rootView: PointAtBar(tool: tool, onAdd: {}).frame(width: 420))
        let window = HarnessWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.close() }
        spin()
        let start = view.fittingSize
        tool.start()
        spin()
        XCTAssertEqual(view.fittingSize.height, start.height, accuracy: 0.5)
        tool.box = PointAtBox(from: .zero, to: CGPoint(x: 50, y: 50), in: CGSize(width: 100, height: 100))
        tool.note = String(repeating: "a long note ", count: 40)
        spin()
        XCTAssertEqual(view.fittingSize.height, start.height, accuracy: 0.5)
        XCTAssertLessThanOrEqual(view.fittingSize.width, 420.5, "a long note must not push the buttons out")
    }
}
