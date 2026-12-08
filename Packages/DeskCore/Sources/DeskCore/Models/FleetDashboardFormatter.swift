import Foundation

/// Visual severity tone for license pool account status badges.
public enum LicenseAccountBadgeTone: String, Sendable, Equatable {
    case ready
    case capped
    case expiring
    case expired
    case stale
    case unavailable
}

/// Display badge derived from a `LicensePoolAccountTelemetry` entry.
public struct LicenseAccountBadge: Sendable, Equatable {
    public let label: String
    public let tone: LicenseAccountBadgeTone

    public init(label: String, tone: LicenseAccountBadgeTone) {
        self.label = label
        self.tone = tone
    }
}

/// Canonical providers shown in the consolidated Licenses & Quotas section.
public enum ConsolidatedLicenseProviderKind: String, Sendable, Equatable, CaseIterable, Hashable {
    case antigravity
    case claude
    case codex

    public var canonicalProviderKey: String {
        switch self {
        case .antigravity: return "google"
        case .claude: return "anthropic"
        case .codex: return "openai"
        }
    }

    public var displayName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }

    public var personalQuotaAccount: QuotaAccountKey {
        switch self {
        case .antigravity: return .g
        case .claude: return .c
        case .codex: return .cx
        }
    }

    public static func resolve(providerKey: String) -> ConsolidatedLicenseProviderKind? {
        switch providerKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "google", "antigravity", "agy", "gemini":
            return .antigravity
        case "anthropic", "claude", "cld":
            return .claude
        case "openai", "codex", "cdx":
            return .codex
        default:
            return nil
        }
    }
}

/// Consolidated summary combining router pool accounts and personal quota telemetry for one provider.
public struct ConsolidatedLicenseProviderSummary: Sendable, Equatable, Identifiable {
    public var id: String { providerKey }
    public let kind: ConsolidatedLicenseProviderKind?
    public let providerKey: String
    public let displayName: String
    public let mode: String?
    public let readyCount: Int
    public let totalCount: Int
    public let activeAccounts: [LicensePoolAccountTelemetry]
    public let expiredAccounts: [LicensePoolAccountTelemetry]
    public let unavailableActiveCount: Int
    public let aggregateUsagePct: Double?
    public let maxUsagePct: Double?
    public let aggregateMetricLabel: String?
    public let isPoolAwaitingRouter: Bool
    public let poolStatusNote: String?
    public let personalQuota: QuotaAccountTelemetry?
    public let personalBurnWindow: QuotaBurnWindow?

    public var allAccounts: [LicensePoolAccountTelemetry] {
        activeAccounts + expiredAccounts
    }

    public var expiredCount: Int {
        expiredAccounts.count
    }

    public var issueCount: Int {
        unavailableActiveCount + expiredCount
    }

    public var hasExpandableAccounts: Bool {
        !activeAccounts.isEmpty || !expiredAccounts.isEmpty
    }

    public init(
        kind: ConsolidatedLicenseProviderKind?,
        providerKey: String,
        displayName: String,
        mode: String?,
        readyCount: Int,
        totalCount: Int,
        activeAccounts: [LicensePoolAccountTelemetry],
        expiredAccounts: [LicensePoolAccountTelemetry],
        unavailableActiveCount: Int,
        aggregateUsagePct: Double?,
        maxUsagePct: Double?,
        aggregateMetricLabel: String?,
        isPoolAwaitingRouter: Bool,
        poolStatusNote: String?,
        personalQuota: QuotaAccountTelemetry?,
        personalBurnWindow: QuotaBurnWindow?
    ) {
        self.kind = kind
        self.providerKey = providerKey
        self.displayName = displayName
        self.mode = mode
        self.readyCount = readyCount
        self.totalCount = totalCount
        self.activeAccounts = activeAccounts
        self.expiredAccounts = expiredAccounts
        self.unavailableActiveCount = unavailableActiveCount
        self.aggregateUsagePct = aggregateUsagePct
        self.maxUsagePct = maxUsagePct
        self.aggregateMetricLabel = aggregateMetricLabel
        self.isPoolAwaitingRouter = isPoolAwaitingRouter
        self.poolStatusNote = poolStatusNote
        self.personalQuota = personalQuota
        self.personalBurnWindow = personalBurnWindow
    }
}

/// Computed metrics for either the 7-day or 30-day token usage window.
public struct TokenWindowMetrics: Sendable, Equatable {
    public let windowDays: Int
    public let totalTokens: Double
    public let claudeTokens: Double
    public let codexTokens: Double
    public let agyTokens: Double
    public let activeDays: Int
    public let avgDailyTokens: Double
    public let peakDay: TokenPeakDayTelemetry?
    public let days: [TokenDayTelemetry]
    public let reason: String?

    public init(
        windowDays: Int,
        totalTokens: Double,
        claudeTokens: Double,
        codexTokens: Double,
        agyTokens: Double,
        activeDays: Int,
        avgDailyTokens: Double,
        peakDay: TokenPeakDayTelemetry?,
        days: [TokenDayTelemetry],
        reason: String?
    ) {
        self.windowDays = windowDays
        self.totalTokens = totalTokens
        self.claudeTokens = claudeTokens
        self.codexTokens = codexTokens
        self.agyTokens = agyTokens
        self.activeDays = activeDays
        self.avgDailyTokens = avgDailyTokens
        self.peakDay = peakDay
        self.days = days
        self.reason = reason
    }
}

/// Pure formatting and aggregation helpers for the Desk Fleet Technical Dashboard and sidebar chrome.
public enum FleetDashboardFormatter {
    /// Formats `CFBundleShortVersionString` (e.g. `"1.1.5"`) into `"v1.1.5"`.
    public static func appVersionBadge(shortVersion: String?) -> String? {
        guard let raw = shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.lowercased().hasPrefix("v") {
            return raw
        }
        return "v\(raw)"
    }

    /// Reads the live short version from a bundle (defaults to `Bundle.main`).
    public static func liveAppVersionBadge(bundle: Bundle = .main) -> String? {
        let short = bundle.infoDictionary?["CFBundleShortVersionString"] as? String
        return appVersionBadge(shortVersion: short)
    }

