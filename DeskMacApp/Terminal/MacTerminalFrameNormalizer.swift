import DeskCore
import Foundation

/// Normalizes wide ANSI horizontal separator rules from desktop-wide Herdr panes (160-240 cols)
/// so they render cleanly as crisp single-line rules inside a narrower macOS `SwiftTerm` window
/// without ugly multi-line wrapping, while preserving SGR colors and regular prose/tables untouched.
enum MacTerminalFrameNormalizer {
    private static let ruleCharacters: Set<Character> = [
        "─", "━", "═", "┄", "┅", "┈", "┉", "╌", "╍", "⎯", "―", "-", "=", "_",
    ]

    private static let boxRuleCharacters: Set<Character> = [
        "─", "━", "═", "┄", "┅", "┈", "┉", "╌", "╍", "⎯", "―",
    ]

    static func normalizeFrame(_ rawAnsi: String, targetColumns: Int) -> String {
        let clampedCols = max(24, targetColumns - 1)
        let normalizedNewlines = rawAnsi
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = normalizedNewlines.split(separator: "\n", omittingEmptySubsequences: false)
        var out: [String] = []
        out.reserveCapacity(lines.count)

        for rawLine in lines {
            let safeLine = stripTerminalQuerySequences(String(rawLine))
            out.append(normalizeLine(safeLine, maxCols: clampedCols))
        }
        return out.joined(separator: "\r\n")
    }

    static func normalizeSingleLine(_ rawLine: String, targetColumns: Int) -> String {
        let clampedCols = max(24, targetColumns - 1)
        let cleanLine = rawLine
            .replacingOccurrences(of: "\r\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        let safeLine = stripTerminalQuerySequences(cleanLine)
        return normalizeLine(safeLine, maxCols: clampedCols)
    }

    /// Strips ANSI CSI/OSC/DCS and 8-bit C1 device query sequences (e.g. `ESC[6n`, `ESC[c`, `U+009B 6n`, `ESC]10;?`)
    /// so feeding a captured terminal frame into `SwiftTerm` can never trigger automatic terminal reply bytes.
    static func stripTerminalQuerySequences(_ line: String) -> String {
        let hasControl = line.unicodeScalars.contains { s in
            s.value == 0x1B || (s.value >= 0x80 && s.value <= 0x9F)
        }
        guard hasControl else { return line }
        let tokens = tokenizeANSI(line)
        var out = ""
        out.reserveCapacity(line.count)
        for tok in tokens {
            switch tok {
            case .char(let ch):
                out.append(ch)
            case .ansi(let seq):
                if seq.hasPrefix("\u{1B}[") && seq.hasSuffix("m") {
                    // Preserve SGR color/style sequences only.
                    out.append(seq)
                }
                // Drop OSC, DCS, 8-bit C1 controls, and non-SGR CSI queries.
            }
        }
        return out
    }

    private static func normalizeLine(_ line: String, maxCols: Int) -> String {
        let visible = stripANSI(line)
        guard visible.count > maxCols else {
            return line
        }

        let trimmed = visible.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return line
        }

        // Case 1: Pure horizontal separator line (all identical or box-rule glyphs, length >= 12)
        if trimmed.count >= 12 && trimmed.allSatisfy({ ruleCharacters.contains($0) }) {
            let leadingSpaces = visible.prefix(while: { $0 == " " }).count
            let glyph = trimmed.first ?? "─"
            let leadANSI = leadingSGRPrefix(in: line)
            let clampedIndent = min(leadingSpaces, maxCols / 4)
            let ruleLen = max(8, maxCols - clampedIndent)
            let indent = String(repeating: " ", count: clampedIndent)
            return "\(leadANSI)\(indent)\(String(repeating: String(glyph), count: ruleLen))\u{1B}[0m"
        }

        // Case 2: Titled divider line ending with a long trailing run of box-drawing rule glyphs (e.g. `─── Status ─────────...`)
        if let normalized = clampTrailingBoxRuleRun(in: line, visibleLength: visible.count, maxCols: maxCols) {
            return normalized
        }

        return line
    }

