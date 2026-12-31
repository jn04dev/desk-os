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
        private var frames: [String: CGRect] = [:]
        /// What the keys do. A key that is disabled does nothing.
        private(set) var presses: [String: @MainActor () -> Void] = [:]

        init(kind: TerminalPaneKind) {
            input.start(channel: channel, gate: nil, remoteKind: { kind })
            let reporter = AgendaMarkReporter { [weak self] name, _, frame in
                self?.frames[name] = frame
            } reportPress: { [weak self] name, press in
                self?.presses[name] = press
            }
            let bar = TerminalAccessoryBar(input: input, isPlainShell: kind == .plainShell, pasteboard: pasteboard)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] in self?.barHeight = $0 }
                .environment(\.agendaMarkReporter, reporter)
            window.rootViewController = UIHostingController(rootView: VStack(spacing: 0) { Color.clear; bar })
            window.isHidden = false
            for _ in 0..<50 where frames.isEmpty { spin(0.1) }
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

        /// What the keys are called, from left to right.
        var keys: [String] { frames.sorted { $0.value.minX < $1.value.minX }.map(\.key) }
        /// The keys that are on the screen before the bar is scrolled.
        var keysInSight: [String] { keys.filter { frames[$0].map(window.bounds.contains) == true } }

        /// The buttons as VoiceOver has them. The simulator offers this test, which runs without an app, none of them.
        func elements() -> [String: NSObject] {
            var found: [String: NSObject] = [:]
            for _ in 0..<50 where found.isEmpty {
                spin(0.1)
                for element in Accessibility.elements(in: window) where !(element is UIView) && element.accessibilityTraits.contains(.button) {
                    if let label = element.accessibilityLabel { found[label] = element }
                }
            }
            return found
        }

        func tap(_ key: String, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(frames[key]?.isEmpty, false, "\(key) is not among \(keys)", file: file, line: line)
            #if targetEnvironment(macCatalyst)
            let offered = elements()
            let button = try XCTUnwrap(offered[key], "no \(key) in \(offered.keys.sorted())", file: file, line: line)
            XCTAssertTrue(button.accessibilityActivate(), file: file, line: line)
            #else
            try XCTUnwrap(presses[key], "\(key) cannot be pressed", file: file, line: line)()
            #endif
            spin()
        }

        func sent() -> [String] {
            var sent: [String]?
            Task { sent = await channel.sent }
            for _ in 0..<200 where sent == nil { spin(0.01) }
            return sent ?? ["no answer"]
        }
    }

    override func setUp() async throws {
        #if targetEnvironment(macCatalyst)
        // Before a page is built: SwiftUI need not add its elements to one that is already there.
        _ = await Accessibility.turnOn()
        #endif
    }

    func testPasteIsTheFirstKeyAndSendsTheClipboardAsItIs() throws {
        let bench = Bench(kind: .plainShell)
        defer { bench.close() }
        XCTAssertEqual(bench.keys, [PlainTerminalCopy.pasteSpoken] + TerminalKeyCatalog.shellAccessoryItems.map(\.accessibilityLabel))
        XCTAssertEqual(bench.keysInSight.first, PlainTerminalCopy.pasteSpoken, "one tap away")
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
        #if targetEnvironment(macCatalyst)
        try XCTSkipUnless(bench.pasteboard.string == script, "this login session has no pasteboard server (ssh)")
        #endif
        try bench.tap(PlainTerminalCopy.pasteSpoken)
        XCTAssertEqual(bench.sent(), ["<ctrl+d>", "<ctrl+z>", script])
    }

    func testAnAgentKeepsItsKeys() {
        let bench = Bench(kind: .agent)
        defer { bench.close() }
        let keys = [PlainTerminalCopy.pasteSpoken] + TerminalKeyCatalog.accessoryItems.map(\.accessibilityLabel)
        XCTAssertEqual(bench.keys, keys)
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(Set(bench.elements().keys), Set(keys))
        #endif
    }

    func testNothingCanBePressedInATerminalToWatch() {
        let bench = Bench(kind: .deskServer)
        defer { bench.close() }
        bench.pasteboard.string = "rm"
        XCTAssertEqual(bench.keys.first, PlainTerminalCopy.pasteSpoken)
        XCTAssertGreaterThan(bench.keys.count, 5)
        XCTAssertEqual(bench.presses.keys.sorted(), [])
        #if targetEnvironment(macCatalyst)
        let buttons = bench.elements()
        XCTAssertEqual(Set(buttons.keys), Set(bench.keys))
        for (label, element) in buttons {
            XCTAssertTrue(element.accessibilityTraits.contains(.notEnabled), label)
            _ = element.accessibilityActivate()
        }
        #endif
        bench.spin()
        XCTAssertEqual(bench.sent(), [])
    }
}