    /// Formats server uptime in seconds into a compact readable string (`"45s"`, `"12m"`, `"3h 14m"`, `"4d 6h"`).
    public static func formatUptime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--" }
        let total = Int(seconds.rounded(.down))
        if total < 60 {
            return "\(total)s"
        }
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let mins = (total % 3_600) / 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(mins)m"
    }

    /// Formats an ISO-8601 reset timestamp into a concise relative countdown (`"in 42m"`, `"in 3h 15m"`, `"in 2d 5h"`).
    public static func formatResetCountdown(isoString: String?, now: Date = Date()) -> String? {
        guard let isoString, !isoString.isEmpty,
              let target = SpaceAttentionEvaluator.parseTimestamp(isoString)
        else {
            return nil
        }
        let delta = target.timeIntervalSince(now)
        if delta <= 30 {
            return "soon"
        }
        let totalMins = Int((delta / 60.0).rounded())
        if totalMins < 60 {
            return "in \(max(1, totalMins))m"
        }
        let hours = totalMins / 60
        let mins = totalMins % 60
        if hours < 24 {
            return mins > 0 ? "in \(hours)h \(mins)m" : "in \(hours)h"
        }
        let days = hours / 24
        let remHours = hours % 24
        return remHours > 0 ? "in \(days)d \(remHours)h" : "in \(days)d"
    }

    /// Formats `"YYYY-MM-DD"` day strings into concise chart/stat labels (`"Nov 30"`).
    public static func formatShortDayLabel(_ day: String) -> String {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let month = Int(parts[1]),
              let dayNum = Int(parts[2]),
              month >= 1, month <= 12
        else {
            return day
        }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(months[month - 1]) \(dayNum)"
    }

    /// Formats a git SHA to 7 characters.
    public static func formatShortSha(_ sha: String?) -> String {
        guard let trimmed = sha?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return "--"
        }
        return String(trimmed.prefix(7))
    }

    /// Formats RSS memory in megabytes.
    public static func formatMemoryMb(_ mb: Double?) -> String {
        guard let mb, mb.isFinite, mb >= 0 else { return "--" }
        if mb >= 1024 {
            return String(format: "%.1f GB", mb / 1024.0)
        }
        return "\(Int(mb.rounded())) MB"
    }

    /// Formats snapshot refresh latency in milliseconds.
    public static func formatLatencyMs(_ ms: Double?) -> String {
        guard let ms, ms.isFinite, ms >= 0 else { return "--" }
        if ms >= 1000 {
            return String(format: "%.1fs", ms / 1000.0)
        }
        return "\(Int(ms.rounded())) ms"
    }

    /// Formats a `VoiceEngineKind` raw wire value into a readable label.
    public static func formatVoiceEngine(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        switch trimmed.lowercased() {
        case "native_cli": return "Native CLI"
        case "gemini_live": return "Gemini Live"
        case "lan_worker": return "LAN Worker"
        case "unconfigured": return "Standby"
        default: return trimmed
        }
    }

    /// Derives a concise status badge for a license pool account.
    public static func accountBadge(for account: LicensePoolAccountTelemetry) -> LicenseAccountBadge {
        let subState = account.subscriptionState?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if subState == "expired" || subState == "canceled" || subState == "cancelled" {
            return LicenseAccountBadge(label: "EXPIRED", tone: .expired)
        }
        let isMetricCapped = !account.cappedModels.isEmpty
            || (account.fiveHourPct ?? 0) >= 100
            || (account.weeklyPct ?? 0) >= 100
            || (account.modelPct ?? 0) >= 100
        if !account.ready {
            if isMetricCapped {
                return LicenseAccountBadge(label: "CAPPED", tone: .capped)
            }
            if subState == "expiring" || subState == "expiring_soon" {
                return LicenseAccountBadge(label: "EXPIRING", tone: .expiring)
            }
            return LicenseAccountBadge(label: "UNAVAILABLE", tone: .unavailable)
        }
        if subState == "expiring" || subState == "expiring_soon" {
            return LicenseAccountBadge(label: "EXPIRING", tone: .expiring)
        }
        if isMetricCapped {
            return LicenseAccountBadge(label: "CAPPED", tone: .capped)
        }
        if account.stale {
            return LicenseAccountBadge(label: "STALE", tone: .stale)
        }
        return LicenseAccountBadge(label: "READY", tone: .ready)
    }

    /// Parses `"YYYY-MM-DD"` into a UTC midnight `Date`.
    private static func parseDayKey(_ day: String) -> Date? {
        let parts = day.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let dayNum = Int(parts[2])
        else {
            return nil
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = dayNum
        return cal.date(from: comps)
    }

    /// Filters sorted daily entries to the last `windowDays` calendar days relative to the newest entry.
    private static func filterCalendarWindow(
        _ sortedDays: [TokenDayTelemetry],
        windowDays: Int
    ) -> [TokenDayTelemetry] {
        guard let last = sortedDays.last, let endDate = parseDayKey(last.day) else {
            return Array(sortedDays.suffix(windowDays))
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        guard let startDate = cal.date(byAdding: .day, value: -(windowDays - 1), to: endDate) else {
            return Array(sortedDays.suffix(windowDays))
        }
        return sortedDays.filter { entry in
            guard let date = parseDayKey(entry.day) else { return true }
            return date >= startDate && date <= endDate
        }
    }

    /// Computes metrics for either the 30-day or 7-day token view, gracefully falling back to legacy `tokenDays`.
    public static func tokenWindowMetrics(
        from telemetry: FleetTelemetry,
        windowDays: Int
    ) -> TokenWindowMetrics {
        let hasSummary30d = telemetry.tokenSummary30d != nil
        let requestedWindow = windowDays <= 7 ? 7 : 30
        let effectiveWindow = hasSummary30d ? requestedWindow : 7
        let allDays: [TokenDayTelemetry] = {
            if let summary = telemetry.tokenSummary30d, !summary.days.isEmpty {
                return summary.days
            }
            return telemetry.tokenDays
        }()
        let sortedDays = allDays.sorted { $0.day < $1.day }
        let slicedDays = filterCalendarWindow(sortedDays, windowDays: effectiveWindow)

        if effectiveWindow == 30, let summary = telemetry.tokenSummary30d {
            let resolvedPeak: TokenPeakDayTelemetry? = {
                if let p = summary.peakDay, !p.day.isEmpty {
                    if p.totalTokens > 0 { return p }
                    if let match = sortedDays.first(where: { $0.day == p.day }),
                       let total = match.totalTokens, total > 0 {
                        return TokenPeakDayTelemetry(day: p.day, totalTokens: total)
                    }
                    return p
                }
                return highestDay(in: slicedDays)
            }()
            return TokenWindowMetrics(
                windowDays: summary.windowDays,
                totalTokens: summary.totalTokens,
                claudeTokens: summary.claudeTokens,
                codexTokens: summary.codexTokens,
                agyTokens: summary.agyTokens,
                activeDays: summary.activeDays,
                avgDailyTokens: summary.avgDailyTokens,
                peakDay: resolvedPeak,
                days: slicedDays,
                reason: summary.reason ?? telemetry.ledgerReason
            )
        }

        var total = 0.0
        var claude = 0.0
        var codex = 0.0
        var agy = 0.0
        var active = 0

        for day in slicedDays {
            let c = max(0, day.claudeTokens ?? 0)
            let cx = max(0, day.codexTokens ?? 0)
            let g = max(0, day.agyTokens ?? 0)
            let t = max(0, day.totalTokens ?? (c + cx + g))
            claude += c
            codex += cx
            agy += g
            total += t
            if t > 0 {
                active += 1
            }
        }

        if total == 0 && effectiveWindow == 7 && telemetry.weeklyTotalTokens > 0 {
            total = telemetry.weeklyTotalTokens
        }

        let avg = active > 0 ? (total / Double(active)) : 0
        return TokenWindowMetrics(
            windowDays: effectiveWindow,
            totalTokens: total,
            claudeTokens: claude,
            codexTokens: codex,
            agyTokens: agy,
            activeDays: active,
            avgDailyTokens: avg,
            peakDay: highestDay(in: slicedDays),
            days: slicedDays,
            reason: telemetry.tokenSummary30d?.reason ?? telemetry.ledgerReason
        )
    }

    private static func highestDay(in days: [TokenDayTelemetry]) -> TokenPeakDayTelemetry? {
        var best: TokenPeakDayTelemetry?
        for day in days {
            let total = day.totalTokens ?? ((day.claudeTokens ?? 0) + (day.codexTokens ?? 0) + (day.agyTokens ?? 0))
            guard total > 0 else { continue }
            if best == nil || total > best!.totalTokens {
                best = TokenPeakDayTelemetry(day: day.day, totalTokens: total)
            }
        }
        return best
    }

    /// Returns a deterministic ordered list of `(key, count)` entries, prioritizing known keys first.
    public static func orderedBreakdown(
        _ map: [String: Int],
        preferredOrder: [String],
        includeZeros: Bool = false
    ) -> [(key: String, count: Int)] {
        var result: [(key: String, count: Int)] = []
        var seen = Set<String>()
        for key in preferredOrder {
            if let value = map[key], includeZeros || value > 0 {
                result.append((key: key, count: value))
                seen.insert(key)
            }
        }
        for key in map.keys.sorted() where !seen.contains(key) {
            if let value = map[key], includeZeros || value > 0 {
                result.append((key: key, count: value))
            }
        }
        return result
    }

    /// Returns effective agent/status pane breakdowns, falling back to counting live snapshot panes if `techStats` is absent.
    public static func effectivePaneBreakdowns(
        snapshot: DeskSnapshot
    ) -> (spacesTotal: Int, byAgent: [String: Int], byStatus: [String: Int]) {
        if let stats = snapshot.telemetry.techStats,
           (!stats.panesByAgent.isEmpty || !stats.panesByStatus.isEmpty || stats.spacesTotal > 0) {
            return (stats.spacesTotal, stats.panesByAgent, stats.panesByStatus)
        }
        var byAgent: [String: Int] = [:]
        var byStatus: [String: Int] = [:]
        for space in snapshot.spaces {
            for pane in space.panes {
                byAgent[pane.agent.rawValue, default: 0] += 1
                byStatus[pane.status.rawValue, default: 0] += 1
            }
        }
        return (snapshot.spaces.count, byAgent, byStatus)
    }

    /// Standard one-line status note shown when Antigravity pool rows are not yet exposed by the router.
    public static let antigravityRouterPendingNote = "Pool awaiting router telemetry"

    /// Returns `true` when an account's subscription has expired or been canceled.
    public static func isExpiredAccount(_ account: LicensePoolAccountTelemetry) -> Bool {
        accountBadge(for: account).tone == .expired
    }

    /// Builds consolidated per-provider license and personal quota summaries in canonical order
    /// (`Antigravity`, `Claude`, `Codex`, followed by any additional router providers).
    /// Handles both legacy servers (where `google` is absent from `licensePool.providers`) and
    /// updated Desk v2 servers (where `google` arrives with `mode: "router_unexposed"` and `totalCount: 0`).
    public static func consolidatedLicenseProviders(
        from telemetry: FleetTelemetry
    ) -> [ConsolidatedLicenseProviderSummary] {
        let pool = telemetry.licensePool
        let poolProviders = pool?.providers ?? []
        let hasLivePoolProviders = !poolProviders.isEmpty

        if pool == nil && telemetry.quotas.isEmpty {
            return []
        }

        // Group pool providers by canonical kind while also deduplicating any unknown providers by normalized key.
        var groupedPool: [ConsolidatedLicenseProviderKind: LicensePoolProviderTelemetry] = [:]
        var extraProvidersByKey: [String: LicensePoolProviderTelemetry] = [:]
        var extraProviderOrder: [String] = []

        for provider in poolProviders {
            if let kind = ConsolidatedLicenseProviderKind.resolve(providerKey: provider.provider) {
                if let existing = groupedPool[kind] {
                    groupedPool[kind] = mergePoolProviders(
                        existing,
                        provider,
                        providerKey: kind.canonicalProviderKey,
                        displayName: kind.displayName
                    )
                } else {
                    groupedPool[kind] = provider
                }
            } else {
                let rawKey = provider.provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let normalizedKey = rawKey.isEmpty
                    ? provider.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    : rawKey
                let key = normalizedKey.isEmpty ? "provider" : normalizedKey
                if let existing = extraProvidersByKey[key] {
                    extraProvidersByKey[key] = mergePoolProviders(
                        existing,
                        provider,
                        providerKey: key,
                        displayName: existing.displayName
                    )
                } else {
                    extraProviderOrder.append(key)
                    extraProvidersByKey[key] = LicensePoolProviderTelemetry(
                        provider: key,
                        displayName: provider.displayName,
                        mode: provider.mode,
                        readyCount: provider.readyCount,
                        totalCount: provider.totalCount,
                        accounts: provider.accounts
                    )
                }
            }
        }

        let canonicalAccounts = Set(ConsolidatedLicenseProviderKind.allCases.map(\.personalQuotaAccount))
        var quotasByAccount: [QuotaAccountKey: QuotaAccountTelemetry] = [:]
        for quota in telemetry.quotas where canonicalAccounts.contains(quota.account) {
            if quotasByAccount[quota.account] == nil {
                quotasByAccount[quota.account] = quota
            }
        }

        var burnByAccount: [QuotaAccountKey: QuotaBurnWindow] = [:]
        for window in telemetry.quotaBurn?.windows ?? [] where canonicalAccounts.contains(window.account) {
            if burnByAccount[window.account] == nil {
                burnByAccount[window.account] = window
            }
        }

        var summaries: [ConsolidatedLicenseProviderSummary] = []

        for kind in ConsolidatedLicenseProviderKind.allCases {
            let poolProvider = groupedPool[kind]
            let personalQuota = quotasByAccount[kind.personalQuotaAccount]
            let burnWindow = burnByAccount[kind.personalQuotaAccount]

            // Always show Antigravity when the license pool has any providers (even if google is absent),
            // or whenever a provider has pool telemetry or a matching personal quota.
            let shouldInclude: Bool = {
                if poolProvider != nil || personalQuota != nil {
                    return true
                }
                return kind == .antigravity && hasLivePoolProviders
            }()
            guard shouldInclude else { continue }

            let summary = buildConsolidatedSummary(
                kind: kind,
                providerKey: kind.canonicalProviderKey,
                displayName: kind.displayName,
                poolProvider: poolProvider,
                hasLivePoolProviders: hasLivePoolProviders,
                personalQuota: personalQuota,
                personalBurnWindow: burnWindow
            )
            summaries.append(summary)
        }

        for key in extraProviderOrder {
            guard let extra = extraProvidersByKey[key] else { continue }
            let summary = buildConsolidatedSummary(
                kind: nil,
                providerKey: extra.provider,
                displayName: extra.displayName,
                poolProvider: extra,
                hasLivePoolProviders: hasLivePoolProviders,
                personalQuota: nil,
                personalBurnWindow: nil
            )
            summaries.append(summary)
        }

        return summaries
    }

    /// Returns any personal quotas not placed into a canonical provider summary
    /// (including non-standard keys and duplicate entries for the same account key).
    public static func unmatchedPersonalQuotas(from telemetry: FleetTelemetry) -> [QuotaAccountTelemetry] {
        let canonicalAccounts = Set(ConsolidatedLicenseProviderKind.allCases.map(\.personalQuotaAccount))
        var placedAccounts = Set<QuotaAccountKey>()
        var unmatched: [QuotaAccountTelemetry] = []
        for quota in telemetry.quotas {
            if canonicalAccounts.contains(quota.account), !placedAccounts.contains(quota.account) {
                placedAccounts.insert(quota.account)
            } else {
                unmatched.append(quota)
            }
        }
        return unmatched
    }

    private static func mergePoolProviders(
        _ first: LicensePoolProviderTelemetry,
        _ second: LicensePoolProviderTelemetry,
        providerKey: String,
        displayName: String
    ) -> LicensePoolProviderTelemetry {
        var mergedAccounts: [LicensePoolAccountTelemetry] = []
        var seenKeys = Set<String>()
        for acct in first.accounts + second.accounts {
            let dedupeKey = acct.accountId ?? "label:\(acct.label)"
            if seenKeys.insert(dedupeKey).inserted {
                mergedAccounts.append(acct)
            }
        }
        let hasAccounts = !mergedAccounts.isEmpty
        let readyCount = hasAccounts ? mergedAccounts.filter(\.ready).count : (first.readyCount + second.readyCount)
        let totalCount = hasAccounts ? mergedAccounts.count : (first.totalCount + second.totalCount)
        let resolvedMode: String? = {
            if let m = first.mode, !m.isEmpty, m.lowercased() != "router_unexposed" { return m }
            if let m = second.mode, !m.isEmpty, m.lowercased() != "router_unexposed" { return m }
            return first.mode ?? second.mode
        }()
        return LicensePoolProviderTelemetry(
            provider: providerKey,
            displayName: displayName,
            mode: resolvedMode,
            readyCount: readyCount,
            totalCount: totalCount,
            accounts: mergedAccounts
        )
    }

    private static func buildConsolidatedSummary(
        kind: ConsolidatedLicenseProviderKind?,
        providerKey: String,
        displayName: String,
        poolProvider: LicensePoolProviderTelemetry?,
        hasLivePoolProviders: Bool,
        personalQuota: QuotaAccountTelemetry?,
        personalBurnWindow: QuotaBurnWindow?
    ) -> ConsolidatedLicenseProviderSummary {
        let rawAccounts = poolProvider?.accounts ?? []
        let mode = poolProvider?.mode

        var active: [LicensePoolAccountTelemetry] = []
        var expired: [LicensePoolAccountTelemetry] = []
        for account in rawAccounts {
            if isExpiredAccount(account) {
                expired.append(account)
            } else {
                active.append(account)
            }
        }

        // Ready accounts first (highest primary usage first for quick scanning), then non-ready active accounts.
        active.sort { lhs, rhs in
            if lhs.ready != rhs.ready {
                return lhs.ready && !rhs.ready
            }
            let lhsPct = primaryUsagePct(for: lhs) ?? -1
            let rhsPct = primaryUsagePct(for: rhs) ?? -1
            if lhsPct != rhsPct {
                return lhsPct > rhsPct
            }
            let labelCmp = lhs.label.localizedCaseInsensitiveCompare(rhs.label)
            if labelCmp != .orderedSame {
                return labelCmp == .orderedAscending
            }
            return (lhs.accountId ?? "") < (rhs.accountId ?? "")
        }

        expired.sort { lhs, rhs in
            let labelCmp = lhs.label.localizedCaseInsensitiveCompare(rhs.label)
            if labelCmp != .orderedSame {
                return labelCmp == .orderedAscending
            }
            return (lhs.accountId ?? "") < (rhs.accountId ?? "")
        }

        let unavailableActiveCount = active.filter { !$0.ready }.count
        let readyCount = poolProvider?.readyCount ?? 0
        let totalCount = poolProvider?.totalCount ?? 0

        let aggregate = computeAggregateUsage(active: active)
        let normalizedMode = mode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isRouterUnexposedMode = normalizedMode == "router_unexposed"
        let isPoolAwaitingRouter: Bool = {
            guard kind == .antigravity, totalCount == 0 else { return false }
            if poolProvider != nil {
                return isRouterUnexposedMode
            }
            return hasLivePoolProviders
        }()
        let poolStatusNote = isPoolAwaitingRouter ? antigravityRouterPendingNote : nil

        return ConsolidatedLicenseProviderSummary(
            kind: kind,
            providerKey: providerKey,
            displayName: displayName,
            mode: isRouterUnexposedMode ? nil : mode,
            readyCount: readyCount,
            totalCount: totalCount,
            activeAccounts: active,
            expiredAccounts: expired,
            unavailableActiveCount: unavailableActiveCount,
            aggregateUsagePct: aggregate.avgPct,
            maxUsagePct: aggregate.maxPct,
            aggregateMetricLabel: aggregate.metricLabel,
            isPoolAwaitingRouter: isPoolAwaitingRouter,
            poolStatusNote: poolStatusNote,
            personalQuota: personalQuota,
            personalBurnWindow: personalBurnWindow
        )
    }

    private static func primaryUsagePct(for account: LicensePoolAccountTelemetry) -> Double? {
        for candidate in [account.weeklyPct, account.fiveHourPct, account.modelPct] {
            if let value = candidate, value.isFinite {
                return min(100, max(0, value))
            }
        }
        return nil
    }

    private static func computeAggregateUsage(
        active: [LicensePoolAccountTelemetry]
    ) -> (avgPct: Double?, maxPct: Double?, metricLabel: String?) {
        guard !active.isEmpty else { return (nil, nil, nil) }

        let metrics: [(label: String, extract: (LicensePoolAccountTelemetry) -> Double?)] = [
            ("Wk avg", \.weeklyPct),
            ("5h avg", \.fiveHourPct),
            ("Model avg", \.modelPct),
        ]

        for metric in metrics {
            var sum = 0.0
            var count = 0
            var peak: Double?
            for account in active {
                guard let raw = metric.extract(account), raw.isFinite else { continue }
                let clamped = min(100, max(0, raw))
                sum += clamped
                count += 1
                if peak == nil || clamped > peak! {
                    peak = clamped
                }
            }
            if count > 0 {
                return (sum / Double(count), peak, metric.label)
            }
        }
        return (nil, nil, nil)
    }
}

// MARK: - Consolidated 3-Section Fleet Summary (v1.4.0)

public enum FleetHealthTone: String, Sendable, Equatable, Hashable {
    case ok
    case warn
    case error
    case neutral
}

public struct FleetHealthStripSummary: Sendable, Equatable {
    public let minisOnlineCount: Int
    public let minisTotalCount: Int
    public let minisShortNames: [String]
    public let minisTitle: String
    public let minisTone: FleetHealthTone

    public let voiceTitle: String
    public let voiceDetail: String
    public let voiceTone: FleetHealthTone

    public let serverTitle: String
    public let serverShortSha: String
    public let serverUptime: String
    public let herdrOnline: Bool
    public let serverTone: FleetHealthTone

    public let gcpTitle: String
    public let gcpDetail: String
    public let gcpIsQuiet: Bool
    public let gcpTone: FleetHealthTone

    /// Worst active severity across Minis, Voice, Server, and GCP (for compact top-bar dot).
    public var overallTone: FleetHealthTone {
        let tones = [minisTone, voiceTone, serverTone, gcpTone]
        if tones.contains(.error) { return .error }
        if tones.contains(.warn) { return .warn }
        if tones.contains(.ok) { return .ok }
        return .neutral
    }

    public init(
        minisOnlineCount: Int,
        minisTotalCount: Int,
        minisShortNames: [String],
        minisTitle: String,
        minisTone: FleetHealthTone,
        voiceTitle: String,
        voiceDetail: String,
        voiceTone: FleetHealthTone,
        serverTitle: String,
        serverShortSha: String,
        serverUptime: String,
        herdrOnline: Bool,
        serverTone: FleetHealthTone,
        gcpTitle: String,
        gcpDetail: String,
        gcpIsQuiet: Bool,
        gcpTone: FleetHealthTone
    ) {
        self.minisOnlineCount = minisOnlineCount
        self.minisTotalCount = minisTotalCount
        self.minisShortNames = minisShortNames
        self.minisTitle = minisTitle
        self.minisTone = minisTone
        self.voiceTitle = voiceTitle
        self.voiceDetail = voiceDetail
        self.voiceTone = voiceTone
        self.serverTitle = serverTitle
        self.serverShortSha = serverShortSha
        self.serverUptime = serverUptime
        self.herdrOnline = herdrOnline
        self.serverTone = serverTone
        self.gcpTitle = gcpTitle
        self.gcpDetail = gcpDetail
        self.gcpIsQuiet = gcpIsQuiet
        self.gcpTone = gcpTone
    }
}

public enum FleetSpaceReviewGroupKind: String, CaseIterable, Identifiable, Sendable, Hashable {
    case needsYou = "needs_you"
    case working = "working"
    case idleStale = "idle_stale"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .needsYou: return "Needs You / Blocked"
        case .working: return "Working"
        case .idleStale: return "Idle / Stale"
        }
    }
}