    /// Trims excess trailing box-drawing rule glyphs on a single line so titled dividers fit on one line.
    private static func clampTrailingBoxRuleRun(in line: String, visibleLength: Int, maxCols: Int) -> String? {
        let excess = visibleLength - maxCols
        guard excess > 0 else { return nil }

        // Walk backwards skipping trailing ANSI escape sequences and trailing spaces to find a box-rule run.
        let tokens = tokenizeANSI(line)
        var trailingRuleIndices: [Int] = []
        var sawNonSpace = false

        for idx in stride(from: tokens.count - 1, through: 0, by: -1) {
            switch tokens[idx] {
            case .ansi:
                continue
            case .char(let ch):
                if !sawNonSpace && ch == " " {
                    continue
                }
                if boxRuleCharacters.contains(ch) {
                    sawNonSpace = true
                    trailingRuleIndices.append(idx)
                } else {
                    // Stop once we hit the title or content before the trailing rule
                    break
                }
            }
        }

        // Only clamp if there is an unmistakable trailing rule run (>= 12 box-rule chars)
        guard trailingRuleIndices.count >= 12 else { return nil }
        let keepCount = max(4, trailingRuleIndices.count - excess)
        let dropCount = trailingRuleIndices.count - keepCount
        guard dropCount > 0 else { return nil }

        let dropSet = Set(trailingRuleIndices.prefix(dropCount))
        var rebuilt = ""
        rebuilt.reserveCapacity(line.count)
        for (idx, tok) in tokens.enumerated() where !dropSet.contains(idx) {
            switch tok {
            case .ansi(let seq): rebuilt.append(seq)
            case .char(let ch): rebuilt.append(ch)
            }
        }
        return rebuilt
    }

    private enum Token {
        case ansi(String)
        case char(Character)
    }

    private static func tokenizeANSI(_ s: String) -> [Token] {
        var tokens: [Token] = []
        tokens.reserveCapacity(s.count)
        var idx = s.startIndex
        while idx < s.endIndex {
            let ch = s[idx]
            let firstScalar = ch.unicodeScalars.first?.value ?? 0
            if firstScalar >= 0x80 && firstScalar <= 0x9F {
                // 8-bit C1 control introducers (0x9B CSI, 0x9D OSC, 0x90 DCS, 0x98 SOS, 0x9E PM, 0x9F APC)
                let start = idx
                idx = s.index(after: idx)
                if firstScalar == 0x9B {
                    while idx < s.endIndex {
                        let scalar = s[idx].unicodeScalars.first?.value ?? 0
                        idx = s.index(after: idx)
                        if scalar >= 0x40 && scalar <= 0x7E { break }
                    }
                } else if firstScalar == 0x9D || firstScalar == 0x90 || firstScalar == 0x98 || firstScalar == 0x9E || firstScalar == 0x9F {
                    while idx < s.endIndex {
                        let scalar = s[idx].unicodeScalars.first?.value ?? 0
                        if scalar == 0x07 || scalar == 0x9C {
                            idx = s.index(after: idx)
                            break
                        }
                        if s[idx] == "\u{1B}" {
                            let afterEsc = s.index(after: idx)
                            if afterEsc < s.endIndex && s[afterEsc] == "\\" {
                                idx = s.index(after: afterEsc)
                                break
                            }
                        }
                        idx = s.index(after: idx)
                    }
                }
                tokens.append(.ansi(String(s[start..<idx])))
                continue
            }
            if ch == "\u{1B}" {
                let start = idx
                idx = s.index(after: idx)
                if idx < s.endIndex {
                    let next = s[idx]
                    if next == "[" {
                        // CSI: ESC [ <0x20..0x3F>* <0x40..0x7E>
                        idx = s.index(after: idx)
                        while idx < s.endIndex {
                            let scalar = s[idx].unicodeScalars.first?.value ?? 0
                            idx = s.index(after: idx)
                            if scalar >= 0x40 && scalar <= 0x7E {
                                break
                            }
                        }
                    } else if next == "]" || next == "P" || next == "X" || next == "^" || next == "_" {
                        // OSC / DCS / SOS / PM / APC: terminated by BEL (0x07), 8-bit ST (0x9C), or ST (ESC \)
                        idx = s.index(after: idx)
                        while idx < s.endIndex {
                            let scalar = s[idx].unicodeScalars.first?.value ?? 0
                            if scalar == 0x07 || scalar == 0x9C {
                                idx = s.index(after: idx)
                                break
                            }
                            if s[idx] == "\u{1B}" {
                                let afterEsc = s.index(after: idx)
                                if afterEsc < s.endIndex && s[afterEsc] == "\\" {
                                    idx = s.index(after: afterEsc)
                                    break
                                }
                            }
                            idx = s.index(after: idx)
                        }
                    } else {
                        idx = s.index(after: idx)
                    }
                }
                tokens.append(.ansi(String(s[start..<idx])))
            } else {
                tokens.append(.char(ch))
                idx = s.index(after: idx)
            }
        }
        return tokens
    }

