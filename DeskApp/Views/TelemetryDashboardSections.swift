import DeskCore
import SwiftUI

// MARK: - Wrapping Pill Flow Layout (for Top Health Strip)

struct WrappingPillLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let childProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(childProposal)
            if currentX > 0 && currentX + size.width > maxWidth + 0.5 {
                maxRowWidth = max(maxRowWidth, currentX - horizontalSpacing)
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        maxRowWidth = max(maxRowWidth, max(0, currentX - horizontalSpacing))
        return CGSize(width: proposal.width ?? maxRowWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let clampedWidth = min(size.width, bounds.width)
            if currentX > bounds.minX && currentX + clampedWidth > bounds.maxX + 0.5 {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: clampedWidth, height: size.height)
            )
            currentX += clampedWidth + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Section 3: Quotas & Burn (Compact Bottom Section + Collapsed-by-Default Details)

struct IOSFleetQuotasSection: View {
    let telemetry: FleetTelemetry
    @Binding var showDetails: Bool
    @Binding var tokenWindowDays: Int
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let cards = FleetDashboardFormatter.providerReviewCards(from: telemetry)
        let unmatchedQuotas = FleetDashboardFormatter.unmatchedPersonalQuotas(from: telemetry)
        let poolError = telemetry.licensePool?.error?.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("QUOTAS & BURN")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(palette.inkTertiary)
                    .padding(.horizontal, 2)
                Spacer()
            }

            if let poolError, !poolError.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.waiting)
                    Text(poolError)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.waiting)
                        .lineLimit(2)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.waiting.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.waiting.opacity(0.30), lineWidth: 1)
                )
            }

            if cards.isEmpty {
                Text("Waiting for quota telemetry...")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkTertiary)
                    .padding(.horizontal, 4)
            } else {
                VStack(spacing: 7) {
                    ForEach(cards) { card in
                        IOSProviderReviewCardView(card: card)
                    }
                }
            }

            // Collapsed-by-default "Show Details" disclosure for pool accounts & daily token bar chart
            Button {
                DeskHaptics.light()
                withAnimation(.easeOut(duration: 0.18)) {
                    showDetails.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(palette.inkTertiary)
                        .rotationEffect(.degrees(showDetails ? 90 : 0))
                        .frame(width: 12)
                    Text(showDetails ? "Hide Details" : "Show Details")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                    Spacer()
                    Text("Pool seats & daily tokens")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.inkTertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(palette.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
            }
            .buttonStyle(ScalePressButtonStyle())
            .accessibilityLabel(showDetails ? "Hide quota pool accounts and token chart" : "Show quota pool accounts and token chart")

            if showDetails {
                VStack(alignment: .leading, spacing: 10) {
                    // Per-account pool rows by provider
                    let providersWithAccounts = cards.filter { $0.summary.hasExpandableAccounts }
                    if !providersWithAccounts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(providersWithAccounts) { card in
                                IOSProviderPoolAccountsGroup(summary: card.summary)
                            }
                        }
                    }

                    if !unmatchedQuotas.isEmpty {
                        ForEach(Array(unmatchedQuotas.enumerated()), id: \.offset) { _, quota in
                            let burnWindow = telemetry.quotaBurn?.windows.first(where: { $0.account == quota.account })
                            QuotaCard(quota: quota, burnWindow: burnWindow)
                        }
                    }

                    // Daily token bar chart (7D / 30D toggle)
                    IOSTokenSummaryCard(
                        telemetry: telemetry,
                        windowDays: $tokenWindowDays
                    )
                }
                .transition(.opacity)
            }
        }
    }
}

// MARK: - Concise Provider Card (Antigravity / Claude / Codex)

private struct IOSProviderReviewCardView: View {
    let card: FleetProviderReviewCard
    @Environment(\.deskPalette) private var palette

    private var accentColor: Color {
        switch card.summary.kind {
        case .antigravity: return palette.voiceActive
        case .claude: return palette.accent
        case .codex: return palette.working
        case nil: return palette.inkSecondary
        }
    }

    private var statusColor: Color {
        palette.color(for: card.statusTone)
    }

