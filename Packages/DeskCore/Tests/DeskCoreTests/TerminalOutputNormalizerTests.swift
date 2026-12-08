import Foundation
import Testing
@testable import DeskCore

@Suite("TerminalOutputNormalizer")
struct TerminalOutputNormalizerTests {
    @Test("Clamps wide plain box-drawing dividers to exact terminal column width")
    func clampsWidePlainBoxDrawingDividers() {
        let wideRule = String(repeating: "─", count: 200)
        let input = "Header line\n\(wideRule)\n> prompt\n\(wideRule)"

        let normalized = TerminalOutputNormalizer.normalize(input, columns: 46)
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        #expect(lines.count == 4)
        #expect(lines[0] == "Header line")
        #expect(lines[1] == String(repeating: "─", count: 46))
        #expect(lines[2] == "> prompt")
        #expect(lines[3] == String(repeating: "─", count: 46))
    }

    @Test("Preserves ANSI SGR color and style sequences around clamped dividers")
    func preservesAnsiSgrStyling() {
        let wideStyled = "\u{1B}[2m\u{1B}[38;5;240m" + String(repeating: "─", count: 185) + "\u{1B}[22m\u{1B}[39m\u{1B}[0m"
        let normalized = TerminalOutputNormalizer.normalize(wideStyled, columns: 42)

        let expected = "\u{1B}[2m\u{1B}[38;5;240m" + String(repeating: "─", count: 42) + "\u{1B}[22m\u{1B}[39m\u{1B}[0m"
        #expect(normalized == expected)
    }

    @Test("Preserves CRLF line endings and trailing erase-to-EOL sequences")
    func preservesCRLFAndEraseToEOL() {
        let rule = "\u{1B}[38;2;110;110;110m" + String(repeating: "━", count: 160) + "\u{1B}[0m\u{1B}[K"
        let input = "top\r\n\(rule)\r\nbottom\r\n"

        let normalized = TerminalOutputNormalizer.normalize(input, columns: 50)
        let expectedRule = "\u{1B}[38;2;110;110;110m" + String(repeating: "━", count: 50) + "\u{1B}[0m\u{1B}[K"
        #expect(normalized == "top\r\n\(expectedRule)\r\nbottom\r\n")
    }

    @Test("Normalizes all supported horizontal box-drawing and rule characters")
    func normalizesAllSupportedRuleCharacters() {
        let chars: [Character] = ["─", "━", "═", "┄", "┅", "┈", "┉", "-", "_", "⎯"]
        for ch in chars {
            let line = String(repeating: String(ch), count: 140)
            let out = TerminalOutputNormalizer.normalize(line, columns: 44)
            #expect(out == String(repeating: String(ch), count: 44))
        }
    }

    @Test("Does NOT alter mixed lines containing text, labels, tables, or corners")
    func preservesMixedLinesUnchanged() {
        let mixedLines = [
            "─── Status ──────────────────────────────────────────────────────────────────",
            "┌────────────────────────────────────────────────────────────────────────────┐",
            "├──────────────────────────┼──────────────────────────┤",
            "|--------------------------|--------------------------|",
            "  - Bullet item with a very long description that exceeds forty-six columns easily",
            "\u{1B}[36m─── Build Complete ────────────────────────────────────────────────────────\u{1B}[0m",
            "────   ────   ────   ────   ────   ────   ────   ────   ────   ────",
            String(repeating: " ", count: 120),
        ]

        for line in mixedLines {
            #expect(TerminalOutputNormalizer.normalize(line, columns: 46) == line)
        }
    }

    @Test("Leaves short and exact-width rules completely untouched")
    func preservesShortAndExactWidthRules() {
        let shortRule = String(repeating: "─", count: 12)
        let exactRule = String(repeating: "═", count: 46)
        let styledShort = "\u{1B}[90m" + String(repeating: "─", count: 20) + "\u{1B}[0m"

        #expect(TerminalOutputNormalizer.normalize(shortRule, columns: 46) == shortRule)
        #expect(TerminalOutputNormalizer.normalize(exactRule, columns: 46) == exactRule)
        #expect(TerminalOutputNormalizer.normalize(styledShort, columns: 46) == styledShort)
    }

