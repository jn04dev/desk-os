import Foundation
import Testing
@testable import DeskCore

@Suite("Token usage popover breakdown (JND-158)")
struct TokenUsageBreakdownTests {
    private static func day(
        _ day: String,
        claude: Double? = nil,
        codex: Double? = nil,
        agy: Double? = nil,
        total: Double? = nil,
        partial: Bool = false
    ) -> TokenDayTelemetry {
        TokenDayTelemetry(
            day: day,
            claudeTokens: claude,
            codexTokens: codex,
            agyTokens: agy,
            totalTokens: total,
            partial: partial
        )
    }

    private static func telemetry(
        days: [TokenDayTelemetry] = [],
        summary: TokenSummary30dTelemetry? = nil,
        weeklyTotal: Double = 0,
        ledgerReason: String? = nil
    ) -> FleetTelemetry {
        FleetTelemetry(
            updatedAt: 1_000,
            machines: [],
            gcpBurst: FleetTelemetry.empty.gcpBurst,
            quotas: [],
            licences: [],
            tokenDays: days,
            weeklyTotalTokens: weeklyTotal,
            ledgerReason: ledgerReason,
            audioRoute: nil,
            quotaBurn: nil,
            tokenSummary30d: summary,
            licensePool: nil,
            techStats: nil
        )
    }

    /// Thirty days, 27 Nov to 26 Dec 2026, the last one partial. Day `n` (1...30) used `n` million Claude tokens,
    /// 1M Codex tokens and 2M Antigravity tokens.
    private static let thirtyDays: [TokenDayTelemetry] = (1...30).map { n in
        let key = n <= 4 ? "2026-11-\(26 + n)" : String(format: "2026-12-%02d", n - 4)
        let claude = Double(n) * 1_000_000
        return day(key, claude: claude, codex: 1_000_000, agy: 2_000_000, total: claude + 3_000_000, partial: n == 30)
    }

    private static let summary = TokenSummary30dTelemetry(
        windowDays: 30,
        totalTokens: 555_000_000,
        claudeTokens: 465_000_000,
        codexTokens: 30_000_000,
        agyTokens: 60_000_000,
        activeDays: 30,
        avgDailyTokens: 18_500_000,
        peakDay: TokenPeakDayTelemetry(day: "2026-12-26", totalTokens: 33_000_000),
        days: thirtyDays
    )

    // MARK: Windows

    @Test("The 7-day window keeps the last seven days: chart oldest first, list newest first")
    func sevenDayWindow() {
        let breakdown = TokenUsageBreakdown(telemetry: Self.telemetry(summary: Self.summary), window: .sevenDays)

        #expect(breakdown.window == .sevenDays)
        #expect(breakdown.window.badge == "7D")
        #expect(breakdown.days.map(\.id) == (20...26).map { "2026-12-\($0)" })
        #expect(breakdown.newestFirstDays.map(\.id) == (20...26).reversed().map { "2026-12-\($0)" })
        #expect(breakdown.totalTokens == 210_000_000)
        #expect(breakdown.activeDays == 7)
        #expect(breakdown.avgDailyTokens == 30_000_000)
        #expect(breakdown.isThirtyDayAvailable)
    }

    @Test("The 30-day window uses the server summary and every day")
    func thirtyDayWindow() {
        let breakdown = TokenUsageBreakdown(telemetry: Self.telemetry(summary: Self.summary), window: .thirtyDays)

        #expect(breakdown.window == .thirtyDays)
        #expect(breakdown.window.badge == "30D")
        #expect(breakdown.days.count == 30)
        #expect(breakdown.days.first?.dateLabel == "Nov 27")
        #expect(breakdown.days.last?.dateLabel == "Dec 26")
        #expect(breakdown.newestFirstDays.first?.id == "2026-12-26")
        #expect(breakdown.totalTokens == 555_000_000)
        #expect(breakdown.activeDays == 30)
        #expect(breakdown.avgDailyTokens == 18_500_000)
        #expect(breakdown.peakDay == TokenPeakDayTelemetry(day: "2026-12-26", totalTokens: 33_000_000))
    }

    @Test("Toggling a window switches between 7 and 30 days")
    func windowToggle() {
        #expect(TokenUsageWindow.sevenDays.toggled == .thirtyDays)
        #expect(TokenUsageWindow.thirtyDays.toggled == .sevenDays)
    }