    var body: some View {
        let isAlert = card.statusTone == .warn || card.statusTone == .error

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle()
                    .fill(accentColor)
                    .frame(width: 7, height: 7)

                Text(card.summary.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(card.statusHeadline)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(statusColor)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(statusColor.opacity(0.14), in: Capsule())
            }

            if let issue = card.poolIssueNote, !issue.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(card.has409OrExhaustedIssue || card.statusTone == .error ? palette.blocked : palette.waiting)
                    Text(issue)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(card.has409OrExhaustedIssue || card.statusTone == .error ? palette.blocked : palette.waiting)
                        .lineLimit(2)
                }
            }

            // 5h & Weekly burn meters + 7d / 30d token totals
            HStack(spacing: 10) {
                if let fiveH = card.fiveHourPct {
                    burnMiniStat(label: "5h", pct: fiveH)
                }
                if let wk = card.weeklyPct {
                    burnMiniStat(label: "Wk", pct: wk)
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    tokenPair(window: "7d", count: card.tokens7d)
                    Text("·")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.inkTertiary)
                    tokenPair(window: "30d", count: card.tokens30d)
                }
            }
        }
        .padding(10)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isAlert ? statusColor.opacity(0.36) : palette.hairline,
                    lineWidth: 1
                )
        )
    }

    private func burnMiniStat(label: String, pct: Double) -> some View {
        let clamped = min(100, max(0, pct))
        let color: Color = clamped >= 85 ? palette.blocked : (clamped >= 60 ? palette.accent : palette.working)
        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.inkTertiary)
            ZStack(alignment: .leading) {
                Capsule().fill(palette.surfaceMuted)
                Capsule()
                    .fill(color)
                    .frame(width: max(clamped > 0 ? 3 : 0, 22 * (clamped / 100.0)))
            }
            .frame(width: 22, height: 4)
            Text("\(Int(clamped.rounded()))%")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(clamped >= 85 ? palette.blocked : palette.inkPrimary)
        }
    }

    private func tokenPair(window: String, count: Double) -> some View {
        HStack(spacing: 2.5) {
            Text(window)
                .font(.system(size: 9.5))
                .foregroundStyle(palette.inkTertiary)
            Text(FleetDashboardFormatter.formatCompactTokens(count))
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkSecondary)
        }
    }
}

// MARK: - Expanded Details: Per-Account Pool Rows

private struct IOSProviderPoolAccountsGroup: View {
    let summary: ConsolidatedLicenseProviderSummary
    @Environment(\.deskPalette) private var palette
    @State private var showExpired = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(summary.displayName.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                Text("\(summary.readyCount)/\(summary.totalCount) ready")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)
            }
            .padding(.horizontal, 2)

            ForEach(Array(summary.activeAccounts.enumerated()), id: \.offset) { _, account in
                IOSCompactPoolAccountRow(account: account)
            }

            if !summary.expiredAccounts.isEmpty {
                Button {
                    DeskHaptics.light()
                    withAnimation(.easeOut(duration: 0.15)) {
                        showExpired.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(palette.inkTertiary)
                            .rotationEffect(.degrees(showExpired ? 90 : 0))
                        Text(showExpired ? "Hide \(summary.expiredCount) expired" : "Show \(summary.expiredCount) expired")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.inkTertiary)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showExpired {
                    ForEach(Array(summary.expiredAccounts.enumerated()), id: \.offset) { _, account in
                        IOSCompactPoolAccountRow(account: account)
                            .opacity(0.70)
                    }
                }
            }
        }
        .padding(10)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }
}

private struct IOSCompactPoolAccountRow: View {
    let account: LicensePoolAccountTelemetry
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let badge = FleetDashboardFormatter.accountBadge(for: account)
        let badgeColor = color(for: badge.tone)

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(badgeColor)
                    .frame(width: 5.5, height: 5.5)

