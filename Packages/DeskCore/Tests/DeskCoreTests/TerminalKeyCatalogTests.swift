import Foundation
import Testing
@testable import DeskCore

@Suite("TerminalKeyCatalog")
struct TerminalKeyCatalogTests {
    @Test("Translates plain text and special keys")
    func translatesPlainTextAndSpecialKeys() {
        let bytes = Array("ls -la".utf8) + [0x0D]
        let chunks = TerminalKeyCatalog.translateTerminalBytes(bytes)
        #expect(chunks == [
            TerminalDispatchChunk(text: "ls -la", keys: []),
            TerminalDispatchChunk(text: nil, keys: [.enter]),
        ])
    }

    @Test("Translates arrows, shift+tab, ctrl+c, swallows unknown CSI, and strips unsafe C0 bytes")
    func translatesArrowsShiftTabCtrlCAndStripsUnsafeControlChars() {
        // Up arrow (ESC [ A), Delete (ESC [ 3 ~ -> swallowed), Shift+Tab (ESC [ Z), Ctrl+C (0x03), NUL/BEL ignored, "y"
        let bytes: [UInt8] = [0x1B, 0x5B, 0x41, 0x1B, 0x5B, 0x33, 0x7E, 0x1B, 0x5B, 0x5A, 0x03, 0x00, 0x07, 0x79]
        let chunks = TerminalKeyCatalog.translateTerminalBytes(bytes)
        #expect(chunks == [
            TerminalDispatchChunk(text: nil, keys: [.up, .shiftTab, .ctrlC]),
            TerminalDispatchChunk(text: "y", keys: []),
        ])
    }

    @Test("Accessory catalog contains all spec-required keys")
    func accessoryCatalogContainsSpecRequiredControls() {
        let keys = Set(TerminalKeyCatalog.accessoryItems.map(\.key))
        let required: Set<TerminalAllowedKey> = [
            .esc, .tab, .shiftTab, .ctrlC, .up, .down, .left, .right, .one, .two, .three, .y, .n,
        ]
        #expect(required.isSubset(of: keys))
    }
}
