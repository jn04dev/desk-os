import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The floating Needs You panel (JND-145): it comes up over other apps, never takes the keyboard, and its
/// buttons work with the first click although Desk is not active.
@MainActor
final class NeedsYouPanelTests: XCTestCase {
    /// Items as the store collects them while Desk is behind.
    private func items(_ count: Int) -> [NeedsYouOverlay.Item] {
        (0..<count).map { n in
            .init(id: "d\(n)", kind: n.isMultiple(of: 2) ? .blocked : .decision, spaceKey: "s\(n)", title: "SPACE \(n)", detail: "Merge it?")
        }
    }

    private func list(_ count: Int, onOpen: @escaping (NeedsYouOverlay.Item) -> Void = { _ in }) -> some View {
        MacNeedsYouList(items: items(count), onOpen: onOpen, onDismiss: { _ in }, onDismissAll: {})
    }

    private func spin(_ seconds: TimeInterval = 0.2) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testThePanelShowsWithoutTakingTheKeyboard() {
        MacHarness.bootstrap()
        let panel = MacNeedsYouPanel()
        defer { panel.orderOut(nil) }
        let keyBefore = NSApp.keyWindow
        panel.show(list(2))
        spin()
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(NSApp.keyWindow === keyBefore)
        XCTAssertFalse(NSApp.isActive, "showing the panel must not bring Desk to the front")

        // Even when something asks for it.
        panel.makeKeyAndOrderFront(nil)
        spin()
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.hidesOnDeactivate, "Desk is always behind when the panel shows")
        XCTAssertTrue(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
        XCTAssertGreaterThan(panel.level, .normal)
    }

    func testThePanelGrowsUpwardsFromItsCornerAndStaysWhereItWasMoved() {
        MacHarness.bootstrap()
        let panel = MacNeedsYouPanel()
        defer { panel.orderOut(nil) }
        panel.show(list(1))
        let one = panel.frame
        XCTAssertEqual(one.width, MacNeedsYouPanel.width)
        panel.show(list(4))
        let four = panel.frame
        XCTAssertGreaterThan(four.height, one.height + 60)
        XCTAssertEqual(NSPoint(x: four.maxX, y: four.minY), NSPoint(x: one.maxX, y: one.minY))
        // More items than fit are counted, not drawn.
        panel.show(list(40))
        XCTAssertLessThan(panel.frame.height, four.height + 40)

        panel.setFrameOrigin(NSPoint(x: 40, y: 60))
        panel.show(list(1))
        XCTAssertEqual(panel.frame.origin, NSPoint(x: 40, y: 60))
    }

    func testTheFirstClickOnAButtonWorks() throws {
        MacHarness.bootstrap()
        let panel = MacNeedsYouPanel()
        defer { panel.orderOut(nil) }
        var opened: [String] = []
        panel.show(list(1) { opened.append($0.id) })
        spin()
        let host = try XCTUnwrap(panel.contentView)
        XCTAssertTrue(host.acceptsFirstMouse(for: nil))
        // "Open" is the wide button left of the cross, in the only row.
        let point = NSPoint(x: panel.frame.width - 12 - 20 - 8 - 22, y: 12 + 16)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(MacHarness.mouseEvent(type, at: point, in: panel))
            spin(0.05)
        }
        spin()
        XCTAssertEqual(opened, ["d0"])
        XCTAssertFalse(panel.isKeyWindow)
    }
}
