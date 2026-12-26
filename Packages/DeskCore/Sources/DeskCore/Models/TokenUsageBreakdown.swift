import Foundation

// MARK: - Token usage popover (JND-158)
//
// Everything the Mac header's token popover shows, worked out from one telemetry snapshot. A missing count
// stays missing ("--"): the ledger has no row for that day, which is not the same as zero tokens.

/// The two spans the popover can show.
public enum TokenUsageWindow: Int, Sendable, Equatable {
    case sevenDays = 7
    case thirtyDays = 30

    /// `"7D"` or `"30D"`.
    public var badge: String { "\(rawValue)D" }

    public var toggled: TokenUsageWindow { self == .sevenDays ? .thirtyDays : .sevenDays }
}

/// The three metered providers, in display order.
public enum TokenUsageProvider: String, Sendable, CaseIterable, Identifiable {
    case claude
    case codex
    case antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    /// One-letter column code, matching the iPhone chart.
    public var code: String {
        switch self {
        case .claude: return "C"
        case .codex: return "X"
        case .antigravity: return "G"
        }
    }
}

/// One stacked piece of a day's bar.
public struct TokenUsageSegment: Sendable, Equatable {
    /// `nil` for tokens the ledger counted but no provider accounts for.
    public let provider: TokenUsageProvider?
    /// Share of the day's bar, 0...1.
    public let fraction: Double
}

/// One day of the chart and of the list.
public struct TokenUsageDay: Sendable, Equatable, Identifiable {
    /// The ledger's day key (`"2026-12-26"`).
    public let id: String
    /// `"Dec 26"`.
    public let dateLabel: String
    /// Still counting: today.
    public let isPartial: Bool
    /// `nil` when the ledger has nothing for this day.
    public let totalTokens: Double?
    /// Bottom to top. Empty when the day has no usage.
    public let barSegments: [TokenUsageSegment]

    private let tokensByProvider: [TokenUsageProvider: Double]
    /// What the bar's height stands for: the total, or the providers' sum when that is larger.
    fileprivate let barTokens: Double

    init(_ day: TokenDayTelemetry) {
        var known: [TokenUsageProvider: Double] = [:]
        known[.claude] = day.claudeTokens.map { max(0, $0) }
        known[.codex] = day.codexTokens.map { max(0, $0) }
        known[.antigravity] = day.agyTokens.map { max(0, $0) }
        let providerSum = known.values.reduce(0, +)
        let total = day.totalTokens.map { max(0, $0) } ?? (known.isEmpty ? nil : providerSum)
        let barTokens = max(total ?? 0, providerSum)

        var segments: [TokenUsageSegment] = []
        if barTokens > 0 {
            for provider in TokenUsageProvider.allCases {
                guard let tokens = known[provider], tokens > 0 else { continue }
                segments.append(TokenUsageSegment(provider: provider, fraction: tokens / barTokens))
            }
            if barTokens > providerSum {
                segments.append(TokenUsageSegment(provider: nil, fraction: (barTokens - providerSum) / barTokens))
            }
        }

        self.id = day.day
        self.dateLabel = FleetDashboardFormatter.formatShortDayLabel(day.day)
        self.isPartial = day.partial
        self.totalTokens = total
        self.barSegments = segments
        self.tokensByProvider = known
        self.barTokens = barTokens
    }

    public var totalLabel: String { Self.label(totalTokens) }

    public func tokenLabel(for provider: TokenUsageProvider) -> String {
        Self.label(tokensByProvider[provider])
    }

    /// Spoken by VoiceOver for this day's bar and row.
    public var accessibilitySummary: String {
        var parts = [dateLabel]
        if isPartial { parts.append("today so far") }
        if totalTokens == nil {
            parts.append("no data")
        } else {
            parts.append("\(totalLabel) tokens")
            for provider in TokenUsageProvider.allCases where tokensByProvider[provider] != nil {
                parts.append("\(provider.displayName) \(tokenLabel(for: provider))")
            }
        }
        return parts.joined(separator: ", ")
    }

    private static func label(_ tokens: Double?) -> String {
        tokens.map(FleetDashboardFormatter.formatCompactTokens) ?? "--"
    }
}

/// One provider's total over the window.
public struct TokenUsageProviderShare: Sendable, Equatable, Identifiable {
    public var id: TokenUsageProvider { provider }
    public let provider: TokenUsageProvider
    public let tokens: Double
    /// Whole percent. The three shares add up to 100, or are all 0 when nothing was used.
    public let sharePercent: Int
    /// `"62%"`, `"<1%"` for usage that rounds to nothing, `"--"` when nothing was used at all.
    public let shareLabel: String