                Text(account.label)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)

                if let plan = account.planLabel, !plan.isEmpty {
                    Text(plan)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(palette.surfaceElevated, in: Capsule())
                        .lineLimit(1)
                }

                if let banked = account.bankedResetCount, banked > 0 {
                    Text("+\(banked)r")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.working)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(palette.working.opacity(0.13), in: Capsule())
                }

                Spacer(minLength: 4)

                Text(badge.label)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(badgeColor.opacity(0.14), in: Capsule())
            }

            HStack(spacing: 8) {
                if let pct = account.fiveHourPct {
                    compactMetric("5h", pct: pct, resetAt: account.fiveHourResetsAt)
                }
                if let pct = account.weeklyPct {
                    compactMetric("Wk", pct: pct, resetAt: account.weeklyResetsAt)
                }
                if let pct = account.modelPct, pct > 0 || (account.fiveHourPct == nil && account.weeklyPct == nil) {
                    compactMetric("Mod", pct: pct, resetAt: account.modelResetsAt)
                }
                Spacer(minLength: 0)
            }

            if !account.cappedModels.isEmpty {
                Text("Capped: \(account.cappedModels.joined(separator: ", "))")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.blocked)
                    .lineLimit(1)
            }
            if !account.ready, let reason = account.reason, !reason.isEmpty, reason.lowercased() != "ready" {
                Text(reason.replacingOccurrences(of: "_", with: " "))
                    .font(.system(size: 9.5))
                    .foregroundStyle(badge.tone == .expired ? palette.blocked : palette.waiting)
                    .lineLimit(1)
            } else if badge.tone == .expired {
                Text("Subscription expired")
                    .font(.system(size: 9.5))
                    .foregroundStyle(palette.blocked)
                    .lineLimit(1)
            } else if badge.tone == .expiring,
                      let exp = account.subscriptionExpiresAt,
                      let countdown = FleetDashboardFormatter.formatResetCountdown(isoString: exp) {
                Text("Expires \(countdown)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.waiting)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    badge.tone == .capped || badge.tone == .expired ? palette.blocked.opacity(0.28) : palette.hairline,
                    lineWidth: 1
                )
        )
    }

    private func compactMetric(_ title: String, pct: Double, resetAt: String?) -> some View {
        let clamped = min(100, max(0, pct))
        let fillColor = clamped >= 85 ? palette.blocked : (clamped >= 60 ? palette.accent : palette.working)
        return HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(palette.inkTertiary)
            ZStack(alignment: .leading) {
                Capsule().fill(palette.surfaceMuted)
                Capsule()
                    .fill(fillColor)
                    .frame(width: max(clamped > 0 ? 3 : 0, 26 * (clamped / 100.0)))
            }
            .frame(width: 26, height: 4)
            Text("\(Int(clamped.rounded()))%")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(clamped >= 85 ? palette.blocked : palette.inkPrimary)
            if let countdown = FleetDashboardFormatter.formatResetCountdown(isoString: resetAt) {
                Text(countdown)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
            }
        }
    }

    private func color(for tone: LicenseAccountBadgeTone) -> Color {
        switch tone {
        case .ready: return palette.working
        case .capped, .expired, .unavailable: return palette.blocked
        case .expiring, .stale: return palette.waiting
        }
    }
}

// MARK: - Expanded Details: 7D / 30D Daily Token Bar Chart

struct IOSTokenSummaryCard: View {
    let telemetry: FleetTelemetry
    @Binding var windowDays: Int
    @Environment(\.deskPalette) private var palette
    @State private var selectedDayId: String?

    var body: some View {
        let metrics = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: windowDays)
        let selectedDay = metrics.days.first(where: { $0.day == selectedDayId })

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("DAILY TOKENS (\(metrics.windowDays)D)")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(palette.inkTertiary)

                Spacer()

