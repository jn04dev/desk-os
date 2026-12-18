import Foundation

// MARK: - Mac header telemetry strip helpers (Desk 1.5.0, JND-114)
//
// Quota polarity: every provider percentage in the telemetry payload (`weeklyPct`, `fiveHourPct`,
// `modelPct`, `QuotaAccountTelemetry.weekPct` / `sessionPct`) is percent USED. `accountBadge(for:)`
// treats `>= 100` as capped and the provider cards treat `>= 90` as a warning. The header shows
// percent FREE, which is `100 - used`.

/// Which usage window a provider's availability was read from.
public enum FleetQuotaBasis: String, Sendable, Equatable {
    /// Weekly window (`FleetProviderReviewCard.weeklyPct`).
    case weekly
    /// Per-model cap, averaged over ready accounts (Antigravity often reports only this).
    case model
    /// Five-hour session window (`FleetProviderReviewCard.fiveHourPct`).
    case fiveHour
}

/// How much of one provider's quota is used and free.
public struct FleetProviderAvailability: Sendable, Equatable {
    /// Percent used, clamped to 0...100.
    public let usedPct: Double
    public let basis: FleetQuotaBasis

    public init(usedPct: Double, basis: FleetQuotaBasis) {
        self.usedPct = min(100, max(0, usedPct))
        self.basis = basis
    }

    /// Percent free (`100 - usedPct`).
    public var freePct: Double { 100 - usedPct }
    /// At or above 90% used.
    public var isWarning: Bool { usedPct >= FleetDashboardFormatter.quotaWarningUsedPct }
    /// At or above 100% used.
    public var isExhausted: Bool { usedPct >= FleetDashboardFormatter.quotaExhaustedUsedPct }
}

/// The header capsule's summary across the primary providers.
public struct FleetAvailabilitySummary: Sendable, Equatable {
    /// Mean of the providers' free percentages.
    public let averageFreePct: Double
    /// The most-used provider's used percentage (drives the capsule colour).
    public let worstUsedPct: Double
    /// Providers that contributed a value.
    public let providerCount: Int

    public var isWarning: Bool { worstUsedPct >= FleetDashboardFormatter.quotaWarningUsedPct }
    public var isExhausted: Bool { worstUsedPct >= FleetDashboardFormatter.quotaExhaustedUsedPct }
}

public extension FleetDashboardFormatter {
    /// Used percentage at which a provider shows a warning.
    static let quotaWarningUsedPct: Double = 90
    /// Used percentage at which a provider is exhausted.
    static let quotaExhaustedUsedPct: Double = 100

    /// Hosts the header lists first, in this order, when telemetry reports them.
    static let preferredHeaderMachineOrder = ["office-mini-jn", "office-mini-cg", "office-mini-iv"]

    /// A provider's availability: the weekly window when reported, else the average per-model cap
    /// (Antigravity) of its ready accounts, or of every active account when none is ready (so an
    /// all-exhausted pool reads 100% used, never "no data"), else the five-hour window. `nil` when
    /// none is reported.
    static func providerAvailability(for card: FleetProviderReviewCard) -> FleetProviderAvailability? {
        if let weekly = card.weeklyPct, weekly.isFinite {
            return FleetProviderAvailability(usedPct: weekly, basis: .weekly)
        }
        let modelValues: (([LicensePoolAccountTelemetry]) -> [Double]) = { accounts in
            accounts.compactMap(\.modelPct).filter(\.isFinite).map { min(100, max(0, $0)) }
        }
        let active = card.summary.activeAccounts
        var models = modelValues(active.filter(\.ready))
        if models.isEmpty { models = modelValues(active) }
        if !models.isEmpty {
            return FleetProviderAvailability(
                usedPct: models.reduce(0, +) / Double(models.count),
                basis: .model
            )
        }
        if let fiveHour = card.fiveHourPct, fiveHour.isFinite {
            return FleetProviderAvailability(usedPct: fiveHour, basis: .fiveHour)
        }
        return nil
    }

    /// Antigravity, Claude and Codex cards only (the header's "A/C/C" capsule).
    static func primaryProviderCards(_ cards: [FleetProviderReviewCard]) -> [FleetProviderReviewCard] {
        cards.filter { $0.summary.kind != nil }
    }

    /// Average free percentage and worst used percentage over `cards` that report availability.
    static func availabilitySummary(for cards: [FleetProviderReviewCard]) -> FleetAvailabilitySummary? {
        let values = cards.compactMap(providerAvailability(for:))
        guard !values.isEmpty else { return nil }
        let averageFree = values.map(\.freePct).reduce(0, +) / Double(values.count)
        let worstUsed = values.map(\.usedPct).max() ?? 0
        return FleetAvailabilitySummary(
            averageFreePct: averageFree,
            worstUsedPct: worstUsed,
            providerCount: values.count
        )
    }

    /// Machines for the header dots: `preferredHeaderMachineOrder` first (when present), then every
    /// other reported machine by label. Labels match case-insensitively; duplicates are dropped.
    static func orderedHeaderMachines(_ machines: [MachineTelemetry]) -> [MachineTelemetry] {
        var seen = Set<String>()
        var unique: [MachineTelemetry] = []
        for machine in machines {
            let key = machine.label.lowercased()
            if seen.insert(key).inserted { unique.append(machine) }
        }
        let rank: (MachineTelemetry) -> Int = { machine in
            preferredHeaderMachineOrder.firstIndex(of: machine.label.lowercased()) ?? preferredHeaderMachineOrder.count
        }
        return unique.sorted { lhs, rhs in
            let lhsRank = rank(lhs)
            let rhsRank = rank(rhs)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }
    }

    /// Caption for the header dots: `"3 minis"`, `"1 mini"`, `"4 hosts"` (when any is not a mini),
    /// or `"No hosts"`.
    static func headerMachineCountLabel(_ machines: [MachineTelemetry]) -> String {
        guard !machines.isEmpty else { return "No hosts" }
        let allMinis = machines.allSatisfy { $0.label.lowercased().contains("mini") }
        let noun = allMinis ? "mini" : "host"
        return "\(machines.count) \(noun)\(machines.count == 1 ? "" : "s")"
    }
}