    static func shares(claude: Double, codex: Double, antigravity: Double) -> [TokenUsageProviderShare] {
        let tokens = [claude, codex, antigravity].map { max(0, $0) }
        let sum = tokens.reduce(0, +)
        guard sum > 0 else {
            return zip(TokenUsageProvider.allCases, tokens).map {
                TokenUsageProviderShare(provider: $0, tokens: $1, sharePercent: 0, shareLabel: "--")
            }
        }

        // Round down, then give the points left over to the largest remainders, so the shares add up to 100.
        let exact = tokens.map { $0 / sum * 100 }
        var percents = exact.map { Int($0) }
        let byRemainder = exact.indices.sorted {
            let lhs = exact[$0] - Double(percents[$0])
            let rhs = exact[$1] - Double(percents[$1])
            return lhs == rhs ? $0 < $1 : lhs > rhs
        }
        for index in byRemainder.prefix(max(0, 100 - percents.reduce(0, +))) {
            percents[index] += 1
        }

        return TokenUsageProvider.allCases.enumerated().map { index, provider in
            TokenUsageProviderShare(
                provider: provider,
                tokens: tokens[index],
                sharePercent: percents[index],
                shareLabel: percents[index] == 0 && tokens[index] > 0 ? "<1%" : "\(percents[index])%"
            )
        }
    }
}

/// The popover's content for one window.
public struct TokenUsageBreakdown: Sendable, Equatable {
    public static let thirtyDayUnavailableNote = "30-day history requires Desk Server 30d ledger"

    /// The window shown. Falls back to 7 days when 30 were asked for but the server has no 30-day ledger.
    public let window: TokenUsageWindow
    public let isThirtyDayAvailable: Bool
    public let totalTokens: Double
    public let activeDays: Int
    public let avgDailyTokens: Double
    public let peakDay: TokenPeakDayTelemetry?
    /// Oldest first, for the chart.
    public let days: [TokenUsageDay]
    public let providers: [TokenUsageProviderShare]
    /// Why the ledger is empty or incomplete; `nil` when there is nothing to say.
    public let note: String?

    private let tallestBarTokens: Double

    public init(telemetry: FleetTelemetry, window requested: TokenUsageWindow) {
        let isThirtyDayAvailable = telemetry.tokenSummary30d.map { !$0.days.isEmpty } ?? false
        let window = isThirtyDayAvailable ? requested : .sevenDays
        let metrics = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: window.rawValue)
        let days = metrics.days.map(TokenUsageDay.init)
        let tallestBarTokens = days.map(\.barTokens).max() ?? 0

        self.window = window
        self.isThirtyDayAvailable = isThirtyDayAvailable
        self.totalTokens = metrics.totalTokens
        self.activeDays = metrics.activeDays
        self.avgDailyTokens = metrics.avgDailyTokens
        self.peakDay = metrics.peakDay
        self.days = days
        self.providers = TokenUsageProviderShare.shares(
            claude: metrics.claudeTokens,
            codex: metrics.codexTokens,
            antigravity: metrics.agyTokens
        )
        self.tallestBarTokens = tallestBarTokens
        let reason = metrics.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !reason.isEmpty {
            self.note = reason
        } else {
            self.note = tallestBarTokens > 0 ? nil : "No daily token usage recorded yet."
        }
    }

    /// Newest first, for the list.
    public var newestFirstDays: [TokenUsageDay] { days.reversed() }

    /// The window's total, or `"--"` when the ledger has nothing for any day in it.
    public var totalLabel: String {
        let isKnown = totalTokens > 0 || days.contains { $0.totalTokens != nil }
        return isKnown ? FleetDashboardFormatter.formatCompactTokens(totalTokens) : "--"
    }

    /// Whether any day has usage to draw.
    public var hasDailyUsage: Bool { tallestBarTokens > 0 }

    /// The day's bar height as a share of the tallest bar, 0...1.
    public func barFraction(for day: TokenUsageDay) -> Double {
        tallestBarTokens > 0 ? day.barTokens / tallestBarTokens : 0
    }

    /// The selected day, or `nil` once it is outside this window.
    public func day(id: String?) -> TokenUsageDay? {
        guard let id else { return nil }
        return days.first { $0.id == id }
    }
}