    @Test("Handles leading/trailing spaces and desktop terminal screen-padding spaces cleanly")
    func handlesLeadingAndTrailingPadding() {
        // Symmetric 2-space inset divider
        let inset = "  " + String(repeating: "─", count: 180) + "  "
        #expect(TerminalOutputNormalizer.normalize(inset, columns: 46) == "  " + String(repeating: "─", count: 42) + "  ")

        // Left-aligned 2-space indent without trailing spaces
        let leftIndented = "  " + String(repeating: "━", count: 180)
        #expect(TerminalOutputNormalizer.normalize(leftIndented, columns: 46) == "  " + String(repeating: "━", count: 44))

        // Full-width rule followed by desktop PTY trailing screen-padding spaces
        let trailingPadded = "\u{1B}[90m" + String(repeating: "─", count: 160) + "\u{1B}[0m" + String(repeating: " ", count: 40)
        #expect(TerminalOutputNormalizer.normalize(trailingPadded, columns: 48) == "\u{1B}[90m" + String(repeating: "─", count: 48) + "\u{1B}[0m")

        // Short rule padded out past mobile width by desktop PTY trailing spaces
        let shortWithPadding = String(repeating: "─", count: 20) + String(repeating: " ", count: 120)
        #expect(TerminalOutputNormalizer.normalize(shortWithPadding, columns: 48) == String(repeating: "─", count: 20))
    }

    @Test("Adapts dynamically across different column widths and invalid widths")
    func adaptsToDynamicColumnWidths() {
        let raw = "\u{1B}[38;5;242m" + String(repeating: "─", count: 220) + "\u{1B}[0m"

        #expect(TerminalOutputNormalizer.normalize(raw, columns: 34) == "\u{1B}[38;5;242m" + String(repeating: "─", count: 34) + "\u{1B}[0m")
        #expect(TerminalOutputNormalizer.normalize(raw, columns: 48) == "\u{1B}[38;5;242m" + String(repeating: "─", count: 48) + "\u{1B}[0m")
        #expect(TerminalOutputNormalizer.normalize(raw, columns: 80) == "\u{1B}[38;5;242m" + String(repeating: "─", count: 80) + "\u{1B}[0m")
        #expect(TerminalOutputNormalizer.normalize(raw, columns: 220) == raw)
        #expect(TerminalOutputNormalizer.normalize(raw, columns: 0) == raw)
    }

    @Test("Leaves lines with non-SGR cursor control escape sequences untouched")
    func preservesNonSGREscapeSequences() {
        let cursorMoved = "\u{1B}[10;1H" + String(repeating: "─", count: 160)
        #expect(TerminalOutputNormalizer.normalize(cursorMoved, columns: 46) == cursorMoved)
    }

    @Test("Deduplicates per-character repeated SGR sequences without losing final reset")
    func deduplicatesPerCharacterSGR() {
        let perChar = String(repeating: "\u{1B}[90m─", count: 100) + "\u{1B}[0m"
        let out = TerminalOutputNormalizer.normalize(perChar, columns: 40)
        #expect(out == "\u{1B}[90m" + String(repeating: "─", count: 40) + "\u{1B}[0m")

        // Alternating SGR colors collapsed cleanly before final reset
        let alternating = String(repeating: "\u{1B}[90m─\u{1B}[37m─", count: 60) + "\u{1B}[0m"
        let altOut = TerminalOutputNormalizer.normalize(alternating, columns: 6)
        #expect(altOut == "\u{1B}[90m─\u{1B}[37m─\u{1B}[90m─\u{1B}[37m─\u{1B}[90m─\u{1B}[37m─\u{1B}[0m")

        // Erase-to-EOL in the middle of a line leaves the line untouched
        let midErase = String(repeating: "─", count: 30) + "\u{1B}[K" + String(repeating: "─", count: 50)
        #expect(TerminalOutputNormalizer.normalize(midErase, columns: 40) == midErase)
    }
}
