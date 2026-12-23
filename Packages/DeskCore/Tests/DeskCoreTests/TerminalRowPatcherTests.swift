import Foundation
import Testing
@testable import DeskCore

@Suite("Terminal rows are patched in place")
struct TerminalRowPatcherTests {
    private static let start = ContinuousClock.now

    /// An agent's screen: tool output, a wide coloured line, a spinner, and a boxed prompt.
    private static func agentFrame(spinner: String, seconds: Int, prompt: String = "") -> [String] {
        [
            "\u{1B}[38;2;215;119;87m⏺\u{1B}[0m \u{1B}[1mBash\u{1B}[0m(swift test)",
            "  ⎿  \u{1B}[38;5;245mBuild complete! 142 tests passed\u{1B}[0m",
            "     \u{1B}[48;2;34;92;43m +  let result = processor.processLineDiff(previousLineCount: count)\u{1B}[0m",
            "",
            "\u{1B}[38;5;174m\(spinner) Pondering…\u{1B}[0m \u{1B}[2m(\(seconds)s · esc to interrupt)\u{1B}[0m",
            String(repeating: "─", count: 40),
            "❯ \(prompt)",
            String(repeating: "─", count: 40),
        ]
    }

    @Test("A ticking spinner repaints its own row and leaves the cursor where a full redraw does")
    func spinnerPatchesOneRow() {
        var patcher = TerminalRowPatcher()
        let first = patcher.render(Self.agentFrame(spinner: "✻", seconds: 1), columns: 40, rows: 24) { $0 }
        #expect(first.text.hasPrefix("\u{1B}[0m\u{1B}[2J\u{1B}[H"))

        // The third line takes two rows, so the spinner is on row 6.
        let spinner = Self.agentFrame(spinner: "✽", seconds: 2)
        let update = patcher.render(spinner, columns: 40, rows: 24) { $0 }
        #expect(update == .rowPatch("\u{1B}7\u{1B}[6;1H\u{1B}[0m\u{1B}[2K\u{1B}[6;1H\(spinner[4])\u{1B}8"))
    }

    @Test("Rows are counted from the bottom when the frame is taller than the screen")
    func tallFrameCountsFromBottom() {
        var patcher = TerminalRowPatcher()
        _ = patcher.render(Self.agentFrame(spinner: "✻", seconds: 1), columns: 40, rows: 5) { $0 }
        let update = patcher.render(Self.agentFrame(spinner: "✽", seconds: 2), columns: 40, rows: 5) { $0 }
        guard case .rowPatch(let patch) = update else {
            Issue.record("expected a patch")
            return
        }
        #expect(patch.hasPrefix("\u{1B}7\u{1B}[2;1H"))
    }

    @Test("Anything that could shift or hide a row redraws the whole frame")
    func uncertainChangesRedrawEverything() {
        let base = Self.agentFrame(spinner: "✻", seconds: 1)
        func update(
            _ change: (inout [String]) -> Void,
            from base: [String] = base,
            columns: Int = 40,
            rows: Int = 24,
            redrawAll: Bool = false
        ) -> TerminalScreenUpdate {
            var patcher = TerminalRowPatcher()
            _ = patcher.render(base, columns: 40, rows: 24) { $0 }
            var next = base
            change(&next)
            return patcher.render(next, columns: columns, rows: rows, redrawAll: redrawAll) { $0 }
        }
        func isPatch(_ update: TerminalScreenUpdate) -> Bool {
            if case .rowPatch = update { true } else { false }
        }
        let retitle: (inout [String]) -> Void = { $0[0] = "⏺ Read" }

        #expect(isPatch(update(retitle)))
        #expect(!isPatch(update(retitle, redrawAll: true)))
        #expect(!isPatch(update(retitle, columns: 41)))
        #expect(!isPatch(update(retitle, rows: 23)))
        #expect(!isPatch(update(retitle, rows: 0)))
        #expect(!isPatch(update { _ in }))
        #expect(!isPatch(update { $0.append("one more line") }))
        #expect(!isPatch(update { $0[0] = String(repeating: "a", count: 41) }))
        #expect(!isPatch(update { $0[0] = "a\ttab" }))
        #expect(!isPatch(update { $0[0] = "\u{1B}[3;1Hmoves the cursor" }))
        // 38 cells and an emoji that may take the 39th and 40th, or push the line to a second row.
        #expect(!isPatch(update { $0[0] = String(repeating: "a", count: 38) + "👩‍💻" }))
        #expect(isPatch(update { $0[0] = "漢字 👩‍💻 ✅" }))

        // The first line has scrolled off a screen of 5 rows.
        var patcher = TerminalRowPatcher()
        _ = patcher.render(base, columns: 40, rows: 5) { $0 }
        var next = base
        retitle(&next)
        #expect(!isPatch(patcher.render(next, columns: 40, rows: 5) { $0 }))
    }

