import DeskCore
import SwiftUI
import XCTest
#if os(macOS)
import AppKit
@testable import MacNativeViews
#else
@testable import IOSNativeViews
import UIKit
#endif

/// The real window of the Help Tour (JND-201). One file for both harnesses: the iOS one links to it.
@MainActor
final class HelpWizardViewTests: XCTestCase {
    private final class MemoryStore: HelpWizardSeenStore {
        var hasSeenHelpWizard = false
    }

    #if os(macOS)
    private static let platform = HelpWizardPlatform.mac
    #else
    private static let platform = HelpWizardPlatform.phone
    #endif

    private func tour(at step: Int = 0, store: MemoryStore = MemoryStore()) -> HelpWizardState {
        let wizard = HelpWizardState(steps: HelpWizardContent.steps(for: Self.platform), store: store)
        wizard.open()
        for _ in 0..<step { wizard.stepForward() }
        return wizard
    }

    func testEverySymbolExists() {
        for step in HelpWizardContent.steps(for: Self.platform) {
            for name in [step.symbolName] + step.controlSymbols {
                #if os(macOS)
                XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
                #else
                XCTAssertNotNil(UIImage(systemName: name), name)
                #endif
            }
        }
    }

    #if os(macOS)
    /// The window has a fixed size, so a longer text would be cut off at the bottom until somebody scrolls.
    func testEveryStepFitsWithoutScrolling() throws {
        for index in 0..<7 {
            let hosted = window(tour(at: index))
            defer { hosted.close() }
            let scroll = try XCTUnwrap(Self.scrollView(in: hosted.host), "step \(index + 1)")
            let text = try XCTUnwrap(scroll.documentView).frame.size
            XCTAssertGreaterThan(text.height, 250, "step \(index + 1) is on screen")
            XCTAssertLessThanOrEqual(text.height, scroll.contentSize.height + 0.5, "step \(index + 1)")
            XCTAssertLessThanOrEqual(text.width, scroll.contentSize.width + 0.5, "step \(index + 1)")
        }
        // Below the menu bar and the title bar of the smallest 13-inch screen (1280 x 800).
        XCTAssertLessThanOrEqual(HelpWizardView.macSize.height, 640)
        XCTAssertTrue((620...660).contains(HelpWizardView.macSize.width))
    }

    func testItCountsAsSeenOnceItIsOnScreen() {
        let store = MemoryStore()
        let wizard = tour(store: store)
        XCTAssertFalse(store.hasSeenHelpWizard)
        let hosted = window(wizard)
        defer { hosted.close() }
        XCTAssertTrue(store.hasSeenHelpWizard)
    }

    func testArrowsMoveReturnGoesOnAndEscCloses() {
        let store = MemoryStore()
        let wizard = tour(store: store)
        let hosted = window(wizard)
        defer { hosted.close() }

        press(.rightArrow, in: hosted)
        XCTAssertEqual(wizard.stepIndex, 1)
        press(.returnKey, in: hosted)
        XCTAssertEqual(wizard.stepIndex, 2)
        press(.leftArrow, in: hosted)
        XCTAssertEqual(wizard.stepIndex, 1)
        for _ in 0..<10 { press(.rightArrow, in: hosted) }
        XCTAssertTrue(wizard.isLastStep)
        XCTAssertTrue(wizard.isPresented, "an arrow never closes the tour")
        press(.returnKey, in: hosted)
        XCTAssertFalse(wizard.isPresented, "Return on the last step is Done")

        wizard.open()
        settle(hosted)
        press(.escape, in: hosted)
        XCTAssertFalse(wizard.isPresented)
        wizard.open()
        for _ in 0..<6 { wizard.stepForward() }
        settle(hosted)
        press(.escape, in: hosted)
        XCTAssertFalse(wizard.isPresented, "Esc also works where Skip Tour is gone")
    }

    /// For a look at the result: HELP_TOUR_PICTURES=<folder> writes every step in both themes as PNG files.
    func testPictures() throws {
        guard let folder = ProcessInfo.processInfo.environment["HELP_TOUR_PICTURES"] else { return }
        for (name, palette) in [("light", DeskPalette.warmLight), ("dark", .studioDark)] {
            for index in 0..<7 {
                let hosted = window(tour(at: index), palette: palette)
                defer { hosted.close() }
                let bitmap = try XCTUnwrap(hosted.host.bitmapImageRepForCachingDisplay(in: hosted.host.bounds))
                hosted.host.cacheDisplay(in: hosted.host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: "\(folder)/mac-\(index + 1)-\(name).png"))
            }
        }
    }

    // MARK: - Helpers

    private enum Key {
        case leftArrow, rightArrow, returnKey, escape

        var code: UInt16 {
            switch self {
            case .leftArrow: 123
            case .rightArrow: 124
            case .returnKey: 36
            case .escape: 53
            }
        }

        var characters: String {
            switch self {
            case .leftArrow: "\u{F702}"
            case .rightArrow: "\u{F703}"
            case .returnKey: "\r"
            case .escape: "\u{1B}"
            }
        }

        var flags: NSEvent.ModifierFlags {
            switch self {
            case .leftArrow, .rightArrow: [.numericPad, .function]
            case .returnKey, .escape: []
            }
        }
    }

    private func window(_ wizard: HelpWizardState, palette: DeskPalette = .warmLight) -> HostedWindow<some View> {
        let root = HelpWizardView(wizard: wizard)
            .environment(\.deskPalette, palette)
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
        let hosted = HostedWindow(root, size: HelpWizardView.macSize, settleTimeout: 0)
        settle(hosted)
        return hosted
    }

    private func settle(_ hosted: HostedWindow<some View>) {
        for _ in 0..<8 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            hosted.host.layoutSubtreeIfNeeded()
        }
    }

    private func press(_ key: Key, in hosted: HostedWindow<some View>) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: hosted.window.windowNumber, context: nil,
            characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code
        ) else { return XCTFail("no key event") }
        // As the application does: first the shortcuts, then whatever has the focus.
        if !hosted.window.performKeyEquivalent(with: event) { hosted.window.sendEvent(event) }
        settle(hosted)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView { return found }
        for sub in view.subviews {
            if let found = scrollView(in: sub) { return found }
        }
        return nil
    }
    #else
    /// Small and large iPhone. The text may scroll, but it is never wider than the screen.
    func testEveryStepWrapsOnAnIPhone() throws {
        for width in [CGFloat(320), 430] {
            for index in 0..<7 {
                let size = CGSize(width: width, height: 680)
                let window = UIWindow(frame: CGRect(origin: .zero, size: size))
                window.rootViewController = UIHostingController(rootView: HelpWizardView(wizard: tour(at: index)))
                window.isHidden = false
                defer {
                    window.isHidden = true
                    window.rootViewController = nil
                }
                for _ in 0..<10 {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                    window.layoutIfNeeded()
                }
                let scroll = try XCTUnwrap(Self.scrollView(in: window), "step \(index + 1)")
                XCTAssertGreaterThan(scroll.contentSize.height, 300, "step \(index + 1) is on screen")
                XCTAssertLessThanOrEqual(scroll.contentSize.width, width + 0.5, "step \(index + 1)")
                XCTAssertGreaterThan(scroll.bounds.height, 400, "the buttons leave room for the text")
            }
        }
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        if let found = view as? UIScrollView { return found }
        for sub in view.subviews {
            if let found = scrollView(in: sub) { return found }
        }
        return nil
    }
    #endif
}