public struct FleetSpaceReviewRow: Identifiable, Sendable, Equatable {
    public var id: String { space.spaceKey }
    public let space: Space
    public let group: FleetSpaceReviewGroupKind
    public let agentModelLabel: String
    public let ctxPct: Int?
    public let contextSeverity: ContextSeverity
    public let idleAgeText: String?
    public let latestUpdate: String
    public let rolloverCandidate: RolloverCandidate?
    public let openDecisionCount: Int
    public let waitingPermissionCount: Int

    public var showsRolloverButton: Bool {
        rolloverCandidate != nil && space.canRollOver
    }

    public init(
        space: Space,
        group: FleetSpaceReviewGroupKind,
        agentModelLabel: String,
        ctxPct: Int?,
        contextSeverity: ContextSeverity,
        idleAgeText: String?,
        latestUpdate: String,
        rolloverCandidate: RolloverCandidate?,
        openDecisionCount: Int,
        waitingPermissionCount: Int
    ) {
        self.space = space
        self.group = group
        self.agentModelLabel = agentModelLabel
        self.ctxPct = ctxPct
        self.contextSeverity = contextSeverity
        self.idleAgeText = idleAgeText
        self.latestUpdate = latestUpdate
        self.rolloverCandidate = rolloverCandidate
        self.openDecisionCount = openDecisionCount
        self.waitingPermissionCount = waitingPermissionCount
    }
}