    @Test("A full redraw follows after 24 patches or 3 seconds")
    func redrawBudget() {
        var patcher = TerminalRowPatcher()
        func isPatch(tick: Int, after seconds: Double) -> Bool {
            let frame = Self.agentFrame(spinner: "✻", seconds: tick)
            let now = Self.start + .seconds(seconds)
            if case .rowPatch = patcher.render(frame, columns: 80, rows: 24, now: now, normalize: { $0 }) { return true }
            return false
        }
        #expect(!isPatch(tick: 0, after: 0))
        for tick in 1...24 { #expect(isPatch(tick: tick, after: 0.1)) }
        #expect(!isPatch(tick: 25, after: 0.1))
        #expect(isPatch(tick: 26, after: 3))
        #expect(!isPatch(tick: 27, after: 3.1))
    }

    @Test("Only new and changed lines are normalized again")
    func normalizesChangedLinesOnly() {
        var patcher = TerminalRowPatcher()
        _ = patcher.render(["a", "b", "c"], columns: 40, rows: 24) { $0 }
        var normalized: [String] = []
        let update = patcher.render(["a", "x", "c"], columns: 40, rows: 24) {
            normalized.append($0)
            return $0.uppercased()
        }
        #expect(normalized == ["x"])
        #expect(update.text.contains("X"))
    }

    @Test("After every patch the screen equals a full redraw of the same frame")
    func patchesEqualFullRedraws() {
        var random = SeededRandom(state: 26)
        let words = ["alpha ", "beta", "── ", "⏺ ", "· ", "      ", "gamma delta "]
        let styles = ["\u{1B}[0m", "\u{1B}[m", "\u{1B}[1m", "\u{1B}[31m", "\u{1B}[39m", "\u{1B}[44m", "\u{1B}[49m", "\u{1B}[38;5;44m", "\u{1B}[48;2;1;2;3m", "\u{1B}[0;7m"]
        func line() -> String {
            (0..<Int.random(in: 0...9, using: &random)).map { _ in
                (Int.random(in: 0..<3, using: &random) == 0 ? styles : words).randomElement(using: &random)!
            }.joined() + (Bool.random(using: &random) ? "\u{1B}[0m" : "")
        }

        var patches = 0
        for _ in 0..<150 {
            let columns = Int.random(in: 10...40, using: &random)
            let rows = Int.random(in: 3...12, using: &random)
            var patcher = TerminalRowPatcher()
            var screen = Screen(columns: columns, rows: rows)
            var frame = (0..<Int.random(in: 1...14, using: &random)).map { _ in line() }
            screen.feed(patcher.render(frame, columns: columns, rows: rows) { $0 }.text)
            for _ in 0..<12 {
                frame[Int.random(in: 0..<frame.count, using: &random)] = line()
                let update = patcher.render(frame, columns: columns, rows: rows) { $0 }
                screen.feed(update.text)
                guard case .rowPatch = update else { continue }
                patches += 1
                var fresh = TerminalRowPatcher()
                var expected = Screen(columns: columns, rows: rows)
                expected.feed(fresh.render(frame, columns: columns, rows: rows) { $0 }.text)
                #expect(screen == expected, "\(frame)")
            }
        }
        #expect(patches > 100)
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The part of a terminal emulator the mirror relies on: wrapping, scrolling (new rows take the active
/// background), the erase commands, cursor addressing, and save and restore. One cell per character.
private struct Screen: Equatable {
    struct Cell: Equatable {
        var character: Character = " "
        var style: [String] = []
    }

    let columns: Int
    let rows: Int
    var cells: [[Cell]]
    var x = 0
    var y = 0
    var style: [String] = []
    /// Fresh and patched screens saved different positions; only the visible state is compared.
    var saved: (x: Int, y: Int, style: [String]) = (0, 0, [])

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        cells = Array(repeating: Array(repeating: Cell(), count: columns), count: rows)
    }

    static func == (a: Screen, b: Screen) -> Bool {
        a.cells == b.cells && a.x == b.x && a.y == b.y
    }

    private var blankRow: [Cell] {
        var background: String?
        for sequence in style {
            if ["44", "48;2;1;2;3"].contains(sequence) { background = sequence }
            if sequence == "49" { background = nil }
        }
        return Array(repeating: Cell(style: background.map { [$0] } ?? []), count: columns)
    }

    private mutating func lineFeed() {
        if y == rows - 1 {
            cells.removeFirst()
            cells.append(blankRow)
        } else {
            y += 1
        }
    }

    mutating func feed(_ text: String) {
        var rest = Substring(text).unicodeScalars
        while let scalar = rest.popFirst() {
            switch scalar {
            case "\r": x = 0
            case "\n": lineFeed()
            case "\u{1B}":
                switch rest.popFirst() {
                case "7": saved = (x, y, style)
                case "8": (x, y, style) = saved
                default: control(&rest)
                }
            default:
                if x == columns {
                    x = 0
                    lineFeed()
                }
                cells[y][x] = Cell(character: Character(scalar), style: style)
                x += 1
            }
        }
    }

    private mutating func control(_ rest: inout Substring.UnicodeScalarView) {
        var parameters = ""
        while let scalar = rest.popFirst() {
            switch scalar {
            case "m":
                if ["", "0"].contains(parameters) {
                    style = []
                } else if parameters.hasPrefix("0;") {
                    style = [String(parameters.dropFirst(2))]
                } else {
                    style.append(parameters)
                }
                return
            case "H":
                y = (parameters.split(separator: ";").first.flatMap { Int($0) } ?? 1) - 1
                x = 0
                return
            case "J":
                cells = Array(repeating: blankRow, count: rows)
                return
            case "K":
                cells[y] = blankRow
                return
            default:
                parameters.unicodeScalars.append(scalar)
            }
        }
    }
}
