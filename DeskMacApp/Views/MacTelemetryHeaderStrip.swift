import DeskCore
import SwiftUI

// MARK: - Desk 1.5.0 Header Telemetry Strip

/// Glanceable telemetry for the controller header. It owns its observation of the volatile telemetry
/// snapshot, so telemetry ticks re-run only this strip, never the header bar, the feed or the rail.
///
/// Narrow windows: the header gives this strip whatever width the buttons leave (lowest layout
/// priority). The strip measures that width and drops the token chart first, then captions, so the
/// header's action buttons are never clipped. One copy of each capsule exists, so each popover is
/// anchored to its own capsule.
struct MacTelemetryHeaderStrip: View {
    let store: DeskStore
    /// The person opened the details of one of the capsules.
    var onInspect: () -> Void = {}

    @Environment(\.deskPalette) private var palette
    @State private var showMinis = false
    @State private var showQuotas = false
    @State private var showTokens = false
    @State private var availableWidth: CGFloat = .infinity

    /// Widths at which each optional piece still fits (capsules are about 95-130 pt each).
    private static let tokenChartMinWidth: CGFloat = 390
    private static let captionsMinWidth: CGFloat = 255
    private static let quotaMinWidth: CGFloat = 150

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacTelemetryHeaderStrip")
        let telemetry = store.telemetrySnapshot
        let machines = FleetDashboardFormatter.orderedHeaderMachines(telemetry.machines)
        let cards = FleetDashboardFormatter.primaryProviderCards(
            FleetDashboardFormatter.providerReviewCards(from: telemetry)
        )
        let availability = FleetDashboardFormatter.availabilitySummary(for: cards)
        let metrics = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: 7)

        let width = availableWidth
        let showCaptions = width >= Self.captionsMinWidth

        HStack(spacing: 6) {
            minisCapsule(machines, showCaption: showCaptions)
                .popover(isPresented: $showMinis, arrowEdge: .bottom) {
                    MacMinisHealthPopover(machines: machines)
                        .environment(\.deskPalette, palette)
                        .preferredColorScheme(palette.isDark ? .dark : .light)
                }
            if width >= Self.quotaMinWidth {
                quotaCapsule(availability, showLabel: showCaptions)
                    .popover(isPresented: $showQuotas, arrowEdge: .bottom) {
                        MacHeaderQuotaPopover(cards: cards)
                            .environment(\.deskPalette, palette)
                            .preferredColorScheme(palette.isDark ? .dark : .light)
                    }
            }
            if width >= Self.tokenChartMinWidth {
                tokenCapsule(metrics)
                    .popover(isPresented: $showTokens, arrowEdge: .bottom) {
                        MacHeaderTokenPopover(telemetry: telemetry)
                            .environment(\.deskPalette, palette)
                            .preferredColorScheme(palette.isDark ? .dark : .light)
                    }
            }
        }
        .fixedSize()
        .tourRegion(.stats)
        .frame(minWidth: 0, maxWidth: .infinity)
        .clipped()
        .onChange(of: showMinis || showQuotas || showTokens) { _, isOpen in
            if isOpen { onInspect() }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width.rounded()
        } action: { newWidth in
            if availableWidth != newWidth { availableWidth = newWidth }
            if newWidth < Self.quotaMinWidth { showQuotas = false }
            if newWidth < Self.tokenChartMinWidth { showTokens = false }
        }
    }

    private func minisCapsule(_ machines: [MachineTelemetry], showCaption: Bool) -> some View {
        Button {
            showQuotas = false
            showTokens = false
            showMinis.toggle()
        } label: {
            HStack(spacing: 5) {
                if machines.isEmpty {
                    Circle()
                        .fill(palette.inkTertiary.opacity(0.55))
                        .frame(width: 6, height: 6)
                } else {
                    ForEach(machines) { machine in
                        HStack(spacing: 3) {
                            Circle()
                                .fill(miniColor(machine))
                                .frame(width: 6, height: 6)
                            if showCaption {
                                Text(shortMachineLabel(machine.label))
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(palette.inkSecondary)
                            }
                        }
                    }
                }
            }
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(palette.surfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(machines.isEmpty ? "Waiting for fleet telemetry" : "Inspect " + machines.map(\.label).joined(separator: ", "))
    }

    private func quotaCapsule(_ availability: FleetAvailabilitySummary?, showLabel: Bool) -> some View {
        Button {
            showMinis = false
            showTokens = false
            showQuotas.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.accent)
                if showLabel {
                    Text("A/C/C")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                }
                Text(availability.map { "\(Int($0.averageFreePct.rounded()))% free" } ?? "--")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(MacQuotaTone.color(worstUsedPct: availability?.worstUsedPct, palette: palette))
            }
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(palette.surfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Average free quota across Antigravity, Claude and Codex. The colour follows the most-used provider.")
    }

    private func tokenCapsule(_ metrics: TokenWindowMetrics) -> some View {
        let total = FleetDashboardFormatter.formatCompactTokens(metrics.totalTokens)
        return Button {
            showMinis = false
            showQuotas = false
            showTokens.toggle()
        } label: {
            HStack(spacing: 5) {
                Text("TOK")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                MacHeaderTokenBars(days: metrics.days, palette: palette)
                    .frame(width: 48, height: 18)
                Text(total)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)
            }
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(palette.surfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Token usage, last 7 days. Click for the daily breakdown and the last 30 days.")
        .accessibilityLabel("Token usage, last 7 days: \(total). Click to inspect 7-day and 30-day usage.")
    }

    private func miniColor(_ machine: MachineTelemetry) -> Color {
        guard machine.reachable else { return palette.blocked }
        switch machine.health {
        case .ok: return palette.working
        case .busy: return palette.accent
        case .warn: return palette.waiting
        case .idle: return palette.inkTertiary
        }
    }

    private func shortMachineLabel(_ label: String) -> String {
        let lower = label.lowercased()
        if lower.contains("mini-jn") { return "JN" }
        if lower.contains("mini-cg") { return "CG" }
        if lower.contains("mini-iv") { return "IV" }
        return String(label.prefix(3)).uppercased()
    }
}

/// Quota colour from percent USED: exhausted (100) red, warning (90) amber, otherwise green.
enum MacQuotaTone {
    static func color(worstUsedPct: Double?, palette: DeskPalette) -> Color {
        guard let used = worstUsedPct else { return palette.inkTertiary }
        if used >= FleetDashboardFormatter.quotaExhaustedUsedPct { return palette.blocked }
        if used >= FleetDashboardFormatter.quotaWarningUsedPct { return palette.waiting }
        return palette.working
    }
}

struct MacHeaderTokenBars: View {
    let days: [TokenDayTelemetry]
    let palette: DeskPalette

    var body: some View {
        let values = MacHeaderTokenBars.dailyTotals(days)
        let peak = max(values.max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(palette.accent.opacity(value > 0 ? 0.9 : 0.22))
                    .frame(height: max(2, 16 * value / peak))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// The last seven days' totals, oldest first (falls back to the per-provider sum).
    static func dailyTotals(_ days: [TokenDayTelemetry]) -> [Double] {
        let recent = Array(days.sorted { $0.day < $1.day }.suffix(7))
        return recent.map { day in
            max(0, day.totalTokens ?? ((day.claudeTokens ?? 0) + (day.codexTokens ?? 0) + (day.agyTokens ?? 0)))
        }
    }
}

private struct MacHeaderQuotaPopover: View {
    let cards: [FleetProviderReviewCard]
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Available quota")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            ForEach(cards) { card in
                let availability = FleetDashboardFormatter.providerAvailability(for: card)
                HStack(spacing: 8) {
                    Circle().fill(providerColor(card.summary.kind)).frame(width: 6, height: 6)
                    Text(card.summary.displayName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                    Spacer()
                    if let availability {
                        Text(basisLabel(availability.basis))
                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.inkTertiary)
                    }
                    Text(availability.map { "\(Int($0.freePct.rounded()))% free" } ?? "--")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(MacQuotaTone.color(worstUsedPct: availability?.usedPct, palette: palette))
                }
            }
            if cards.isEmpty {
                Text("Waiting for provider telemetry...")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .padding(14)
        .frame(width: 260)
        .background(palette.surface)
    }

    private func basisLabel(_ basis: FleetQuotaBasis) -> String {
        switch basis {
        case .weekly: return "WEEK"
        case .model: return "MODEL"
        case .fiveHour: return "5H"
        }
    }

    private func providerColor(_ kind: ConsolidatedLicenseProviderKind?) -> Color {
        switch kind {
        case .antigravity: return palette.voiceActive
        case .claude: return palette.accent
        case .codex: return palette.working
        case nil: return palette.inkSecondary
        }
    }
}