public struct FleetSpaceReviewGroup: Identifiable, Sendable, Equatable {
    public var id: String { kind.rawValue }
    public let kind: FleetSpaceReviewGroupKind
    public let rows: [FleetSpaceReviewRow]

    public init(kind: FleetSpaceReviewGroupKind, rows: [FleetSpaceReviewRow]) {
        self.kind = kind
        self.rows = rows
    }
}

public struct FleetProviderReviewCard: Identifiable, Sendable, Equatable {
    public var id: String { summary.providerKey }
    public let summary: ConsolidatedLicenseProviderSummary
    public let degradedSeatCount: Int
    public let has409OrExhaustedIssue: Bool
    public let statusHeadline: String
    public let statusTone: FleetHealthTone
    public let poolIssueNote: String?
    public let fiveHourPct: Double?
    public let weeklyPct: Double?
    public let tokens7d: Double
    public let tokens30d: Double

    public init(
        summary: ConsolidatedLicenseProviderSummary,
        degradedSeatCount: Int,
        has409OrExhaustedIssue: Bool,
        statusHeadline: String,
        statusTone: FleetHealthTone,
        poolIssueNote: String?,
        fiveHourPct: Double?,
        weeklyPct: Double?,
        tokens7d: Double,
        tokens30d: Double
    ) {
        self.summary = summary
        self.degradedSeatCount = degradedSeatCount
        self.has409OrExhaustedIssue = has409OrExhaustedIssue
        self.statusHeadline = statusHeadline
        self.statusTone = statusTone
        self.poolIssueNote = poolIssueNote
        self.fiveHourPct = fiveHourPct
        self.weeklyPct = weeklyPct
        self.tokens7d = tokens7d
        self.tokens30d = tokens30d
    }
}

