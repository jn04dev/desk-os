@testable import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// The keys under the terminal of the iPhone (JND-218): Paste is one tap away, and the bar keeps its height.
@MainActor
final class TerminalAccessoryBarTests: XCTestCase {
    private actor Channel: TerminalInputChannel {
        private(set) var sent: [String] = []
        func deliver(text: String?, keys: [TerminalAllowedKey]) -> TerminalInputReply {
            sent.append((text ?? "") + keys.map { "<\($0.rawValue)>" }.joined())
            return .accepted
        }
        func unlockInput() {}
    }

    @MainActor private final class Bench {
        let input = TerminalInputModel(problemTime: .seconds(60)), channel = Channel()
        let pasteboard = UIPasteboard.withUniqueName()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 300))
        private(set) var barHeight: CGFloat = 0

        init(kind: TerminalPaneKind) {
            input.start(channel: channel, gate: nil, remoteKind: { kind })
            let bar = TerminalAccessoryBar(input: input, isPlainShell: kind == .plainShell, pasteboard: pasteboard)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] in self?.barHeight = $0 }
            window.rootViewController = UIHostingController(rootView: VStack(spacing: 0) { Color.clear; bar })
            window.isHidden = false
            spin()
        }

        func spin(_ seconds: TimeInterval = 0.2) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            window.layoutIfNeeded()
        }

        func close() {
            input.stop()
            window.isHidden = true
            window.rootViewController = nil
            UIPasteboard.remove(withName: pasteboard.name)
        }

        /// The labels of the buttons, from left to right, with where they are.
        func buttons() -> [(label: String, element: NSObject)] {
            var found: [(label: String, element: NSObject)] = []
            for _ in 0..<50 where found.isEmpty {
                spin(0.1)
                found = Accessibility.elements(in: window).compactMap { element in
                    guard !(element is UIView), element.accessibilityTraits.contains(.button), let label = element.accessibilityLabel else { return nil }
                    return (label, element)
                }
            }
            return found.sorted { $0.element.accessibilityFrame.minX < $1.element.accessibilityFrame.minX }
        }

        func tap(_ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let offered = buttons()
            let button = try XCTUnwrap(offered.first { $0.label == label }?.element, "no \(label) in \(offered.map(\.label))", file: file, line: line)
            XCTAssertTrue(button.accessibilityActivate(), file: file, line: line)
            spin()
        }

        func sent() -> [String] {
            var sent: [String]?
            Task { sent = await channel.sent }
            for _ in 0..<200 where sent == nil { spin(0.01) }
            return sent ?? ["no answer"]
        }
    }

    func testPasteIsTheFirstKeyAndSendsTheClipboardAsItIs() throws {
        XCTAssertTrue(Accessibility.turnOn(), "the simulator's accessibility switch is missing")
        let bench = Bench(kind: .plainShell)
        defer { bench.close() }
        XCTAssertEqual(bench.buttons().first?.label, PlainTerminalCopy.pasteSpoken)
        let height = bench.barHeight
        XCTAssertGreaterThan(height, 30)

        bench.pasteboard.items = []
        try bench.tap(PlainTerminalCopy.pasteSpoken)
        XCTAssertEqual(bench.input.notice?.text, PlainTerminalCopy.pasteEmpty)
        try bench.tap("Control D")
        try bench.tap("Control Z")
        XCTAssertEqual(bench.sent(), ["<ctrl+d>", "<ctrl+z>"])
        XCTAssertEqual(bench.barHeight, height, accuracy: 0.5, "nothing of this moves the terminal")

        let script = "echo \"hi!\"\necho b!!"
        bench.pasteboard.string = script
        // A simulator has one. A Mac Catalyst run over ssh does not.
        try XCTSkipUnless(bench.pasteboard.string == script, "this login session has no pasteboard server (ssh)")
        try bench.tap(PlainTerminalCopy.pasteSpoken)
        XCTAssertEqual(bench.sent(), ["<ctrl+d>", "<ctrl+z>", script])
    }

    func testAnAgentKeepsItsKeys() {
        XCTAssertTrue(Accessibility.turnOn(), "the simulator's accessibility switch is missing")
        let bench = Bench(kind: .agent)
        defer { bench.close() }
        XCTAssertEqual(
            Set(bench.buttons().map(\.label)),
            Set([PlainTerminalCopy.pasteSpoken] + TerminalKeyCatalog.accessoryItems.map(\.accessibilityLabel))
        )
    }

    func testNothingCanBePressedInATerminalToWatch() throws {
        XCTAssertTrue(Accessibility.turnOn(), "the simulator's accessibility switch is missing")
        let bench = Bench(kind: .deskServer)
        defer { bench.close() }
        bench.pasteboard.string = "rm"
        let buttons = bench.buttons()
        XCTAssertTrue(buttons.contains { $0.label == PlainTerminalCopy.pasteSpoken } && buttons.count > 5, "\(buttons.map(\.label))")
        for (label, element) in buttons {
            XCTAssertTrue(element.accessibilityTraits.contains(.notEnabled), label)
            _ = element.accessibilityActivate()
        }
        bench.spin()
        XCTAssertEqual(bench.sent(), [])
    }
}
