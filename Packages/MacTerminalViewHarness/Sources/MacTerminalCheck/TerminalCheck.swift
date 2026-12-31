import AppKit
import DeskCore
import SwiftTerm
import SwiftUI

/// One life of a terminal in Desk: look, resize, click, select, type, lose the size, take it back, leave.
/// Prints a line for each check and ends with an error when one failed.
@main
@MainActor
enum TerminalCheck {
    private static var ran = 0
    private static var failed = 0

    private static func check(_ what: String, _ holds: Bool, _ found: @autoclosure () -> Any = "") {
        ran += 1
        if !holds { failed += 1 }
        print(holds ? "ok   \(what)" : "FAIL \(what): \(found())")
    }

    private static func spin(_ seconds: TimeInterval = 0.25) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private static func wait(_ holds: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(5)
        while !holds(), Date() < end { spin(0.02) }
        return holds()
    }

    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    @Observable final class Shown {
        var isShown = true
        var pane: String? = "w1:p1"
    }

    private struct Root: View {
        let store: DeskStore
        let shown: Shown
        var body: some View {
            Group {
                if shown.isShown {
                    MacTerminalView(store: store, paneId: shown.pane, paneTitle: "Terminal").environment(\.deskPalette, .studioDark)
                }
            }
            // As in MacRootView. Without a least width AppKit asks how tall the notice is with no width at all.
            .frame(minWidth: 820, minHeight: 540)
        }
    }

    static func main() {
        setvbuf(stdout, nil, _IOLBF, 0)
        NSApplication.shared.setActivationPolicy(.accessory)
        let server = ScriptedTerminal()
        var store: DeskStore?
        Task { store = try? await FileMapFixture.store(FileMapServer(), sockets: server) }
        // Not inside a task: `spin` could not let the view's own tasks run there.
        if wait({ store != nil }), let store { run(store, server) } else { check("a store", false) }
        print("TERMINAL ran=\(ran) failed=\(failed)")
        exit(failed == 0 ? 0 : 1)
    }

    private static func run(_ store: DeskStore, _ server: ScriptedTerminal) {
        let shown = Shown()
        let host = NSHostingView(rootView: Root(store: store, shown: shown))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()

        guard wait({ terminal(in: host) != nil }), let view = terminal(in: host) else { return check("the terminal is on screen", false) }
        func size() -> String {
            let size = view.terminalInputStateSnapshot()?.dimensions
            return "\(size?.cols ?? 0)x\(size?.rows ?? 0)"
        }
        func screen() -> String { String(decoding: view.getBufferAsData(), as: UTF8.self) }
        /// A point of the terminal, from its upper left corner, in the window.
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
        }

        // --- Only looking ---
        check("the frame of the server is drawn", wait { screen().contains(ScriptedTerminal.firstLine) }, screen().prefix(200))
        check("the terminal has the keyboard", wait { window.firstResponder === view }, window.firstResponder as Any)
        window.setContentSize(NSSize(width: 840, height: 560))
        spin()
        let watched = size()
        check("focus by itself and a resize say nothing to the server", server.sizeMessages.isEmpty, server.sizeMessages)
        // Asks the emulator what it is, and where the cursor is.
        view.feed(text: "\u{1B}[c\u{1B}[6n")
        spin()
        check("an answer of the emulator is not typing", server.typed.isEmpty && server.sizeMessages.isEmpty, [server.typed] + server.sizeMessages)

        // --- A click ---
        click(point(60, 60), in: window)
        check("a click asks for the size of this view, and takes it from nobody", wait { server.sizeMessages == ["control \(watched)"] }, server.sizeMessages)
        click(point(90, 90), in: window)
        server.role("controller", generation: 1)
        server.role("controller", generation: 1)
        spin()
        check("another click and a repeated answer say nothing more", server.sizeMessages.count == 1, server.sizeMessages)

        window.setContentSize(NSSize(width: 1000, height: 700))
        let grew = wait { server.sizeMessages.last == "resize \(size())" }
        check("a larger window resizes the terminal to what is shown", grew && size() != watched, [size()] + server.sizeMessages)

        // --- The view still does what it did ---
        drag(from: point(3, 6), to: point(260, 6), in: window)
        spin(0.1)
        check("a drag selects text", view.selectionActive && ScriptedTerminal.firstLine.contains(view.getSelection()?.prefix(12) ?? "?"), view.getSelection() as Any)
        type("l", 37, in: window)
        type("s", 1, in: window)
        check("typing reaches the server in order", wait { server.typed == "ls" }, server.typed)

        // --- Somebody else takes the size ---
        spin()
        let height = view.frame.height
        server.role("observer", generation: 2, reason: "taken_over")
        check("the notice takes its place above the terminal", wait { view.frame.height < height - 15 }, [height, view.frame.height])
        check("in a window that stays as it is", host.frame.size == NSSize(width: 1000, height: 700), host.frame)
        check("and covers none of it", MacTerminalFrames.areStacked(view, in: host), view.frame)
        let messages = server.sizeMessages
        type("a", 0, in: window)
        click(point(60, 60), in: window)
        window.setContentSize(NSSize(width: 900, height: 600))
        spin()
        check("typing, a click and a resize leave the size with the other one", server.sizeMessages == messages, server.sizeMessages)
        check("and typing still works", wait { server.typed == "lsa" }, server.typed)