public extension FleetDashboardFormatter {
    /// Extracts a short uppercase machine identifier (e.g. `"build-node-01"` -> `"01"`, `"mini-b"` -> `"MINI-B"`).
    static func shortMachineCode(from label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "MAC" }
        let host = trimmed.split(separator: ".").first.map(String.init) ?? trimmed
        let parts = host.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).map(String.init)
        if let last = parts.last, last.count >= 2 && last.count <= 4 {
            return last.uppercased()
        }
        return String(host.prefix(6)).uppercased()
    }

    /// Formats large token counts cleanly (`"1.4M"`, `"820K"`, `"0"`).
    static func formatCompactTokens(_ count: Double) -> String {
        guard count.isFinite, count > 0 else { return "0" }
        if count >= 1_000_000_000 {
            return String(format: "%.1fB", count / 1_000_000_000.0)
        }
        if count >= 1_000_000 {
            return String(format: "%.1fM", count / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.0fK", count / 1_000.0)
        }
        return "\(Int(count.rounded()))"
    }

    /// Computes the 4-pill Top Health Strip summary for Fleet Summary.
    static func healthStrip(snapshot: DeskSnapshot) -> FleetHealthStripSummary {
        let telemetry = snapshot.telemetry

        // 1. Minis pill
        let machines = telemetry.machines
        let onlineMachines = machines.filter(\.reachable)
        let shortNames = machines.map { shortMachineCode(from: $0.label) }
        let onlineCount = onlineMachines.count
        let totalCount = machines.count
        let anyWarn = onlineMachines.contains(where: { $0.health == .warn })
        let minisTitle: String
        let minisTone: FleetHealthTone
        if totalCount == 0 {
            minisTitle = "Minis: --"
            minisTone = .neutral
        } else {
            let namesJoined = shortNames.joined(separator: ", ")
            minisTitle = "\(onlineCount)/\(totalCount) Online: \(namesJoined)"
            if onlineCount == 0 {
                minisTone = .error
            } else if onlineCount < totalCount || anyWarn {
                minisTone = .warn
            } else {
                minisTone = .ok
            }
        }

        // 2. Live Voice pill
        let audioRoute = telemetry.audioRoute
        let voiceStatus = snapshot.voice
        let voiceTitle: String
        let voiceDetail: String
        let voiceTone: FleetHealthTone
        if voiceStatus.ready {
            if let route = audioRoute {
                if route.blackholeActive {
                    voiceTitle = "Voice: BlackHole"
                    voiceDetail = "Route active (\(route.input ?? "BlackHole"))"
                    voiceTone = .ok
                } else {
                    voiceTitle = "Voice: Route Off"
                    voiceDetail = "BlackHole inactive"
                    voiceTone = .warn
                }
            } else {
                voiceTitle = "Voice: Ready"
                voiceDetail = voiceStatus.label
                voiceTone = .ok
            }
        } else if voiceStatus.engine == .unconfigured {
            voiceTitle = "Voice: Standby"
            voiceDetail = voiceStatus.hint
            voiceTone = .neutral
        } else {
            voiceTitle = "Voice: Not Ready"
            voiceDetail = voiceStatus.hint
            voiceTone = .warn
        }

        // 3. Server pill
        let stats = telemetry.techStats
        let shortSha = formatShortSha(stats?.serverGitSha)
        let uptime = stats.map { formatUptime($0.serverUptimeS) } ?? "--"
        let herdrOnline = stats?.herdrOnline ?? snapshot.herdrOnline
        let serverTitle: String
        let serverTone: FleetHealthTone
        if !herdrOnline {
            serverTitle = "Herdr Offline"
            serverTone = .error
        } else if shortSha != "--" && uptime != "--" {
            serverTitle = "Server \(shortSha) · \(uptime)"
            serverTone = .ok
        } else if uptime != "--" {
            serverTitle = "Server · \(uptime)"
            serverTone = .ok
        } else {
            serverTitle = "Server Online"
            serverTone = .ok
        }

        // 4. GCP Spot pill (quiet when idle, highlighted if active or near budget cap)
        let gcp = telemetry.gcpBurst
        let capRatio = gcp.capUsd > 0 ? (gcp.mtdUsd / gcp.capUsd) : 0
        let isNearCap = gcp.capUsd > 0 && capRatio >= 0.80
        let isOverCap = gcp.capUsd > 0 && capRatio >= 0.95
        let gcpTitle: String
        let gcpDetail: String
        let gcpIsQuiet: Bool
        let gcpTone: FleetHealthTone
        if let err = gcp.error, !err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            gcpTitle = "GCP Spot: Error"
            gcpDetail = err
            gcpIsQuiet = false
            gcpTone = .error
        } else if gcp.running > 0 {
            gcpTitle = String(format: "GCP Spot: %d VM%@ · $%.2f/h", gcp.running, gcp.running == 1 ? "" : "s", gcp.hourlyUsd)
            gcpDetail = gcp.capUsd > 0
                ? String(format: "$%.0f / $%.0f MTD", gcp.mtdUsd, gcp.capUsd)
                : String(format: "$%.2f MTD", gcp.mtdUsd)
            gcpIsQuiet = false
            gcpTone = isOverCap ? .error : .warn
        } else if isNearCap {
            gcpTitle = String(format: "GCP Cap: $%.0f/$%.0f", gcp.mtdUsd, gcp.capUsd)
            gcpDetail = "0 VMs running · approaching monthly cap"
            gcpIsQuiet = false
            gcpTone = isOverCap ? .error : .warn
        } else {
            gcpTitle = "GCP Spot: 0 VMs"
            gcpDetail = gcp.capUsd > 0
                ? String(format: "Idle · $%.0f/$%.0f MTD", gcp.mtdUsd, gcp.capUsd)
                : "Idle"
            gcpIsQuiet = true
            gcpTone = .neutral
        }

        return FleetHealthStripSummary(
            minisOnlineCount: onlineCount,
            minisTotalCount: totalCount,
            minisShortNames: shortNames,
            minisTitle: minisTitle,
            minisTone: minisTone,
            voiceTitle: voiceTitle,
            voiceDetail: voiceDetail,
            voiceTone: voiceTone,
            serverTitle: serverTitle,
            serverShortSha: shortSha,
            serverUptime: uptime,
            herdrOnline: herdrOnline,
            serverTone: serverTone,
            gcpTitle: gcpTitle,
            gcpDetail: gcpDetail,
            gcpIsQuiet: gcpIsQuiet,
            gcpTone: gcpTone
        )
    }

    /// Groups all Spaces into the 3 Fleet & Session Review buckets (`Needs You / Blocked`, `Working`, `Idle / Stale`).
    static func reviewGroups(
        snapshot: DeskSnapshot,
        now: Date = Date()
    ) -> [FleetSpaceReviewGroup] {
        let rolloversByKey = Dictionary(
            snapshot.rolloverCandidates.map { ($0.spaceKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let permsByKey = Dictionary(grouping: snapshot.permissions, by: \.spaceKey)
        let openDecisionsByKey = Dictionary(grouping: snapshot.openDecisions, by: \.spaceKey)

        var needsYouRows: [FleetSpaceReviewRow] = []
        var workingRows: [FleetSpaceReviewRow] = []
        var idleRows: [FleetSpaceReviewRow] = []

        for space in snapshot.sortedSpaces {
            let perms = permsByKey[space.spaceKey] ?? []
            let openDecs = openDecisionsByKey[space.spaceKey] ?? []
            let decisionCount = max(space.openDecisionCount, openDecs.count)
            let permCount = max(space.blockedCount, perms.count)
            let rollover = rolloversByKey[space.spaceKey]

            let group: FleetSpaceReviewGroupKind
            if space.isBlocked || decisionCount > 0 || permCount > 0 {
                group = .needsYou
            } else if space.isActivelyWorking {
                group = .working
            } else {
                group = .idleStale
            }

            let meta = SessionMetadataFormatter.format(space: space, pane: space.primaryPane, isLocked: false)
            let agentModel: String = {
                if let agent = meta.agentLabel, let model = meta.modelLabel {
                    return meta.showsDistinctAgentBadge ? "\(agent) · \(model)" : model
                }
                return meta.modelLabel ?? meta.agentLabel ?? "Shell"
            }()

            let latestUpdate = bestLatestUpdateLine(for: space, perms: perms, openDecisions: openDecs)
            let idleAge = formatIdleAge(for: space, rolloverCandidate: rollover, now: now)

            let row = FleetSpaceReviewRow(
                space: space,
                group: group,
                agentModelLabel: agentModel,
                ctxPct: meta.contextPercent,
                contextSeverity: meta.contextSeverity,
                idleAgeText: idleAge,
                latestUpdate: latestUpdate,
                rolloverCandidate: rollover,
                openDecisionCount: decisionCount,
                waitingPermissionCount: permCount
            )

            switch group {
            case .needsYou: needsYouRows.append(row)
            case .working: workingRows.append(row)
            case .idleStale: idleRows.append(row)
            }
        }

        // Needs You: blocked first, then highest decision/permission count, then Space number
        needsYouRows.sort { lhs, rhs in
            if lhs.space.isBlocked != rhs.space.isBlocked {
                return lhs.space.isBlocked && !rhs.space.isBlocked
            }
            if lhs.openDecisionCount != rhs.openDecisionCount {
                return lhs.openDecisionCount > rhs.openDecisionCount
            }
            return lhs.space.number < rhs.space.number
        }

        // Idle / Stale: rollover candidates surfaced first, then Space number
        idleRows.sort { lhs, rhs in
            let lRoll = lhs.showsRolloverButton
            let rRoll = rhs.showsRolloverButton
            if lRoll != rRoll { return lRoll && !rRoll }
            return lhs.space.number < rhs.space.number
        }

        var groups: [FleetSpaceReviewGroup] = []
        if !needsYouRows.isEmpty {
            groups.append(FleetSpaceReviewGroup(kind: .needsYou, rows: needsYouRows))
        }
        if !workingRows.isEmpty {
            groups.append(FleetSpaceReviewGroup(kind: .working, rows: workingRows))
        }
        if !idleRows.isEmpty {
            groups.append(FleetSpaceReviewGroup(kind: .idleStale, rows: idleRows))
        }
        return groups
    }

    /// Formats a concise idle/activity age for a Space (`"now"`, `"4m"`, `"2h"`, `"3d"`).
    static func formatIdleAge(
        for space: Space,
        rolloverCandidate: RolloverCandidate?,
        now: Date = Date()
    ) -> String? {
        if let cand = rolloverCandidate, cand.staleMinutes.isFinite, cand.staleMinutes >= 1 {
            return formatCompactMinutes(cand.staleMinutes)
        }
        let anchorDate: Date? = {
            if space.isBlocked, let blocked = space.blockedSince, let parsed = SpaceAttentionEvaluator.parseTimestamp(blocked) {
                return parsed
            }
            if let finished = space.lastFinishedAt, let parsed = SpaceAttentionEvaluator.parseTimestamp(finished) {
                return parsed
            }
            let rawEpoch = max(space.updatedAt, space.primaryPane?.updatedAt ?? 0)
            guard rawEpoch > 0 else { return nil }
            let seconds = rawEpoch > 10_000_000_000 ? (rawEpoch / 1000.0) : rawEpoch
            return Date(timeIntervalSince1970: seconds)
        }()
        guard let anchorDate else { return nil }
        let deltaSeconds = max(0, now.timeIntervalSince(anchorDate))
        if deltaSeconds < 60 { return "now" }
        return formatCompactMinutes(deltaSeconds / 60.0)
    }

    private static func formatCompactMinutes(_ minutes: Double) -> String {
        let mins = max(1, Int(minutes.rounded(.down)))
        if mins < 60 { return "\(mins)m" }
        let hours = mins / 60
        if hours < 24 {
            let rem = mins % 60
            return rem > 0 ? "\(hours)h \(rem)m" : "\(hours)h"
        }
        let days = hours / 24
        return "\(days)d"
    }

    private static func bestLatestUpdateLine(
        for space: Space,
        perms: [PermissionPrompt],
        openDecisions: [DecisionCard]
    ) -> String {
        if let perm = perms.first {
            let clean = singleLineClean(perm.promptText)
            if !clean.isEmpty { return clean }
        }
        if let dec = openDecisions.first {
            let clean = singleLineClean(dec.question)
            if !clean.isEmpty { return clean }
        }
        if let line = space.lastLine {
            let clean = singleLineClean(line)
            if !clean.isEmpty { return clean }
        }
        let summaryClean = singleLineClean(space.summary)
        if !summaryClean.isEmpty { return summaryClean }
        if let lastFeed = space.feed.last(where: { !singleLineClean($0.text).isEmpty }) {
            return singleLineClean(lastFeed.text)
        }
        return "Idle"
    }

    private static func singleLineClean(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Builds concise Quotas & Burn review cards for Antigravity, Claude, and Codex (plus any extra router provider).
    static func providerReviewCards(from telemetry: FleetTelemetry) -> [FleetProviderReviewCard] {
        let baseSummaries = consolidatedLicenseProviders(from: telemetry)
        let metrics7d = tokenWindowMetrics(from: telemetry, windowDays: 7)
        let metrics30d = tokenWindowMetrics(from: telemetry, windowDays: 30)

        return baseSummaries.map { summary in
            let tokens7d: Double
            let tokens30d: Double
            switch summary.kind {
            case .antigravity:
                tokens7d = metrics7d.agyTokens
                tokens30d = metrics30d.agyTokens
            case .claude:
                tokens7d = metrics7d.claudeTokens
                tokens30d = metrics30d.claudeTokens
            case .codex:
                tokens7d = metrics7d.codexTokens
                tokens30d = metrics30d.codexTokens
            case nil:
                tokens7d = 0
                tokens30d = 0
            }

            // Detect degraded / 409 / exhausted / capped seats across active accounts
            var degradedSeats = 0
            var has409OrExhausted = false
            for acct in summary.activeAccounts {
                let badge = accountBadge(for: acct)
                let reasonLower = (acct.reason ?? "").lowercased()
                let is409 = reasonLower.contains("409")
                    || reasonLower.contains("exhaust")
                    || reasonLower.contains("quota")
                    || reasonLower.contains("rate")
                    || reasonLower.contains("conflict")
                    || reasonLower.contains("degrad")
                if is409 || badge.tone == .capped {
                    has409OrExhausted = true
                }
                if !acct.ready || badge.tone == .capped || badge.tone == .unavailable || is409 {
                    degradedSeats += 1
                }
            }

            let fiveHourPct: Double? = {
                if let p = summary.personalQuota?.sessionPct, p.isFinite {
                    return min(100, max(0, p))
                }
                let vals = summary.activeAccounts.compactMap(\.fiveHourPct).filter(\.isFinite)
                guard !vals.isEmpty else { return nil }
                return min(100, max(0, vals.reduce(0, +) / Double(vals.count)))
            }()

            let weeklyPct: Double? = {
                if let p = summary.personalQuota?.weekPct, p.isFinite {
                    return min(100, max(0, p))
                }
                let vals = summary.activeAccounts.compactMap(\.weeklyPct).filter(\.isFinite)
                guard !vals.isEmpty else { return nil }
                return min(100, max(0, vals.reduce(0, +) / Double(vals.count)))
            }()

            let statusHeadline: String
            let statusTone: FleetHealthTone
            let poolIssueNote: String?

            if summary.totalCount > 0 {
                statusHeadline = "\(summary.readyCount)/\(summary.totalCount) Ready"
                if summary.readyCount == 0 {
                    statusTone = .error
                    poolIssueNote = has409OrExhausted ? "Pool exhausted / 409" : "No seats ready"
                } else if degradedSeats > 0 || summary.expiredCount > 0 {
                    statusTone = .warn
                    if has409OrExhausted {
                        poolIssueNote = "\(degradedSeats) seat\(degradedSeats == 1 ? "" : "s") degraded / capped"
                    } else if degradedSeats > 0 {
                        poolIssueNote = "\(degradedSeats) seat\(degradedSeats == 1 ? "" : "s") unavailable"
                    } else {
                        poolIssueNote = "\(summary.expiredCount) expired"
                    }
                } else {
                    statusTone = .ok
                    poolIssueNote = nil
                }
            } else if summary.isPoolAwaitingRouter {
                statusHeadline = "Personal Quota"
                statusTone = (fiveHourPct ?? 0) >= 90 || (weeklyPct ?? 0) >= 90 ? .warn : .neutral
                poolIssueNote = summary.poolStatusNote
            } else if let pq = summary.personalQuota {
                if pq.state == .ok {
                    let peak = max(fiveHourPct ?? 0, weeklyPct ?? 0)
                    statusHeadline = peak >= 95 ? "Near Limit" : "Active"
                    statusTone = peak >= 95 ? .error : (peak >= 80 ? .warn : .ok)
                    poolIssueNote = nil
                } else {
                    statusHeadline = pq.state.rawValue.replacingOccurrences(of: "_", with: " ").capitalized
                    statusTone = .warn
                    poolIssueNote = pq.reason
                }
            } else {
                statusHeadline = "No Data"
                statusTone = .neutral
                poolIssueNote = nil
            }

            return FleetProviderReviewCard(
                summary: summary,
                degradedSeatCount: degradedSeats,
                has409OrExhaustedIssue: has409OrExhausted,
                statusHeadline: statusHeadline,
                statusTone: statusTone,
                poolIssueNote: poolIssueNote,
                fiveHourPct: fiveHourPct,
                weeklyPct: weeklyPct,
                tokens7d: tokens7d,
                tokens30d: tokens30d
            )
        }
    }
}
