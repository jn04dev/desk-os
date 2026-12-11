import Foundation

/// Outcome of applying a full terminal snapshot or incremental `frame_diff` patch
/// against a client-side `TerminalLineDiffBuffer`.
public enum TerminalDiffApplyOutcome: Sendable, Equatable {
    case frame(paneId: String, lines: String, at: Double)
    case needsResync(expectedBaseSeq: Int?, receivedBaseSeq: Int)
}

/// Pure, value-type line buffer that reconstructs full terminal frames from
/// `terminal-diff-v1` full frames and `frame_diff` patches without corrupting state on drift.
public struct TerminalLineDiffBuffer: Sendable, Equatable {
    public private(set) var lines: [String] = []
    public private(set) var lastSeq: Int?
    public private(set) var hasBaseFrame: Bool = false

    public init() {}

    public mutating func reset() {
        lines.removeAll(keepingCapacity: false)
        lastSeq = nil
        hasBaseFrame = false
    }

    public mutating func applyFullFrame(
        paneId: String,
        lines text: String,
        at: Double,
        seq: Int?
    ) -> TerminalDiffApplyOutcome {
        self.lines = Self.splitLines(text)
        self.lastSeq = seq
        self.hasBaseFrame = true
        return .frame(paneId: paneId, lines: text, at: at)
    }

    public mutating func applyDiff(_ diff: TerminalFrameDiff) -> TerminalDiffApplyOutcome {
        guard hasBaseFrame, let currentSeq = lastSeq, diff.baseSeq == currentSeq else {
            return .needsResync(expectedBaseSeq: lastSeq, receivedBaseSeq: diff.baseSeq)
        }
        guard diff.lineCount >= 0 else {
            return .needsResync(expectedBaseSeq: lastSeq, receivedBaseSeq: diff.baseSeq)
        }

        // Validate every patch index before mutating so malformed or out-of-range patches never corrupt state.
        for patch in diff.changedLines {
            guard patch.index >= 0, patch.index < diff.lineCount else {
                return .needsResync(expectedBaseSeq: lastSeq, receivedBaseSeq: diff.baseSeq)
            }
        }

        var nextLines = lines
        if nextLines.count < diff.lineCount {
            nextLines.append(contentsOf: repeatElement("", count: diff.lineCount - nextLines.count))
        } else if nextLines.count > diff.lineCount {
            nextLines.removeLast(nextLines.count - diff.lineCount)
        }

        for patch in diff.changedLines {
            nextLines[patch.index] = patch.text
        }

        self.lines = nextLines
        self.lastSeq = diff.seq
        return .frame(
            paneId: diff.paneId,
            lines: Self.joinLines(nextLines),
            at: diff.capturedAt
        )
    }

    /// Splits strictly on U+000A (`\n`) scalars so Swift's `\r\n` grapheme clustering
    /// matches JavaScript's `String.prototype.split("\n")` identically.
    public static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        return text.unicodeScalars
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    public static func joinLines(_ lines: [String]) -> String {
        lines.joined(separator: "\n")
    }
}
