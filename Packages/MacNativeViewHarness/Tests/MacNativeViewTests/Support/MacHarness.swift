import AppKit
import SwiftUI
import XCTest

/// Hosting, run-loop and mouse helpers shared by the macOS native-view tests.
@MainActor
enum MacHarness {
    /// Creates the shared `NSApplication` once (an `xctest` process has none) as a background app,
    /// so windows can be ordered in on a CI runner without taking focus.
    static func bootstrap() {
        let app = NSApplication.shared
        if app.activationPolicy() != .accessory {
            app.setActivationPolicy(.accessory)
        }
    }

    /// Every `NSTextView` under `view`, top row first.
    static func textViews(in view: NSView) -> [NSTextView] {
        var found: [NSTextView] = []
        func walk(_ node: NSView) {
            for sub in node.subviews {
                if let textView = sub as? NSTextView { found.append(textView) }
                walk(sub)
            }
        }
        walk(view)
        // Window coordinates grow upward, so the top row has the largest maxY.
        return found.sorted { windowFrame(of: $0).maxY > windowFrame(of: $1).maxY }
    }

    static func windowFrame(of view: NSView) -> NSRect {
        view.convert(view.bounds, to: nil)
    }

    /// Spins the main run loop until SwiftUI has finished laying out: at least `minimum` seconds, then
    /// until two snapshots of every text view's frame and container width in a row are equal.
    static func settle(_ root: NSView, minimum: TimeInterval = 0.3, timeout: TimeInterval = 5) {
        let start = Date()
        var previous: [CGFloat] = []
        while Date().timeIntervalSince(start) < timeout {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            root.layoutSubtreeIfNeeded()
            let snapshot = textViews(in: root).flatMap { view -> [CGFloat] in
                let frame = windowFrame(of: view)
                return [frame.minX, frame.minY, frame.width, frame.height, view.textContainer?.containerSize.width ?? -1]
            }
            if Date().timeIntervalSince(start) >= minimum, !snapshot.isEmpty, snapshot == previous {
                return
            }
            previous = snapshot
        }
    }

    // MARK: - Mouse gestures

    /// A window point over the middle of the character at `index`.
    static func windowPoint(ofCharacterAt index: Int, in textView: NSTextView, edge: CharacterEdge = .middle) -> NSPoint {
        guard let layout = textView.layoutManager, let container = textView.textContainer else {
            XCTFail("text view has no TextKit 1 layout")
            return .zero
        }
        layout.ensureLayout(for: container)
        let glyph = layout.glyphIndexForCharacter(at: index)
        let rect = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        let x: CGFloat
        switch edge {
        case .leading: x = rect.minX + 0.5
        case .middle: x = rect.midX
        case .trailing: x = rect.maxX - 0.5
        }
        return textView.convert(NSPoint(x: x, y: rect.midY), to: nil)
    }

    enum CharacterEdge { case leading, middle, trailing }

    /// A single click: queues the release, then calls `NSTextView.mouseDown`. A text selection click
    /// takes the release off the queue in its own tracking loop; a link click returns from `mouseDown`
    /// first and AppKit delivers the release to `mouseUp` afterwards, as `deliverQueuedEvents` does.
    static func click(_ textView: NSTextView, at point: NSPoint) {
        guard let window = textView.window else { return XCTFail("text view is not in a window") }
        drainMouseEvents()
        NSApp.postEvent(mouseEvent(.leftMouseUp, at: point, in: window), atStart: false)
        textView.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: window))
        deliverQueuedEvents(to: textView)
    }

    /// A press at `start`, a drag through the middle to `end`, and a release at `end`.
    static func drag(_ textView: NSTextView, from start: NSPoint, to end: NSPoint) {
        guard let window = textView.window else { return XCTFail("text view is not in a window") }
        drainMouseEvents()
        let middle = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        NSApp.postEvent(mouseEvent(.leftMouseDragged, at: middle, in: window), atStart: false)
        NSApp.postEvent(mouseEvent(.leftMouseDragged, at: end, in: window), atStart: false)
        NSApp.postEvent(mouseEvent(.leftMouseUp, at: end, in: window), atStart: false)
        textView.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: window))
        deliverQueuedEvents(to: textView)
    }

    static func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) -> NSEvent {
        eventNumber += 1
        // Non-nil for every mouse event type; nil is reserved for non-mouse types.
        return NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: eventNumber,
            clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        )!
    }

    private static var eventNumber = 0
    private static let mouseMask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .leftMouseDragged]

    private static func drainMouseEvents() {
        while NSApp.nextEvent(matching: mouseMask, until: .distantPast, inMode: .default, dequeue: true) != nil {}
    }

    /// Hands any drag or release `mouseDown`'s tracking loop left queued to the text view's own
    /// handlers, the way the window dispatches them once `mouseDown` has returned.
    private static func deliverQueuedEvents(to textView: NSTextView) {
        while let event = NSApp.nextEvent(matching: mouseMask, until: .distantPast, inMode: .default, dequeue: true) {
            switch event.type {
            case .leftMouseDragged: textView.mouseDragged(with: event)
            case .leftMouseUp: textView.mouseUp(with: event)
            default: break
            }
        }
    }
}

/// A borderless window that can still become key, so `NSTextView` accepts selection gestures.
final class HarnessWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// One SwiftUI root hosted in its own on-screen window.
@MainActor
final class HostedWindow<Root: View> {
    let window: HarnessWindow
    let host: NSHostingView<Root>

    /// `settleTimeout`: 0 for a view that has no text view to wait for.
    init(_ root: Root, size: NSSize, settleTimeout: TimeInterval = 5) {
        MacHarness.bootstrap()
        host = NSHostingView(rootView: root)
        window = HarnessWindow(
            contentRect: NSRect(origin: NSPoint(x: 0, y: 0), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        MacHarness.settle(host, timeout: settleTimeout)
    }

    var textViews: [NSTextView] { MacHarness.textViews(in: host) }

    func resize(to size: NSSize) {
        window.setContentSize(size)
        MacHarness.settle(host)
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}

/// Records every URL the hosted views hand to the SwiftUI `openURL` action, the action Desk installs
/// to route links through `DeskStore.openFileLink` into its own viewer.
@MainActor
final class LinkRecorder {
    private(set) var urls: [URL] = []

    var action: OpenURLAction {
        OpenURLAction { [weak self] url in
            MainActor.assumeIsolated { self?.urls.append(url) }
            return .handled
        }
    }
}
