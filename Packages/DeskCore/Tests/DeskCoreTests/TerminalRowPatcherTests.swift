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
        let styles = ["\u{1B}[0m", "\u{1B}[m", "\u{1B}[1m", "\u{1B}[31m", "\u{1B}[39m", "\u{1B}[44m", "\u{1B}[49m", "\u{1B}[38;5;44m", "\u{1B}[48;2;1;2;3m", "\u{1B}[0;7m",
                      "\u{1B}[2;3;9m", "\u{1B}[22m", "\u{1B}[4:3m", "\u{1B}[24m", "\u{1B}[58;5;3m", "\u{1B}[95m", "\u{1B}[48:5:7m",
                      "\u{1B}[38:2::9:8:7m", "\u{1B}[1;4;38;5;200;104m", "\u{1B}[10m"]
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

    // MARK: Style state

    private static func style(_ sequences: String...) -> TerminalSGRStyle {
        var style = TerminalSGRStyle()
        for sequence in sequences { style.apply(Substring(sequence)) }
        return style
    }

    @Test("A style is what the sequences add up to, not the sequences")
    func styleIsTheirEffect() {
        #expect(Self.style("31", "32", "38;5;9").restoringSequences == "\u{1B}[38;5;9m")
        #expect(Self.style("1", "2", "22", "4", "24", "44", "49", "58;2;1;2;3", "59") == Self.style())
        #expect(Self.style("1;31;44", "0") == Self.style())
        #expect(Self.style("31", "").restoringSequences == "")
        #expect(Self.style("31;0;1").restoringSequences == "\u{1B}[1m")
        // The numbers of a colour are not codes: 38;5;44 is no background and 38;2;0;0;0 no reset.
        #expect(!Self.style("38;5;44").hasBackground)
        #expect(Self.style("1", "38;2;0;0;0").restoringSequences == "\u{1B}[1m\u{1B}[38;2;0;0;0m")
        #expect(Self.style("38:5:44") == Self.style("38;5;44"))
        #expect(Self.style("48:2::1:2:3") == Self.style("48:2:1:2:3"))
        #expect(Self.style("48:2::1:2:3").hasBackground)
        #expect(Self.style("4:3").restoringSequences == "\u{1B}[4:3m")
        #expect(Self.style("4:3", "4:0") == Self.style())

        // Restoring a style and reading it back gives the same style.
        let all = Self.style("1;2;3;4:5;5;6;7;8;9;53", "95", "48;2;250;251;252", "58;5;201")
        var restored = TerminalSGRStyle()
        for sequence in (all.restoringSequences ?? "").split(separator: "\u{1B}[") {
            restored.apply(sequence.dropLast())
        }
        #expect(restored == all)
    }

    @Test("A parameter nobody can account for makes the style uncertain until the next reset", arguments: [
        "10", "38;7;1", "38;5", "38;5;256", "48:9:1", "4:9", "1:2", Array(repeating: "1", count: 33).joined(separator: ";"),
    ])
    func unknownParameters(parameter: String) {
        #expect(!Self.style(parameter, "31").isCertain)
        #expect(Self.style(parameter, "31").restoringSequences == nil)
        #expect(Self.style(parameter, "0", "31") == Self.style("31"))
    }

    @Test("A changed row that starts with an uncertain style redraws the whole frame, and so does one after it")
    func uncertainStyleRedraws() {
        for unknown in ["10", "11"] {
            var patcher = TerminalRowPatcher()
            _ = patcher.render(["\u{1B}[10mone", "two", "three"], columns: 40, rows: 24) { $0 }
            let next = ["\u{1B}[\(unknown)mone", "two", unknown == "10" ? "3" : "three"]
            guard case .fullRedraw = patcher.render(next, columns: 40, rows: 24, normalize: { $0 }) else {
                Issue.record("expected a full redraw for \(unknown)")
                continue
            }
        }
    }

    /// The state used to keep every sequence since the last reset, so this frame needed memory that grew
    /// with the square of its length.
    @Test("A long frame that changes colour on every line and never resets keeps bounded state and patches")
    func neverResetStaysBounded() throws {
        let count = 40_000
        func line(_ n: Int, _ text: String = "row") -> String {
            "\u{1B}[38;2;\(n % 256);\(n / 256 % 256);7m\u{1B}[48;5;\(n % 256)m\u{1B}[\(n % 9 + 1)m\(text) \(n)"
        }
        var style = TerminalSGRStyle()
        var longest = 0
        for n in 0..<count {
            style.apply("38;2;\(n % 256);\(n / 256 % 256);7")
            style.apply("48;5;\(n % 256)")
            style.apply("\(n % 9 + 1)")
            longest = max(longest, try #require(style.restoringSequences).utf8.count)
        }
        #expect(longest < 160)
        #expect(MemoryLayout<TerminalSGRStyle>.size <= 32, "the style holds no heap storage")

        // The last line sets no background of its own, so the row that scrolls in is the certain case.
        var frame = (0..<count).map { line($0) }
        frame.append("\u{1B}[49mstatus")
        frame.append("prompt")
        var patcher = TerminalRowPatcher()
        let full = patcher.render(frame, columns: 80, rows: 24) { $0 }
        #expect(full.text.utf8.count < frame.reduce(100) { $0 + $1.utf8.count + 2 })

        frame[count + 1] = "prompt!"
        let update = patcher.render(frame, columns: 80, rows: 24) { $0 }
        guard case .rowPatch(let patch) = update else {
            Issue.record("expected a patch")
            return
        }
        #expect(patch.utf8.count < 256)
        #expect(patch.hasSuffix("prompt!"))
        #expect(patch.contains("\u{1B}[38;2;"), "the row keeps the colour that is still open")
    }

    @Test("An unknown extended colour sub-parameter stays uncertain even when followed by zeros")
    func unknownExtendedColorSubparameterStaysUncertain() {
        var style = TerminalSGRStyle()
        style.apply("38;3;0;0;0")
        #expect(!style.isCertain)
        #expect(style.restoringSequences == nil)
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
        var style = Style()
    }

    /// Attribute -> its value, read from the sequences independently of `TerminalSGRStyle`.
    struct Style: Equatable {
        var values: [String: String] = [:]

        mutating func apply(_ parameters: String) {
            var codes = parameters.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
            while !codes.isEmpty {
                let code = codes.removeFirst()
                let parts = code.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                let target = ["38": "text", "48": "background", "58": "underline colour"][parts[0]]
                if let target, parts.count > 1 {
                    values[target] = parts.dropFirst().filter { !$0.isEmpty }.joined(separator: ";")
                } else if let target {
                    let count = codes[0] == "5" ? 2 : 4
                    values[target] = codes.prefix(count).joined(separator: ";")
                    codes.removeFirst(count)
                } else {
                    switch code {
                    case "", "0": values = [:]
                    case "1", "2", "3", "5", "7", "8", "9": values[code] = "on"
                    case "4": values["underline"] = "1"
                    case "4:3": values["underline"] = "3"
                    case "22": (values["1"], values["2"]) = (nil, nil)
                    case "24": values["underline"] = nil
                    case "39": values["text"] = nil
                    case "49": values["background"] = nil
                    case "31", "95": values["text"] = code
                    case "44", "104": values["background"] = code
                    case "10": break
                    default: Issue.record("the test screen does not know SGR \(code)")
                    }
                }
            }
        }
    }

    let columns: Int
    let rows: Int
    var cells: [[Cell]]
    var x = 0
    var y = 0
    var style = Style()
    /// Fresh and patched screens saved different positions; only the visible state is compared.
    var saved: (x: Int, y: Int, style: Style) = (0, 0, Style())

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        cells = Array(repeating: Array(repeating: Cell(), count: columns), count: rows)
    }

    static func == (a: Screen, b: Screen) -> Bool {
        a.cells == b.cells && a.x == b.x && a.y == b.y
    }

    private var blankRow: [Cell] {
        let background = style.values.filter { $0.key == "background" }
        return Array(repeating: Cell(style: Style(values: background)), count: columns)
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
                style.apply(parameters)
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