    @Test("An older server without the 30-day ledger falls back to 7 days")
    func thirtyDaysUnavailable() {
        let telemetry = Self.telemetry(days: Array(Self.thirtyDays.suffix(7)), weeklyTotal: 210_000_000)
        let breakdown = TokenUsageBreakdown(telemetry: telemetry, window: .thirtyDays)

        #expect(!breakdown.isThirtyDayAvailable)
        #expect(breakdown.window == .sevenDays)
        #expect(breakdown.days.count == 7)
        #expect(breakdown.totalTokens == 210_000_000)
    }

    @Test("A 30-day summary without daily rows cannot be broken down, so it counts as unavailable")
    func thirtyDaySummaryWithoutDays() {
        let telemetry = Self.telemetry(
            days: Array(Self.thirtyDays.suffix(7)),
            summary: TokenSummary30dTelemetry(totalTokens: 9_000_000)
        )
        let breakdown = TokenUsageBreakdown(telemetry: telemetry, window: .thirtyDays)

        #expect(!breakdown.isThirtyDayAvailable)
        #expect(breakdown.window == .sevenDays)
        #expect(breakdown.totalTokens == 210_000_000)
    }

    // MARK: Days

    @Test("A day without a total uses the sum of its known providers")
    func dayTotalFallback() throws {
        let telemetry = Self.telemetry(days: [Self.day("2026-12-26", claude: 4_000, agy: 6_000, partial: true)])
        let day = try #require(TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays).days.first)

        #expect(day.totalTokens == 10_000)
        #expect(day.totalLabel == "10K")
        #expect(day.isPartial)
        #expect(day.tokenLabel(for: .claude) == "4K")
        #expect(day.tokenLabel(for: .codex) == "--")
        #expect(day.tokenLabel(for: .antigravity) == "6K")
    }

    @Test("A day the ledger has no row for shows unknown, not zero")
    func dayWithoutData() throws {
        let telemetry = Self.telemetry(days: [
            Self.day("2026-12-25"),
            Self.day("2026-12-26", claude: 0, codex: 0, agy: 0, total: 0),
        ])
        let days = TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays).days
        try #require(days.count == 2)

