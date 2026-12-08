import Foundation

/// Projected run-out summary rendered beside a quota bar in the Fleet Summary view.
public struct QuotaRunOutDisplay: Sendable, Equatable {
    public let text: String
    public let isWarning: Bool

    public init(text: String, isWarning: Bool) {
        self.text = text
        self.isWarning = isWarning
    }
}

/// Pure formatters for 5-hour quota burn telemetry and run-out projections.
public enum QuotaBurnFormatter {
    public static func formatTokenCount(_ tokens: Double) -> String {
        guard tokens.isFinite, tokens > 0 else { return "0" }
        if tokens >= 1_000_000_000 {
            return String(format: "%.1fB", tokens / 1_000_000_000.0)
        }
        if tokens >= 1_000_000 {
            return String(format: "%.1fM", tokens / 1_000_000.0)
        }
        if tokens >= 1_000 {
            let k = tokens / 1_000.0
            return k >= 100 ? String(format: "%.0fK", k) : String(format: "%.1fK", k)
        }
        return "\(Int(tokens.rounded()))"
    }

    public static func formatMinutes(_ minutes: Double) -> String {
        guard minutes.isFinite, minutes >= 0 else { return "0m" }
        let total = Int(minutes.rounded())
        if total < 1 {
            return "<1m"
        }
        let hours = total / 60
        let mins = total % 60
        if hours == 0 {
            return "\(mins)m"
        }
        if mins == 0 {
            return "\(hours)h"
        }
        return "\(hours)h \(mins)m"
    }

    public static func formatLocalClockTime(isoString: String, timeZone: TimeZone = .current) -> String? {
        guard let date = SpaceAttentionEvaluator.parseTimestamp(isoString) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = comps.hour, let minute = comps.minute else { return nil }
        return String(format: "%02d:%02d", hour, minute)
    }

    public static func runOutDisplay(
        for window: QuotaBurnWindow,
        timeZone: TimeZone = .current
    ) -> QuotaRunOutDisplay? {
        if let runOutISO = window.projectedRunOutAt,
           let clock = formatLocalClockTime(isoString: runOutISO, timeZone: timeZone)
        {
            if let mins = window.minutesToRunOut, mins.isFinite, mins >= 0 {
                return QuotaRunOutDisplay(
                    text: "At current pace: runs out ~\(clock) (\(formatMinutes(mins)))",
                    isWarning: true
                )
            }
            return QuotaRunOutDisplay(
                text: "At current pace: runs out ~\(clock)",
                isWarning: true
            )
        }

        if window.burnPctPerHour != nil || window.currentPct != nil {
            return QuotaRunOutDisplay(text: "Pace safe through reset", isWarning: false)
        }
        return nil
    }

    public static func privacySafeLabel(
        for spaceBurn: SpaceBurnTelemetry,
        privateSpaceKeys: Set<String>,
        canAccessLocalSpaces: Bool
    ) -> String {
        let isPrivate = spaceBurn.local || privateSpaceKeys.contains(spaceBurn.spaceKey)
        if isPrivate && !canAccessLocalSpaces {
            return "Private Space"
        }
        return spaceBurn.label
    }
}
