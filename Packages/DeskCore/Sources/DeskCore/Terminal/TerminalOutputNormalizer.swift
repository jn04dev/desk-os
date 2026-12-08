import Foundation

/// Normalizes wide horizontal box-drawing / separator lines in ANSI terminal snapshots
/// so full-width rules drawn for wide desktop panes (~180-220 cols) render as a single
/// clean line on narrow mobile viewports (~42-50 cols) instead of wrapping into 4-8 lines.
public enum TerminalOutputNormalizer {
    /// Visible horizontal box-drawing and rule characters recognized as pure divider rules.
    public static let horizontalRuleCharacters: Set<Character> = [
        "─", // U+2500 BOX DRAWINGS LIGHT HORIZONTAL
        "━", // U+2501 BOX DRAWINGS HEAVY HORIZONTAL
        "═", // U+2550 BOX DRAWINGS DOUBLE HORIZONTAL
        "┄", // U+2504 BOX DRAWINGS LIGHT TRIPLE DASH HORIZONTAL
        "┅", // U+2505 BOX DRAWINGS HEAVY TRIPLE DASH HORIZONTAL
        "┈", // U+2508 BOX DRAWINGS LIGHT QUADRUPLE DASH HORIZONTAL
        "┉", // U+2509 BOX DRAWINGS HEAVY QUADRUPLE DASH HORIZONTAL
        "╌", // U+254C BOX DRAWINGS LIGHT DOUBLE DASH HORIZONTAL
        "╍", // U+254D BOX DRAWINGS HEAVY DOUBLE DASH HORIZONTAL
        "-", // U+002D HYPHEN-MINUS
        "_", // U+005F LOW LINE
        "⎯", // U+23AF HORIZONTAL LINE EXTENSION
    ]

    private static let minimumRuleCharacters = 2
    private static let maximumPreservedIndent = 4

    /// Clamps any pure horizontal divider line whose visible width exceeds `columns`
    /// down to fit within `columns` while preserving ANSI SGR color/style sequences
    /// and leaving all non-rule, mixed, and already-fitting lines completely unchanged.
    public static func normalize(_ input: String, columns: Int) -> String {
        guard columns > 0, !input.isEmpty else { return input }

        var result = ""
        result.reserveCapacity(input.count)

        var lineStart = input.startIndex
        var idx = input.startIndex
        let end = input.endIndex

        while idx < end {
            let ch = input[idx]
            if ch == "\n" || ch == "\r\n" {
                let line = input[lineStart..<idx]
                result.append(contentsOf: normalizeLine(line, columns: columns))
                result.append(ch)
                idx = input.index(after: idx)
                lineStart = idx
            } else {
                idx = input.index(after: idx)
            }
        }

        if lineStart < end {
            let trailingLine = input[lineStart..<end]
            result.append(contentsOf: normalizeLine(trailingLine, columns: columns))
        }

        return result
    }

    // MARK: - Single-Line Normalizer

    private enum LineToken {
        case sgr(Substring)
        case eraseToEOL(Substring)
        case visible(Character)
    }