        #expect(days[0].totalTokens == nil)
        #expect(days[0].totalLabel == "--")
        #expect(days[1].totalTokens == 0)
        #expect(days[1].totalLabel == "0")
    }

    @Test("Bar segments stack in provider order and add up to the bar")
    func barSegments() throws {
        let telemetry = Self.telemetry(days: [Self.day("2026-12-26", claude: 50, codex: 30, agy: 20, total: 100)])
        let day = try #require(TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays).days.first)

        #expect(day.barSegments.map(\.provider) == [.claude, .codex, .antigravity])
        #expect(day.barSegments.map(\.fraction) == [0.5, 0.3, 0.2])
    }

    @Test("Tokens no provider accounts for get their own neutral segment")
    func unattributedSegment() throws {
        let telemetry = Self.telemetry(days: [
            Self.day("2026-12-25", claude: 25, total: 100),
            Self.day("2026-12-26", total: 100),
        ])
        let days = TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays).days
        try #require(days.count == 2)

        #expect(days[0].barSegments.map(\.provider) == [.claude, nil])
        #expect(days[0].barSegments.map(\.fraction) == [0.25, 0.75])
        #expect(days[1].barSegments.map(\.provider) == [nil])
        #expect(days[1].barSegments.map(\.fraction) == [1])
    }

    @Test("Bar heights are relative to the tallest day")
    func barFractions() {
        let telemetry = Self.telemetry(days: [
            Self.day("2026-12-24"),
            Self.day("2026-12-25", claude: 50, total: 50),
            Self.day("2026-12-26", claude: 200, total: 200),
        ])
        let breakdown = TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays)

        #expect(breakdown.days.map { breakdown.barFraction(for: $0) } == [0, 0.25, 1])
    }

    @Test("A selected day resolves only while it is inside the window")
    func selectedDay() {
        let telemetry = Self.telemetry(summary: Self.summary)
        let week = TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays)
        let month = TokenUsageBreakdown(telemetry: telemetry, window: .thirtyDays)

        #expect(week.day(id: "2026-12-26")?.dateLabel == "Dec 26")
        #expect(week.day(id: "2026-12-01") == nil)
        #expect(month.day(id: "2026-12-01")?.dateLabel == "Dec 1")
        #expect(month.day(id: nil) == nil)
    }

    @Test("The spoken day summary names the date, the total and the known providers")
    func accessibilitySummary() throws {
        let telemetry = Self.telemetry(days: [
            Self.day("2026-12-25"),
            Self.day("2026-12-26", claude: 4_000, agy: 6_000, partial: true),
        ])
        let days = TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays).days
        try #require(days.count == 2)

        #expect(days[0].accessibilitySummary == "Dec 25, no data")
        #expect(days[1].accessibilitySummary == "Dec 26, today so far, 10K tokens, Claude 4K, Antigravity 6K")
    }

    // MARK: Provider shares

    @Test("Provider shares follow the window and always add up to 100")
    func providerShares() {
        let telemetry = Self.telemetry(summary: Self.summary)
        let week = TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays)
        let month = TokenUsageBreakdown(telemetry: telemetry, window: .thirtyDays)

        #expect(week.providers.map(\.provider) == [.claude, .codex, .antigravity])
        #expect(week.providers.map(\.tokens) == [189_000_000, 7_000_000, 14_000_000])
        #expect(week.providers.map(\.shareLabel) == ["90%", "3%", "7%"])
        #expect(month.providers.map(\.tokens) == [465_000_000, 30_000_000, 60_000_000])
        #expect(month.providers.map(\.sharePercent).reduce(0, +) == 100)

        let thirds = Self.telemetry(days: [Self.day("2026-12-26", claude: 1, codex: 1, agy: 1, total: 3)])
        let even = TokenUsageBreakdown(telemetry: thirds, window: .sevenDays)
        #expect(even.providers.map(\.sharePercent) == [34, 33, 33])
    }

    @Test("A provider with very little usage shows <1%, never 0%")
    func tinyShare() {
        let telemetry = Self.telemetry(days: [Self.day("2026-12-26", claude: 999_999, codex: 1, agy: 0, total: 1_000_000)])
        let breakdown = TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays)

        #expect(breakdown.providers.map(\.shareLabel) == ["100%", "<1%", "0%"])
    }

    // MARK: Empty and extreme ledgers

    @Test("An empty ledger has no days, no usage and no division by zero")
    func emptyLedger() {
        let breakdown = TokenUsageBreakdown(telemetry: .empty, window: .sevenDays)

        #expect(breakdown.days.isEmpty)
        #expect(!breakdown.hasDailyUsage)
        #expect(breakdown.totalTokens == 0)
        #expect(breakdown.avgDailyTokens == 0)
        #expect(breakdown.peakDay == nil)
        #expect(breakdown.providers.map(\.shareLabel) == ["--", "--", "--"])
        #expect(breakdown.note == "No daily token usage recorded yet.")
    }

    @Test("A missing ledger reports the server's reason instead of a flat chart")
    func missingLedger() {
        let blank = Self.thirtyDays.map { Self.day($0.day, partial: $0.partial) }
        let telemetry = Self.telemetry(summary: TokenSummary30dTelemetry(days: blank, reason: "usage-ledger.json missing"))

        for window in [TokenUsageWindow.sevenDays, .thirtyDays] {
            let breakdown = TokenUsageBreakdown(telemetry: telemetry, window: window)
            #expect(!breakdown.hasDailyUsage)
            #expect(breakdown.totalLabel == "--")
            #expect(breakdown.days.allSatisfy { breakdown.barFraction(for: $0) == 0 && $0.barSegments.isEmpty })
            #expect(breakdown.note == "usage-ledger.json missing")
        }
    }

    @Test("Days the ledger counted as zero give a zero total, not an unknown one")
    func countedZeroTotal() {
        let telemetry = Self.telemetry(days: [Self.day("2026-12-26", claude: 0, codex: 0, agy: 0, total: 0)])
        #expect(TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays).totalLabel == "0")
    }

    @Test("A healthy ledger has no note")
    func healthyLedgerHasNoNote() {
        let breakdown = TokenUsageBreakdown(telemetry: Self.telemetry(summary: Self.summary), window: .sevenDays)
        #expect(breakdown.hasDailyUsage)
        #expect(breakdown.note == nil)
    }

    @Test("Multi-billion counts stay compact and negative counts are ignored")
    func extremeCounts() throws {
        let telemetry = Self.telemetry(days: [
            Self.day("2026-12-25", claude: -5, codex: 10, total: nil),
            Self.day("2026-12-26", claude: 48_200_000_000, codex: 9_900_000_000, agy: 1_000_000_000, total: 59_100_000_000),
        ])
        let breakdown = TokenUsageBreakdown(telemetry: telemetry, window: .sevenDays)
        try #require(breakdown.days.count == 2)

        #expect(breakdown.days[0].totalTokens == 10)
        #expect(breakdown.days[0].barSegments.map(\.provider) == [.codex])
        #expect(breakdown.days[1].totalLabel == "59.1B")
        #expect(breakdown.days[1].tokenLabel(for: .claude) == "48.2B")
    }
}