                HStack(spacing: 2) {
                    windowButton(days: 7, label: "7D")
                    windowButton(days: 30, label: "30D")
                }
                .padding(2)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
            }

            HStack(alignment: .firstTextBaseline) {
                Text(FleetDashboardFormatter.formatCompactTokens(metrics.totalTokens))
                    .font(.system(size: 19, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkPrimary)
                Text("tokens")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                Text("\(metrics.activeDays)/\(metrics.windowDays)d active")
                    .font(.system(size: 10, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)
            }

            HStack(spacing: 6) {
                providerLegend("Claude", tokens: metrics.claudeTokens, color: palette.accent)
                providerLegend("Codex", tokens: metrics.codexTokens, color: palette.working)
                providerLegend("Agy", tokens: metrics.agyTokens, color: palette.voiceActive)
            }

            if !metrics.days.isEmpty {
                IOSTokenBarChart(days: metrics.days, selectedDayId: $selectedDayId)

                if let day = selectedDay {
                    HStack(spacing: 6) {
                        Text(FleetDashboardFormatter.formatShortDayLabel(day.day))
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.inkPrimary)
                        Text(FleetDashboardFormatter.formatCompactTokens(day.totalTokens ?? 0))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkSecondary)
                        Spacer()
                        Text("C \(FleetDashboardFormatter.formatCompactTokens(day.claudeTokens ?? 0))")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(palette.accent)
                        Text("X \(FleetDashboardFormatter.formatCompactTokens(day.codexTokens ?? 0))")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(palette.working)
                        Text("G \(FleetDashboardFormatter.formatCompactTokens(day.agyTokens ?? 0))")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(palette.voiceActive)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            } else {
                Text(metrics.reason ?? "No daily token ledger entries yet.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .padding(10)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private func windowButton(days: Int, label: String) -> some View {
        let isSelected = windowDays == days
        return Button {
            DeskHaptics.light()
            withAnimation(.easeOut(duration: 0.15)) {
                windowDays = days
                selectedDayId = nil
            }
        } label: {
            Text(label)
                .font(.system(size: 10, weight: isSelected ? .bold : .medium, design: .monospaced))
                .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkTertiary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    isSelected ? palette.surfaceElevated : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    private func providerLegend(_ name: String, tokens: Double, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text(name)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(palette.inkTertiary)
            Text(FleetDashboardFormatter.formatCompactTokens(tokens))
                .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkPrimary)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }
}

private struct IOSTokenBarChart: View {
    let days: [TokenDayTelemetry]
    @Binding var selectedDayId: String?
    @Environment(\.deskPalette) private var palette

    private var maxDayTokens: Double {
        let peak = days.map { day in
            max(
                day.totalTokens ?? 0,
                (day.claudeTokens ?? 0) + (day.codexTokens ?? 0) + (day.agyTokens ?? 0)
            )
        }.max() ?? 0
        return max(peak, 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                let barHeight = max(18, geo.size.height)
                HStack(alignment: .bottom, spacing: days.count > 14 ? 2.5 : 7) {
                    ForEach(days) { day in
                        let c = max(0, day.claudeTokens ?? 0)
                        let cx = max(0, day.codexTokens ?? 0)
                        let g = max(0, day.agyTokens ?? 0)
                        let stackSum = c + cx + g
                        let total = max(day.totalTokens ?? 0, stackSum)
                        let totalHeight = total > 0 ? max(3, barHeight * (total / maxDayTokens)) : 2
                        let isSelected = selectedDayId == day.day

                        Button {
                            DeskHaptics.light()
                            selectedDayId = isSelected ? nil : day.day
                        } label: {
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                if total > 0 {
                                    VStack(spacing: 0) {
                                        if stackSum > 0 {
                                            let gH = totalHeight * (g / stackSum)
                                            let cxH = totalHeight * (cx / stackSum)
                                            let cH = totalHeight * (c / stackSum)
                                            if gH > 0 { Rectangle().fill(palette.voiceActive).frame(height: gH) }
                                            if cxH > 0 { Rectangle().fill(palette.working).frame(height: cxH) }
                                            if cH > 0 { Rectangle().fill(palette.accent).frame(height: cH) }
                                        } else {
                                            Rectangle().fill(palette.accent).frame(height: totalHeight)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: days.count > 14 ? 2 : 4, style: .continuous))
                                    .opacity(day.partial ? 0.65 : (selectedDayId == nil || isSelected ? 1.0 : 0.45))
                                } else {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(palette.surfaceMuted)
                                        .frame(height: 2)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 64)

            if let first = days.first, let last = days.last {
                HStack {
                    Text(FleetDashboardFormatter.formatShortDayLabel(first.day))
                    Spacer()
                    Text(FleetDashboardFormatter.formatShortDayLabel(last.day))
                }
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
            }
        }
    }
}

// MARK: - Fallback Personal Quota Card (Shown Inside Details When Unmatched)

struct QuotaCard: View {
    let quota: QuotaAccountTelemetry
    let burnWindow: QuotaBurnWindow?
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(quota.label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Text(quota.state.rawValue.uppercased())
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(quota.stale ? palette.waiting : palette.inkTertiary)
            }
            if let s = quota.sessionPct {
                quotaBar(title: "5h Window", pct: s, resetAt: quota.sessionResetAt)
            }
            if let burnWindow, let runOut = QuotaBurnFormatter.runOutDisplay(for: burnWindow) {
                HStack(spacing: 5) {
                    Image(systemName: runOut.isWarning ? "flame.fill" : "checkmark.circle.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(runOut.isWarning ? palette.accent : palette.working)
                    Text(runOut.text)
                        .font(.system(size: 10.5, weight: runOut.isWarning ? .semibold : .medium))
                        .foregroundStyle(runOut.isWarning ? palette.accent : palette.inkSecondary)
                        .lineLimit(2)
                }
                .padding(.top, 1)
            }
            if let w = quota.weekPct {
                quotaBar(title: "Weekly", pct: w, resetAt: quota.weekResetAt)
            }
        }
        .padding(10)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private func quotaBar(title: String, pct: Double, resetAt: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkSecondary)
                if let countdown = FleetDashboardFormatter.formatResetCountdown(isoString: resetAt) {
                    Text(countdown)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                }
                Spacer()
                Text("\(Int(pct))%")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(pct >= 80 ? palette.blocked : palette.inkPrimary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.surfaceMuted)
                    Capsule()
                        .fill(pct >= 80 ? palette.blocked : (pct >= 60 ? palette.accent : palette.working))
                        .frame(width: geo.size.width * min(1, max(0, pct / 100.0)))
                }
            }
            .frame(height: 5)
        }
    }
}
