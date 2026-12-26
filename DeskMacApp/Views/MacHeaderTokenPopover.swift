import DeskCore
import SwiftUI

/// Daily token usage, opened from the header strip's token capsule: the last 7 days, and the last 30 behind
/// a second button (JND-158).
struct MacHeaderTokenPopover: View {
    let telemetry: FleetTelemetry

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var window: TokenUsageWindow = .sevenDays
    @State private var selectedDayId: String?

    private static let rowHeight: CGFloat = 22
    private static let listMaxHeight: CGFloat = 220

    var body: some View {
        let breakdown = TokenUsageBreakdown(telemetry: telemetry, window: window)
        let selectedDay = breakdown.day(id: selectedDayId)

        VStack(alignment: .leading, spacing: 12) {
            header(breakdown)
            stats(breakdown)
            if breakdown.hasDailyUsage {
                VStack(alignment: .leading, spacing: 6) {
                    MacTokenDayChart(breakdown: breakdown, selectedDay: selectedDay, onSelect: toggleSelection)
                    inspector(selectedDay)
                }
                providerCards(breakdown.providers)
                dayList(breakdown, selectedDay: selectedDay)
            }
            if let note = breakdown.note {
                Text(note)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            windowFooter(breakdown)
        }
        .padding(14)
        .frame(width: 400)
        .background(palette.surface)
    }

    private func toggleSelection(_ dayId: String) {
        selectedDayId = selectedDayId == dayId ? nil : dayId
    }

    // MARK: Header

    private func header(_ breakdown: TokenUsageBreakdown) -> some View {
        HStack(spacing: 6) {
            Text("Token Usage")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Text(breakdown.window.badge)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 1.5)
                .background(palette.accent.opacity(0.14), in: Capsule())
            Spacer()
            Text(breakdown.totalLabel)
                .font(.system(size: 17, weight: .bold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func stats(_ breakdown: TokenUsageBreakdown) -> some View {
        HStack(alignment: .top, spacing: 12) {
            stat("Active days", value: "\(breakdown.activeDays) of \(breakdown.window.rawValue)")
            stat(
                "Daily average",
                value: breakdown.activeDays > 0
                    ? FleetDashboardFormatter.formatCompactTokens(breakdown.avgDailyTokens)
                    : "--"
            )
            if breakdown.window == .thirtyDays {
                stat("Peak day", value: peakLabel(breakdown.peakDay))
                    .transition(.opacity)
            }
        }
    }

    private func peakLabel(_ peak: TokenPeakDayTelemetry?) -> String {
        guard let peak else { return "--" }
        let date = FleetDashboardFormatter.formatShortDayLabel(peak.day)
        guard peak.totalTokens > 0 else { return date }
        return "\(date) · \(FleetDashboardFormatter.formatCompactTokens(peak.totalTokens))"
    }

    private func stat(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1.5) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(palette.inkTertiary)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Selected day

    /// Always one line tall, so selecting a bar never moves what is below it.
    private func inspector(_ day: TokenUsageDay?) -> some View {
        Group {
            if let day {
                MacTokenDayColumns(day: day, isEmphasized: true)
            } else {
                Text("Click a bar to inspect that day")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: Providers

    private func providerCards(_ shares: [TokenUsageProviderShare]) -> some View {
        HStack(spacing: 6) {
            ForEach(shares) { share in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(palette.color(for: share.provider))
                            .frame(width: 6, height: 6)
                        Text(share.provider.displayName)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(FleetDashboardFormatter.formatCompactTokens(share.tokens))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkPrimary)
                        Spacer(minLength: 0)
                        Text(share.shareLabel)
                            .font(.system(size: 10, weight: .medium, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkTertiary)
                    }
                    .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Daily list

    @ViewBuilder
    private func dayList(_ breakdown: TokenUsageBreakdown, selectedDay: TokenUsageDay?) -> some View {
        let rows = VStack(spacing: 0) {
            ForEach(breakdown.newestFirstDays) { day in
                MacTokenDayColumns(day: day, isEmphasized: false)
                    .padding(.horizontal, 8)
                    .frame(height: Self.rowHeight)
                    .background(
                        day.id == selectedDay?.id ? palette.surfaceMuted : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                    )
            }
        }
        if breakdown.window == .thirtyDays {
            // As tall as its rows, up to the cap. It gives up height when the popover cannot grow (a short
            // screen), so the header above and the button below are never cut off.
            let height = min(Self.rowHeight * CGFloat(breakdown.days.count), Self.listMaxHeight)
            ScrollView(.vertical) { rows }
                .frame(minHeight: 0, idealHeight: height, maxHeight: height)
        } else {
            rows
        }
    }

    // MARK: 7 / 30 days

    @ViewBuilder
    private func windowFooter(_ breakdown: TokenUsageBreakdown) -> some View {
        if breakdown.isThirtyDayAvailable {
            let isExpanded = breakdown.window == .thirtyDays
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    window = breakdown.window.toggled
                    selectedDayId = nil
                }
            } label: {
                HStack(spacing: 5) {
                    Text(isExpanded ? "Show last 7 days" : "Show last 30 days")
                        .font(.system(size: 11, weight: .semibold))
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(palette.inkPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(MacScalePressButtonStyle())
        } else {
            Text(TokenUsageBreakdown.thirtyDayUnavailableNote)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.inkTertiary)
                .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Chart

/// One stacked bar per day, oldest first. Clicking a bar selects its day; clicking it again clears it.
private struct MacTokenDayChart: View {
    let breakdown: TokenUsageBreakdown
    let selectedDay: TokenUsageDay?
    let onSelect: (String) -> Void

    @Environment(\.deskPalette) private var palette

    private static let barAreaHeight: CGFloat = 72

    var body: some View {
        let isDense = breakdown.days.count > 14
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: isDense ? 1 : 4) {
                ForEach(breakdown.days) { day in
                    column(day, isDense: isDense)
                }
            }
            .frame(height: Self.barAreaHeight + 6)

            HStack {
                Text(breakdown.days.first?.dateLabel ?? "")
                Spacer()
                Text(breakdown.days.last?.dateLabel ?? "")
            }
            .font(.system(size: 9.5, design: .monospaced).monospacedDigit())
            .foregroundStyle(palette.inkTertiary)
            .accessibilityHidden(true)
        }
    }

    private func column(_ day: TokenUsageDay, isDense: Bool) -> some View {
        let isSelected = day.id == selectedDay?.id
        return Button {
            onSelect(day.id)
        } label: {
            bar(day, cornerRadius: isDense ? 2 : 3)
                .opacity(opacity(day, isSelected: isSelected))
                .padding(.horizontal, isDense ? 1 : 4)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .background(
                    isSelected ? palette.surfaceMuted : Color.clear,
                    in: RoundedRectangle(cornerRadius: isDense ? 3 : 5, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(day.dateLabel): \(day.totalLabel)")
        .accessibilityLabel(day.accessibilitySummary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func bar(_ day: TokenUsageDay, cornerRadius: CGFloat) -> some View {
        if day.barSegments.isEmpty {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(palette.inkTertiary.opacity(0.35))
                .frame(height: 2)
        } else {
            let height = max(3, Self.barAreaHeight * breakdown.barFraction(for: day))
            VStack(spacing: 0) {
                ForEach(Array(day.barSegments.enumerated().reversed()), id: \.offset) { _, segment in
                    Rectangle()
                        .fill(segment.provider.map(palette.color(for:)) ?? palette.inkTertiary)
                        .frame(height: height * segment.fraction)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    /// Today is still counting, so it is always a little fainter; other days step back while one is selected.
    private func opacity(_ day: TokenUsageDay, isSelected: Bool) -> Double {
        let base = day.isPartial ? 0.6 : 1
        return selectedDay == nil || isSelected ? base : base * 0.45
    }
}

// MARK: - One day as columns

/// Date, total and the three provider counts, in columns that line up from row to row.
private struct MacTokenDayColumns: View {
    let day: TokenUsageDay
    let isEmphasized: Bool

    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Text(day.dateLabel)
                    .font(.system(size: 10.5, weight: isEmphasized ? .bold : .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(isEmphasized ? palette.inkPrimary : palette.inkSecondary)
                if day.isPartial {
                    Text("today")
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.inkTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(day.totalLabel)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkPrimary)
                .frame(width: 54, alignment: .trailing)

            ForEach(TokenUsageProvider.allCases) { provider in
                HStack(spacing: 4) {
                    Text(provider.code)
                        .foregroundStyle(palette.color(for: provider))
                    Text(day.tokenLabel(for: provider))
                        .foregroundStyle(palette.inkSecondary)
                }
                .font(.system(size: 10, design: .monospaced).monospacedDigit())
                .frame(width: 56, alignment: .trailing)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(day.accessibilitySummary)
    }
}

private extension DeskPalette {
    func color(for provider: TokenUsageProvider) -> Color {
        switch provider {
        case .claude: return accent
        case .codex: return working
        case .antigravity: return voiceActive
        }
    }
}