        // The one button in the notice, whose middle is right above the terminal.
        let top = view.convert(view.bounds, to: nil).maxY
        for x in stride(from: host.bounds.maxX - 14, to: host.bounds.midX, by: -10) where server.sizeMessages == messages {
            click(NSPoint(x: x, y: top + 16), in: window)
        }
        check("the button takes the size over", wait { server.sizeMessages.last == "control \(size()) takeover" }, [size()] + server.sizeMessages)
        server.role("controller", generation: 3)
        check("the notice goes and the terminal gets its place back", wait { server.sizeMessages.last == "resize \(size())" }, [size()] + server.sizeMessages)

        // --- Paste (JND-218) ---
        let script = "echo \"hi!\"\necho b!!", inputs = server.inputs.count
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(script, forType: .string) {
            check("the view takes the Paste of the menu", view.tryToPerform(#selector(NSText.paste(_:)), with: nil))
            check("a paste arrives as it is, in one piece, and presses no Enter", wait { server.inputs.count > inputs } && server.inputs.dropFirst(inputs) == [script], server.inputs)
        } else { print("skip a paste with text: this login session has no pasteboard server (ssh)") }
        NSPasteboard.general.clearContents()
        let full = view.frame.height
        _ = view.tryToPerform(#selector(NSText.paste(_:)), with: nil)
        check("an empty clipboard says so above the terminal", wait { view.frame.height < full - 15 } && MacTerminalFrames.areStacked(view, in: host), view.frame)
        type("b", 11, in: window)
        check("and typing goes on and takes the line away", wait { server.inputs.last == "b" && view.frame.height == full }, [full, view.frame.height])

        // --- Leaving ---
        shown.pane = nil
        check("a Space without a terminal gives the size back and then closes", wait { server.sizeMessages.suffix(2) == ["release", "closed"] }, server.sizeMessages)
        let before = server.sizeMessages.count
        shown.pane = "w1:p1"
        guard wait({ terminal(in: host).map { $0 !== view } ?? false }), let next = terminal(in: host) else { return check("the terminal is back", false) }
        check("back again, it only watches", wait { String(decoding: next.getBufferAsData(), as: UTF8.self).contains(ScriptedTerminal.firstLine) } && server.sizeMessages.count == before, server.sizeMessages)
        click(next.convert(NSPoint(x: 60, y: next.bounds.midY), to: nil), in: window)
        check("until the next click", wait { server.sizeMessages.count == before + 1 && server.sizeMessages.last?.hasPrefix("control ") == true }, server.sizeMessages)
        shown.isShown = false
        check("leaving gives the size back and then closes", wait { server.sizeMessages.suffix(2) == ["release", "closed"] }, server.sizeMessages)
        window.orderOut(nil)
    }

    private static func terminal(in view: NSView) -> TerminalView? {
        view as? TerminalView ?? view.subviews.lazy.compactMap(terminal(in:)).first
    }

    // MARK: - Gestures

    private static var number = 0
    private static var pressed: NSView?

    private static func mouse(_ type: NSEvent.EventType, _ point: NSPoint, in window: NSWindow) {
        number += 1
        let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: number, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
        )!
        // The app is not the active one here, and AppKit gives the first click into such a window to nobody. So the
        // terminal gets its events from here, if it is what lies under them.
        if type != .leftMouseDown, let pressed { send(event, to: pressed) }
        else if type == .leftMouseDown, let content = window.contentView,
                let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point), hit is TerminalView {
            pressed = hit
            send(event, to: hit)
        } else { window.sendEvent(event) }
        if type == .leftMouseUp { pressed = nil }
        spin(0.02)
    }

    private static func send(_ event: NSEvent, to view: NSView) {
        switch event.type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        default: view.mouseUp(with: event)
        }
    }

    private static func click(_ point: NSPoint, in window: NSWindow) {
        mouse(.leftMouseDown, point, in: window)
        mouse(.leftMouseUp, point, in: window)
    }

    private static func drag(from start: NSPoint, to end: NSPoint, in window: NSWindow) {
        mouse(.leftMouseDown, start, in: window)
        for part in [0.3, 0.6, 1] {
            mouse(.leftMouseDragged, NSPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part), in: window)
        }
        mouse(.leftMouseUp, end, in: window)
    }

    private static func type(_ character: String, _ code: UInt16, in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code
            )!)
        }
        spin(0.05)
    }
}

@MainActor
enum MacTerminalFrames {
    /// The terminal is inside its window and nothing in the way above it: a click on its first row reaches it.
    static func areStacked(_ terminal: NSView, in host: NSView) -> Bool {
        let frame = terminal.convert(terminal.bounds, to: host)
        guard host.bounds.insetBy(dx: -1, dy: -1).contains(frame) else { return false }
        let row = terminal.convert(NSPoint(x: 40, y: terminal.isFlipped ? 4 : terminal.bounds.height - 4), to: host.superview)
        let hit = host.hitTest(row)
        return hit === terminal || hit?.isDescendant(of: terminal) == true
    }
}