    private static func stripANSI(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for tok in tokenizeANSI(s) {
            if case .char(let ch) = tok {
                out.append(ch)
            }
        }
        return out
    }

    private static func leadingSGRPrefix(in s: String) -> String {
        var prefix = ""
        for tok in tokenizeANSI(s) {
            switch tok {
            case .ansi(let seq):
                if seq.hasPrefix("\u{1B}[") && seq.hasSuffix("m") {
                    prefix.append(seq)
                }
            case .char(let ch):
                if ch != " " {
                    return prefix
                }
            }
        }
        return prefix
    }
}

/// Off-`@MainActor` ANSI normalizer & incremental diff planner for `MacTerminalView`.
///
/// Runs all ANSI tokenization and separator-rule clamping off `@MainActor` and keeps the raw lines, so a
/// `frame_diff` normalizes and repaints only the lines it changed (see `TerminalRowPatcher`).
actor MacTerminalFrameProcessor {
    private var rawLines: [String] = []
    private var patcher = TerminalRowPatcher()

    func processFullFrame(
        rawText: String,
        preSplitLines: [String]? = nil,
        targetColumns: Int,
        terminalRows: Int
    ) -> TerminalScreenUpdate {
        if let preSplitLines {
            rawLines = preSplitLines
        } else if rawText.isEmpty {
            rawLines = []
        } else {
            let normalizedNewlines = rawText
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            rawLines = normalizedNewlines
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
        }
        return render(targetColumns: targetColumns, terminalRows: terminalRows, redrawAll: true)
    }

    func processLineDiff(
        previousLineCount: Int,
        lineCount: Int,
        changedLines: [(index: Int, text: String)],
        fullFallbackText: String,
        targetColumns: Int,
        terminalRows: Int
    ) -> TerminalScreenUpdate {
        guard rawLines.count == previousLineCount,
              changedLines.allSatisfy({ $0.index >= 0 && $0.index < lineCount })
        else {
            return processFullFrame(
                rawText: fullFallbackText,
                targetColumns: targetColumns,
                terminalRows: terminalRows
            )
        }

        if rawLines.count < lineCount {
            rawLines.append(contentsOf: repeatElement("", count: lineCount - rawLines.count))
        } else if rawLines.count > lineCount {
            rawLines.removeLast(rawLines.count - lineCount)
        }
        for patch in changedLines {
            rawLines[patch.index] = patch.text
        }
        return render(targetColumns: targetColumns, terminalRows: terminalRows, redrawAll: false)
    }

    func currentFullRedraw(targetColumns: Int, terminalRows: Int) -> TerminalScreenUpdate? {
        guard !rawLines.isEmpty else { return nil }
        return render(targetColumns: targetColumns, terminalRows: terminalRows, redrawAll: true)
    }

    private func render(targetColumns: Int, terminalRows: Int, redrawAll: Bool) -> TerminalScreenUpdate {
        patcher.render(rawLines, columns: targetColumns, rows: terminalRows, redrawAll: redrawAll) {
            MacTerminalFrameNormalizer.normalizeSingleLine($0, targetColumns: targetColumns)
        }
    }
}
