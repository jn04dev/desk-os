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
            out.append(normalizeLine(safeLine, maxCols: clampedCols).normalized)
        }
        return out.joined(separator: "\r\n")
    }

    static func normalizeSingleLine(_ rawLine: String, targetColumns: Int) -> (normalized: String, visibleWidth: Int, isAsciiOnly: Bool, endsWithOpenSGR: Bool) {
        let clampedCols = max(24, targetColumns - 1)
        let cleanLine = rawLine
            .replacingOccurrences(of: "\r\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        let safeLine = stripTerminalQuerySequences(cleanLine)
        let res = normalizeLine(safeLine, maxCols: clampedCols)
        let safety = analyzeLinePatchSafety(res.normalized)
        return (res.normalized, res.visibleWidth, safety.isAsciiOnly, safety.endsWithOpenSGR)
    }

    /// Inspects a normalized line (which contains only printable text and SGR `ESC[...m` sequences)
    /// to verify whether it is strictly single-cell printable ASCII and whether it leaves an SGR
    /// style open across the line break.
    static func analyzeLinePatchSafety(_ line: String) -> (isAsciiOnly: Bool, endsWithOpenSGR: Bool) {
        let tokens = tokenizeANSI(line)
        var isAsciiOnly = true
        var activeStyle = false
        for tok in tokens {
            switch tok {
            case .char(let ch):
                if ch.unicodeScalars.count != 1 {
                    isAsciiOnly = false
                } else if let scalar = ch.unicodeScalars.first {
                    if scalar.value < 0x20 || scalar.value >= 0x7F {
                        isAsciiOnly = false
                    }
                }
            case .ansi(let seq):
                if seq == "\u{1B}[0m" || seq == "\u{1B}[m" {
                    activeStyle = false
                } else if seq.hasPrefix("\u{1B}[") && seq.hasSuffix("m") {
                    activeStyle = true
                } else {
                    isAsciiOnly = false
                }
            }
        }
        return (isAsciiOnly, activeStyle)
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

    private static func normalizeLine(_ line: String, maxCols: Int) -> (normalized: String, visibleWidth: Int) {
        let visible = stripANSI(line)
        guard visible.count > maxCols else {
            return (line, visible.count)
        }

        let trimmed = visible.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return (line, visible.count)
        }

        // Case 1: Pure horizontal separator line (all identical or box-rule glyphs, length >= 12)
        if trimmed.count >= 12 && trimmed.allSatisfy({ ruleCharacters.contains($0) }) {
            let leadingSpaces = visible.prefix(while: { $0 == " " }).count
            let glyph = trimmed.first ?? "─"
            let leadANSI = leadingSGRPrefix(in: line)
            let clampedIndent = min(leadingSpaces, maxCols / 4)
            let ruleLen = max(8, maxCols - clampedIndent)
            let indent = String(repeating: " ", count: clampedIndent)
            let result = "\(leadANSI)\(indent)\(String(repeating: String(glyph), count: ruleLen))\u{1B}[0m"
            return (result, clampedIndent + ruleLen)
        }

        // Case 2: Titled divider line ending with a long trailing run of box-drawing rule glyphs (e.g. `─── Status ─────────...`)
        if let normalized = clampTrailingBoxRuleRun(in: line, visibleLength: visible.count, maxCols: maxCols) {
            return (normalized, min(visible.count, maxCols))
        }

        return (line, visible.count)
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

/// Prepared terminal ANSI payload ready to feed straight into `SwiftTerm.TerminalView`.
enum MacTerminalRenderPayload: Sendable, Equatable {
    case fullRedraw(String)
    case incrementalPatch(String)

    var text: String {
        switch self {
        case .fullRedraw(let s), .incrementalPatch(let s):
            return s
        }
    }
}

/// Off-`@MainActor` ANSI normalizer & incremental diff planner for `MacTerminalView`.
///
/// Runs all ANSI tokenization and separator-rule clamping off `@MainActor`, caches normalized lines
/// across frames so `frame_diff` only normalizes changed lines, and emits cursor-addressed ANSI
/// updates (`ESC[<row>;1H ESC[2K ESC[0m<line>`) when line count is unchanged and no lines wrap or
/// scroll off-screen (falling back cleanly to a full redraw whenever layout shifts).
actor MacTerminalFrameProcessor {
    private static let maxIncrementalPatchesBeforeResync = 24
    private static let maxIncrementalIntervalBeforeResync: Duration = .seconds(3)

    private var rawLines: [String] = []
    private var normalizedLines: [String] = []
    private var visibleWidths: [Int] = []
    private var lineIsAsciiOnly: [Bool] = []
    private var lineEndsWithOpenSGR: [Bool] = []
    private var lastTargetColumns: Int = 0
    private var lastTerminalRows: Int = 0
    private var hasRenderedFullFrame: Bool = false
    private var patchesSinceFullRedraw: Int = 0
    private var lastFullRedrawTime: ContinuousClock.Instant?

    func reset() {
        rawLines.removeAll(keepingCapacity: false)
        normalizedLines.removeAll(keepingCapacity: false)
        visibleWidths.removeAll(keepingCapacity: false)
        lineIsAsciiOnly.removeAll(keepingCapacity: false)
        lineEndsWithOpenSGR.removeAll(keepingCapacity: false)
        lastTargetColumns = 0
        lastTerminalRows = 0
        hasRenderedFullFrame = false
        patchesSinceFullRedraw = 0
        lastFullRedrawTime = nil
    }

    func processFullFrame(
        rawText: String,
        preSplitLines: [String]? = nil,
        targetColumns: Int,
        terminalRows: Int
    ) -> MacTerminalRenderPayload {
        let cols = max(24, targetColumns)
        let incomingRaw: [String]
        if let preSplitLines {
            incomingRaw = preSplitLines
        } else if rawText.isEmpty {
            incomingRaw = []
        } else {
            let normalizedNewlines = rawText
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            incomingRaw = normalizedNewlines
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
        }

        let canReuseNormalized = (cols == lastTargetColumns)
        var nextNormalized: [String] = []
        var nextWidths: [Int] = []
        var nextAscii: [Bool] = []
        var nextOpenSGR: [Bool] = []
        nextNormalized.reserveCapacity(incomingRaw.count)
        nextWidths.reserveCapacity(incomingRaw.count)
        nextAscii.reserveCapacity(incomingRaw.count)
        nextOpenSGR.reserveCapacity(incomingRaw.count)

        for (idx, line) in incomingRaw.enumerated() {
            if canReuseNormalized, idx < rawLines.count, rawLines[idx] == line {
                nextNormalized.append(normalizedLines[idx])
                nextWidths.append(visibleWidths[idx])
                nextAscii.append(lineIsAsciiOnly[idx])
                nextOpenSGR.append(lineEndsWithOpenSGR[idx])
            } else {
                let result = MacTerminalFrameNormalizer.normalizeSingleLine(line, targetColumns: cols)
                nextNormalized.append(result.normalized)
                nextWidths.append(result.visibleWidth)
                nextAscii.append(result.isAsciiOnly)
                nextOpenSGR.append(result.endsWithOpenSGR)
            }
        }

        self.rawLines = incomingRaw
        self.normalizedLines = nextNormalized
        self.visibleWidths = nextWidths
        self.lineIsAsciiOnly = nextAscii
        self.lineEndsWithOpenSGR = nextOpenSGR
        self.lastTargetColumns = cols
        self.lastTerminalRows = terminalRows
        return emitFullRedraw()
    }

    func processLineDiff(
        previousLineCount: Int,
        lineCount: Int,
        changedLines: [(index: Int, text: String)],
        fullFallbackText: String,
        targetColumns: Int,
        terminalRows: Int
    ) -> MacTerminalRenderPayload {
        let cols = max(24, targetColumns)
        guard hasRenderedFullFrame,
              cols == lastTargetColumns,
              terminalRows == lastTerminalRows,
              rawLines.count == previousLineCount
        else {
            return processFullFrame(
                rawText: fullFallbackText,
                targetColumns: cols,
                terminalRows: terminalRows
            )
        }

        if rawLines.count < lineCount {
            let delta = lineCount - rawLines.count
            rawLines.append(contentsOf: repeatElement("", count: delta))
            normalizedLines.append(contentsOf: repeatElement("", count: delta))
            visibleWidths.append(contentsOf: repeatElement(0, count: delta))
            lineIsAsciiOnly.append(contentsOf: repeatElement(true, count: delta))
            lineEndsWithOpenSGR.append(contentsOf: repeatElement(false, count: delta))
        } else if rawLines.count > lineCount {
            let delta = rawLines.count - lineCount
            rawLines.removeLast(delta)
            normalizedLines.removeLast(delta)
            visibleWidths.removeLast(delta)
            lineIsAsciiOnly.removeLast(delta)
            lineEndsWithOpenSGR.removeLast(delta)
        }

        // Capture whether any line left an SGR style open BEFORE applying this batch.
        let hadOpenSGRBefore = lineEndsWithOpenSGR.contains(true)

        // Normalize ONLY changed lines off @MainActor.
        var validChangedIndices: [Int] = []
        validChangedIndices.reserveCapacity(changedLines.count)
        for patch in changedLines {
            guard patch.index >= 0, patch.index < lineCount else {
                return processFullFrame(
                    rawText: fullFallbackText,
                    targetColumns: cols,
                    terminalRows: terminalRows
                )
            }
            rawLines[patch.index] = patch.text
            let result = MacTerminalFrameNormalizer.normalizeSingleLine(patch.text, targetColumns: cols)
            normalizedLines[patch.index] = result.normalized
            visibleWidths[patch.index] = result.visibleWidth
            lineIsAsciiOnly[patch.index] = result.isAsciiOnly
            lineEndsWithOpenSGR[patch.index] = result.endsWithOpenSGR
            validChangedIndices.append(patch.index)
        }

        let resyncIntervalElapsed: Bool = {
            guard let lastFullRedrawTime else { return true }
            return (ContinuousClock.now - lastFullRedrawTime) >= Self.maxIncrementalIntervalBeforeResync
        }()

        // Cursor-addressed incremental update is safe only when:
        // 1. Line count and viewport dimensions are unchanged and within live rows (no scrollback shift),
        // 2. Periodic full-frame resync budget has not expired,
        // 3. Every line is strictly single-cell ASCII and fits within `cols` (no wide-glyph or wrap shift),
        // 4. No line above the highest patched row leaves an unclosed SGR style (so leading ESC[0m never drops style).
        let noCarriedSGR = !hadOpenSGRBefore && !lineEndsWithOpenSGR.contains(true)
        let canPatchInPlace = targetColumns >= 24
            && !resyncIntervalElapsed
            && patchesSinceFullRedraw < Self.maxIncrementalPatchesBeforeResync
            && lineCount == previousLineCount
            && lineCount > 0
            && terminalRows > 0
            && lineCount <= terminalRows
            && !validChangedIndices.isEmpty
            && visibleWidths.allSatisfy { $0 <= cols }
            && lineIsAsciiOnly.allSatisfy { $0 }
            && noCarriedSGR

        if canPatchInPlace {
            patchesSinceFullRedraw += 1
            var patch = ""
            patch.reserveCapacity(validChangedIndices.count * 64)
            for idx in validChangedIndices {
                patch.append("\u{1B}[\(idx + 1);1H\u{1B}[2K\u{1B}[0m")
                patch.append(normalizedLines[idx])
            }
            return .incrementalPatch(patch)
        }

        return emitFullRedraw()
    }

    func currentFullRedraw(targetColumns: Int, terminalRows: Int) -> MacTerminalRenderPayload? {
        guard !rawLines.isEmpty else { return nil }
        let cols = max(24, targetColumns)
        if cols != lastTargetColumns {
            recomputeAllNormalized(targetColumns: cols)
        }
        lastTerminalRows = terminalRows
        return emitFullRedraw()
    }

    func reprocessForResize(targetColumns: Int, terminalRows: Int) -> MacTerminalRenderPayload? {
        let cols = max(24, targetColumns)
        guard !rawLines.isEmpty, cols != lastTargetColumns || terminalRows != lastTerminalRows else {
            return nil
        }
        if cols != lastTargetColumns {
            recomputeAllNormalized(targetColumns: cols)
        }
        lastTerminalRows = terminalRows
        return emitFullRedraw()
    }

    private func recomputeAllNormalized(targetColumns cols: Int) {
        var nextNormalized: [String] = []
        var nextWidths: [Int] = []
        var nextAscii: [Bool] = []
        var nextOpenSGR: [Bool] = []
        nextNormalized.reserveCapacity(rawLines.count)
        nextWidths.reserveCapacity(rawLines.count)
        nextAscii.reserveCapacity(rawLines.count)
        nextOpenSGR.reserveCapacity(rawLines.count)
        for line in rawLines {
            let result = MacTerminalFrameNormalizer.normalizeSingleLine(line, targetColumns: cols)
            nextNormalized.append(result.normalized)
            nextWidths.append(result.visibleWidth)
            nextAscii.append(result.isAsciiOnly)
            nextOpenSGR.append(result.endsWithOpenSGR)
        }
        normalizedLines = nextNormalized
        visibleWidths = nextWidths
        lineIsAsciiOnly = nextAscii
        lineEndsWithOpenSGR = nextOpenSGR
        lastTargetColumns = cols
    }

    private func emitFullRedraw() -> MacTerminalRenderPayload {
        hasRenderedFullFrame = true
        patchesSinceFullRedraw = 0
        lastFullRedrawTime = .now
        let body = normalizedLines.joined(separator: "\r\n")
        return .fullRedraw("\u{1B}[2J\u{1B}[H\u{1B}[0m" + body)
    }
}