    private static func normalizeLine(_ line: Substring, columns: Int) -> Substring {
        // Fast path: if total scalar count is already <= columns, visible width cannot exceed columns.
        if line.count <= columns {
            return line
        }

        guard let tokens = tokenizeIfPlainOrSGR(line) else {
            return line
        }

        var visibleCount = 0
        var leadingSpaces = 0
        var ruleCount = 0
        var trailingSpaces = 0
        var state: Int = 0 // 0 = leading spaces, 1 = rule chars, 2 = trailing spaces
        var sawEraseToEOL = false

        for token in tokens {
            switch token {
            case .sgr:
                continue
            case .eraseToEOL:
                sawEraseToEOL = true
            case .visible(let ch):
                if sawEraseToEOL {
                    return line
                }
                visibleCount += 1
                if ch == " " {
                    if state == 0 {
                        leadingSpaces += 1
                    } else {
                        state = 2
                        trailingSpaces += 1
                    }
                } else if horizontalRuleCharacters.contains(ch) {
                    if state == 2 {
                        // Space inside the rule -> not a single contiguous divider.
                        return line
                    }
                    state = 1
                    ruleCount += 1
                } else {
                    // Mixed line with non-rule visible content: leave untouched.
                    return line
                }
            }
        }

        guard visibleCount > columns, ruleCount >= minimumRuleCharacters else {
            return line
        }

        // Decide how many leading spaces, rule chars, and trailing spaces to emit within `columns`.
        let keepLeading: Int
        let keepTrailing: Int
        let keepRule: Int

        if leadingSpaces > 0,
           leadingSpaces <= maximumPreservedIndent,
           columns > leadingSpaces + minimumRuleCharacters
        {
            keepLeading = leadingSpaces
            if trailingSpaces > 0,
               trailingSpaces <= leadingSpaces,
               columns > keepLeading + trailingSpaces + minimumRuleCharacters
            {
                keepTrailing = trailingSpaces
            } else {
                keepTrailing = 0
            }
            let budget = columns - keepLeading - keepTrailing
            keepRule = min(ruleCount, budget)
        } else {
            keepLeading = 0
            keepTrailing = 0
            keepRule = min(ruleCount, columns)
        }

        let ruleStart = leadingSpaces
        let ruleKeepEnd = leadingSpaces + keepRule
        let trailingStart = leadingSpaces + ruleCount
        let trailingKeepEnd = trailingStart + keepTrailing

        var output = ""
        output.reserveCapacity(min(line.count, columns * 4 + 32))

        var visibleIndex = 0
        var lastEmittedSGR: Substring?
        var pendingSkippedSGRs: [Substring] = []
        var skippedRegionSGRCount = 0

        func flushPendingSGRs() {
            for seq in pendingSkippedSGRs {
                if seq != lastEmittedSGR {
                    output.append(contentsOf: seq)
                    lastEmittedSGR = seq
                }
            }
            pendingSkippedSGRs.removeAll(keepingCapacity: true)
            skippedRegionSGRCount = 0
        }

        for token in tokens {
            switch token {
            case .sgr(let seq):
                if seq == "\u{1B}[0m" || seq == "\u{1B}[m" {
                    if skippedRegionSGRCount > 0 {
                        pendingSkippedSGRs.removeFirst(skippedRegionSGRCount)
                        skippedRegionSGRCount = 0
                    }
                    if pendingSkippedSGRs.last != seq {
                        pendingSkippedSGRs.append(seq)
                    }
                } else if pendingSkippedSGRs.last != seq {
                    pendingSkippedSGRs.append(seq)
                }
            case .eraseToEOL(let seq):
                flushPendingSGRs()
                output.append(contentsOf: seq)
            case .visible(let ch):
                let keep =
                    (visibleIndex < keepLeading)
                    || (visibleIndex >= ruleStart && visibleIndex < ruleKeepEnd)
                    || (visibleIndex >= trailingStart && visibleIndex < trailingKeepEnd)

                if keep {
                    flushPendingSGRs()
                    output.append(ch)
                } else {
                    skippedRegionSGRCount = pendingSkippedSGRs.count
                }
                visibleIndex += 1
            }
        }

        // Preserve any trailing SGR style/reset sequences (for example `\u{1B}[0m`) so color state never leaks.
        flushPendingSGRs()

        return Substring(output)
    }

    /// Tokenizes a single line into SGR sequences, optional erase-to-EOL sequences, and visible characters.
    /// Returns `nil` if the line contains non-SGR escape sequences or C0 control characters so those lines stay untouched.
    private static func tokenizeIfPlainOrSGR(_ line: Substring) -> [LineToken]? {
        var tokens: [LineToken] = []
        tokens.reserveCapacity(min(line.count, 256))

        let scalars = line.unicodeScalars
        var i = scalars.startIndex
        let end = scalars.endIndex

        while i < end {
            let scalar = scalars[i]

            if scalar.value == 0x1B {
                // Parse CSI escape sequence: ESC [ <params> <final>
                let nextIdx = scalars.index(after: i)
                guard nextIdx < end, scalars[nextIdx].value == 0x5B else { // '['
                    return nil
                }
                var j = scalars.index(after: nextIdx)
                let paramsStart = j
                while j < end {
                    let v = scalars[j].value
                    if (v >= 0x30 && v <= 0x39) || v == 0x3B || v == 0x3A { // 0-9 ; :
                        j = scalars.index(after: j)
                    } else {
                        break
                    }
                }
                guard j < end else { return nil }
                let finalByte = scalars[j].value
                let seqEnd = scalars.index(after: j)
                let seq = line[i..<seqEnd]

                if finalByte == 0x6D { // 'm' -> SGR
                    tokens.append(.sgr(seq))
                } else if finalByte == 0x4B { // 'K' -> Erase in Line (only empty or '0' parameter)
                    let params = line[paramsStart..<j]
                    guard params.isEmpty || params == "0" else { return nil }
                    tokens.append(.eraseToEOL(seq))
                } else {
                    return nil
                }

                i = seqEnd
                continue
            }

            // Refuse raw C0 control characters (for example CR, TAB, BEL) so dynamic control lines stay untouched.
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return nil
            }

            // Advance one full Swift Character (extended grapheme cluster) from this scalar index.
            let charEnd = line.index(after: i)
            let ch = line[i]
            tokens.append(.visible(ch))
            i = charEnd
        }

        return tokens
    }
}
