import Foundation

/// Pure formatting helpers for rendering structured `TurnReceipt` cards cleanly on iPhone and Mac.
public enum TurnReceiptFormatter {
    public static func formatDuration(ms: Double?) -> String? {
        guard let ms, ms.isFinite, ms >= 0 else { return nil }
        if ms < 1_000 {
            return "\(Int(ms.rounded()))ms"
        }
        let totalSeconds = Int((ms / 1_000.0).rounded())
        if totalSeconds < 60 {
            return "\(totalSeconds)s"
        }
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if minutes < 60 {
            return seconds == 0 ? "\(minutes)m" : "\(minutes)m \(seconds)s"
        }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        return remMinutes == 0 ? "\(hours)h" : "\(hours)h \(remMinutes)m"
    }

    public static func formatToolCount(_ count: Int) -> String {
        count == 1 ? "1 tool" : "\(max(0, count)) tools"
    }

    public static func formatFileCount(_ count: Int) -> String {
        count == 1 ? "1 file" : "\(max(0, count)) files"
    }

    public static func formatDiffStats(added: Int?, removed: Int?) -> String? {
        switch (added, removed) {
        case (nil, nil):
            return nil
        case (let a?, let r?):
            return "+\(max(0, a)) / -\(max(0, r))"
        case (let a?, nil):
            return "+\(max(0, a))"
        case (nil, let r?):
            return "-\(max(0, r))"
        }
    }

    public static func formatContextDelta(before: Double?, after: Double?) -> String? {
        switch (before, after) {
        case (let b?, let a?) where b.isFinite && a.isFinite:
            return "ctx \(Int(b.rounded()))% → \(Int(a.rounded()))%"
        case (nil, let a?) where a.isFinite:
            return "ctx \(Int(a.rounded()))%"
        default:
            return nil
        }
    }

    public static func summaryLine(receipt: TurnReceipt) -> String {
        var parts: [String] = []
        if let dur = formatDuration(ms: receipt.durationMs) {
            parts.append(dur)
        }
        parts.append(formatToolCount(receipt.toolCount))
        if !receipt.filesTouched.isEmpty {
            parts.append(formatFileCount(receipt.filesTouched.count))
        }
        if let diff = formatDiffStats(added: receipt.linesAdded, removed: receipt.linesRemoved) {
            parts.append(diff)
        }
        if let ctx = formatContextDelta(before: receipt.ctxBeforePct, after: receipt.ctxAfterPct) {
            parts.append(ctx)
        }
        return parts.joined(separator: " · ")
    }
}
