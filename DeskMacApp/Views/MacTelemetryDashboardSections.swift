import DeskCore
import SwiftUI

// MARK: - Section 1 Health Popovers (Minis, Live Voice, Server, GCP Spot)

struct MacMinisHealthPopover: View {
    let machines: [MachineTelemetry]
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Mac Minis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                let online = machines.filter(\.reachable).count
                Text("\(online)/\(machines.count) online")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(online == machines.count && online > 0 ? palette.working : palette.waiting)
            }

            if machines.isEmpty {
                Text("Waiting for fleet telemetry...")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(machines) { machine in
                        machineRow(machine)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 420)
        .background(palette.surface)
    }

    private func machineRow(_ machine: MachineTelemetry) -> some View {
        let statusColor = machine.reachable ? palette.color(for: machine.health) : palette.blocked
        let ramText = machine.memFreeGb.map { String(format: "%.1f GB", $0) } ?? "--"
        let diskText: String = {
            guard let d = machine.diskFreeGb else { return "--" }
            return String(format: "%.0f GB", d)
        }()
        let loadCpuText: String = {
            let load = machine.load1m.map { String(format: "%.1f", $0) } ?? "--"
            if let cpus = machine.cpus, cpus > 0 { return "\(load) / \(cpus)c" }
            return load
        }()
        let workCountText: String = {
            var parts: [String] = []
            if let jobs = machine.jobs { parts.append("\(jobs) job\(jobs == 1 ? "" : "s")") }
            if let suites = machine.suites, suites > 0 { parts.append("\(suites) suite\(suites == 1 ? "" : "s")") }
            if let c = machine.containers, c > 0 { parts.append("\(c) ctr") }
            return parts.isEmpty ? "Idle" : parts.joined(separator: " · ")
        }()

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(machine.label)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                if machine.isLocal {
                    Text("CONTROLLER")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                }
                Spacer()
                Text(machine.reachable ? machine.health.rawValue.uppercased() : "OFFLINE")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(statusColor)
            }

            HStack(spacing: 12) {
                miniStat("Load / CPU", value: loadCpuText)
                miniStat("RAM Free", value: ramText)
                miniStat("Disk Free", value: diskText)
                miniStat("Work", value: workCountText)
            }

            if !machine.runningWork.isEmpty {
                Text(machine.runningWork.joined(separator: " · "))
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(2)
            }

            if let err = machine.error, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.blocked)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private func miniStat(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1.5) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(palette.inkTertiary)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacVoiceHealthPopover: View {
    let strip: FleetHealthStripSummary
    let audioRoute: MacAudioRoute?
    let voiceStatus: VoiceEngineStatus
    let activeVoiceSessions: Int?
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Circle()
                    .fill(palette.color(for: strip.voiceTone))
                    .frame(width: 7.5, height: 7.5)
                Text(strip.voiceTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                if let active = activeVoiceSessions, active > 0 {
                    Text("\(active) live")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.voiceActive)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.voiceActive.opacity(0.14), in: Capsule())
                }
            }

            Text(strip.voiceDetail)
                .font(.system(size: 12))
                .foregroundStyle(palette.inkSecondary)

            VStack(alignment: .leading, spacing: 5) {
                popoverKV("Engine", voiceStatus.label)
                if let route = audioRoute {
                    popoverKV("Input", route.input ?? "Unknown")
                    popoverKV("Output", route.output ?? "Unknown")
                    popoverKV("BlackHole", route.blackholeActive ? "Active" : "Inactive")
                }
            }
            .padding(9)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        }
        .padding(14)
        .frame(width: 300)
        .background(palette.surface)
    }

    private func popoverKV(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(palette.inkTertiary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
        }
    }
}

struct MacServerHealthPopover: View {
    let snapshot: DeskSnapshot
    let telemetry: FleetTelemetry
    let strip: FleetHealthStripSummary
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let stats = telemetry.techStats
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Circle()
                    .fill(palette.color(for: strip.serverTone))
                    .frame(width: 7.5, height: 7.5)
                Text("Desk v2 Server")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Text(strip.herdrOnline ? "Herdr Online" : "Herdr Offline")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(strip.herdrOnline ? palette.working : palette.blocked)
            }

            VStack(alignment: .leading, spacing: 5) {
                popoverKV("Git SHA", strip.serverShortSha)
                popoverKV("Uptime", strip.serverUptime)
                if let stats {
                    popoverKV("Memory RSS", FleetDashboardFormatter.formatMemoryMb(stats.serverRssMb))
                    popoverKV("Snapshot", FleetDashboardFormatter.formatLatencyMs(stats.snapshotRefreshMs))
                    popoverKV("WS Clients", "\(stats.localWsClients) local / \(stats.remoteWsClients) rem")
                    popoverKV("Paired Devices", "\(stats.pairedDeviceCount)")
                    if let node = stats.nodeVersion, !node.isEmpty {
                        popoverKV("Node", node)
                    }
                } else {
                    popoverKV("Port", "\(snapshot.port)")
                }
            }
            .padding(9)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        }
        .padding(14)
        .frame(width: 280)
        .background(palette.surface)
    }

    private func popoverKV(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(palette.inkTertiary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
        }
    }
}

struct MacGcpHealthPopover: View {
    let burst: GcpBurstTelemetry
    let strip: FleetHealthStripSummary
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let pct = burst.capUsd > 0 ? min(100, max(0, (burst.mtdUsd / burst.capUsd) * 100)) : 0
        let barColor = pct >= 95 ? palette.blocked : (pct >= 80 ? palette.waiting : palette.working)

        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Circle()
                    .fill(palette.color(for: strip.gcpTone))
                    .frame(width: 7.5, height: 7.5)
                Text("GCP Spot Burst")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Text(String(format: "$%.2f/hr", burst.hourlyUsd))
                    .font(.system(size: 11, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(burst.running > 0 ? palette.accent : palette.inkSecondary)
            }

            Text(strip.gcpDetail)
                .font(.system(size: 12))
                .foregroundStyle(palette.inkSecondary)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Running: \(burst.running) · Stopped: \(burst.stopped)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkPrimary)
                    Spacer()
                    if burst.capUsd > 0 {
                        Text(String(format: "%.0f%% of cap", pct))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(barColor)
                    }
                }

                if burst.capUsd > 0 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(palette.surfaceMuted)
                            Capsule()
                                .fill(barColor)
                                .frame(width: max(pct > 0 ? 4 : 0, geo.size.width * (pct / 100.0)))
                        }
                    }
                    .frame(height: 5.5)

                    Text(String(format: "$%.2f MTD / $%.0f monthly cap", burst.mtdUsd, burst.capUsd))
                        .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkTertiary)
                }

                if let err = burst.error, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.blocked)
                        .lineLimit(3)
                }
            }
            .padding(9)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        }
        .padding(14)
        .frame(width: 290)
        .background(palette.surface)
    }
}

// MARK: - Section 2: Space Review Row

struct MacFleetSpaceReviewRowView: View {
    let row: FleetSpaceReviewRow
    let isRollingOver: Bool
    let onOpen: () -> Void
    let onRollOver: () -> Void

    @Environment(\.deskPalette) private var palette
    @State private var isHovering = false

    private var dotColor: Color {
        switch row.group {
        case .needsYou:
            return row.waitingPermissionCount > 0 || row.space.isBlocked ? palette.blocked : palette.waiting
        case .working:
            return palette.working
        case .idleStale:
            return palette.inkTertiary
        }
    }

    private var ctxColor: Color {
        switch row.contextSeverity {
        case .normal: return palette.inkSecondary
        case .warning: return palette.waiting
        case .critical: return palette.blocked
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            // Left: Status dot + Space label + metadata + 1-line latest update
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7.5, height: 7.5)

                    Text(row.space.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)

                    if row.space.local || row.space.isPrivateLocal {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.inkTertiary)
                            .help("Local Space (Live Voice disabled)")
                    }

                    // Active agent / model pill
                    Text(row.agentModelLabel)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(palette.surfaceElevated, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                        .lineLimit(1)

                    // Context % pill
                    if let ctx = row.ctxPct {
                        Text("\(ctx)% ctx")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(ctxColor)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(
                                row.contextSeverity == .normal ? palette.surfaceElevated : ctxColor.opacity(0.14),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    row.contextSeverity == .normal ? palette.hairline : ctxColor.opacity(0.35),
                                    lineWidth: 1
                                )
                            )
                    }

                    // Actionable counts for Needs You rows
                    if row.waitingPermissionCount > 0 {
                        Text("\(row.waitingPermissionCount) blocked")
                            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(palette.blocked, in: Capsule())
                    }
                    if row.openDecisionCount > 0 {
                        Text("\(row.openDecisionCount) decision\(row.openDecisionCount == 1 ? "" : "s")")
                            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(palette.accent, in: Capsule())
                    }

                    Spacer(minLength: 4)

                    if let idleAge = row.idleAgeText {
                        Text(idleAge)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkTertiary)
                            .fixedSize()
                    }
                }

                Text(row.latestUpdate)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 14.5)
                    .help(row.latestUpdate)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right: Direct Roll Over (when eligible candidate) + Open buttons
            HStack(spacing: 6) {
                if row.showsRolloverButton {
                    Button(action: onRollOver) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Roll Over")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 5)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                    .disabled(isRollingOver)
                    .help(row.rolloverCandidate.map { "Roll over \(row.space.label): \($0.reason)" } ?? "Roll over \(row.space.label)")
                }

                Button(action: onOpen) {
                    Text("Open")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                        )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .help("Open \(row.space.label)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isHovering ? palette.surfaceElevated.opacity(0.45) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

// MARK: - Section 3: Provider Review Card & Collapsed Details Drawer

struct MacProviderReviewCardView: View {
    let card: FleetProviderReviewCard
    @Environment(\.deskPalette) private var palette

    private var providerAccent: Color {
        switch card.summary.kind {
        case .antigravity: return palette.voiceActive
        case .claude: return palette.accent
        case .codex: return palette.working
        case nil: return palette.inkSecondary
        }
    }

    var body: some View {
        let toneColor = palette.color(for: card.statusTone)
        let isAlert = card.statusTone == .warn || card.statusTone == .error

        VStack(alignment: .leading, spacing: 10) {
            // Provider name + pool health/availability pill
            HStack(spacing: 7) {
                Circle()
                    .fill(providerAccent)
                    .frame(width: 8, height: 8)

                Text(card.summary.displayName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(card.statusHeadline)
                    .font(.system(size: 10, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(toneColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(toneColor.opacity(0.14), in: Capsule())
            }

            if let issue = card.poolIssueNote, !issue.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: card.has409OrExhaustedIssue ? "exclamationmark.triangle.fill" : "info.circle")
                        .font(.system(size: 10, weight: .semibold))
                    Text(issue)
                        .font(.system(size: 11, weight: isAlert ? .semibold : .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(isAlert ? toneColor : palette.inkSecondary)
            }

            // 5h & Weekly burn bars
            VStack(alignment: .leading, spacing: 7) {
                burnBarRow(label: "5h Burn", pct: card.fiveHourPct)
                burnBarRow(label: "Weekly", pct: card.weeklyPct)
            }

            Spacer(minLength: 0)

            Rectangle().fill(palette.hairline).frame(height: 1)

            // 7d & 30d token totals
            HStack(spacing: 12) {
                tokenStat(label: "7d", value: FleetDashboardFormatter.formatCompactTokens(card.tokens7d))
                Spacer()
                tokenStat(label: "30d", value: FleetDashboardFormatter.formatCompactTokens(card.tokens30d))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    card.statusTone == .error
                        ? palette.blocked.opacity(0.42)
                        : (card.statusTone == .warn ? palette.waiting.opacity(0.35) : palette.hairline),
                    lineWidth: 1
                )
        )
    }

    private func burnBarRow(label: String, pct: Double?) -> some View {
        let clamped = pct.map { min(100, max(0, $0)) }
        let barColor: Color = {
            guard let clamped else { return palette.surfaceMuted }
            if clamped >= 85 { return palette.blocked }
            if clamped >= 65 { return palette.accent }
            return palette.working
        }()

        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkSecondary)
                Spacer()
                Text(clamped.map { "\(Int($0.rounded()))%" } ?? "--")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(clamped.map { $0 >= 85 ? palette.blocked : palette.inkPrimary } ?? palette.inkTertiary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.surfaceMuted)
                    if let clamped, clamped > 0 {
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(4, geo.size.width * (clamped / 100.0)))
                    }
                }
            }
            .frame(height: 5)
        }
    }

    private func tokenStat(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkPrimary)
        }
    }
}

/// Collapsed-by-default Details drawer revealing per-account pool rows and compact daily token bar chart.
struct MacQuotaDetailsDrawer: View {
    let telemetry: FleetTelemetry
    let cards: [FleetProviderReviewCard]
    @Binding var tokenWindowDays: Int
    @Environment(\.deskPalette) private var palette

    private let compactAccountColumns = [
        GridItem(.adaptive(minimum: 230, maximum: 350), spacing: 9)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. Per-account pool rows grouped by provider
            let providersWithAccounts = cards.filter { $0.summary.hasExpandableAccounts }
            if !providersWithAccounts.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(providersWithAccounts) { card in
                        providerPoolAccountsBlock(card.summary)
                    }
                }
            }

            // 2. Compact Daily Token Bar Chart (7d / 30d toggle)
            MacCompactDailyTokenChartCard(
                telemetry: telemetry,
                windowDays: $tokenWindowDays
            )
        }
    }

    private func providerPoolAccountsBlock(_ summary: ConsolidatedLicenseProviderSummary) -> some View {
        let dotColor: Color = {
            switch summary.kind {
            case .antigravity: return palette.voiceActive
            case .claude: return palette.accent
            case .codex: return palette.working
            case nil: return palette.inkSecondary
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text("\(summary.displayName) Pool Accounts")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text("\(summary.activeAccounts.count) active")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(palette.surfaceElevated, in: Capsule())
                if summary.expiredCount > 0 {
                    Text("\(summary.expiredCount) expired")
                        .font(.system(size: 10, weight: .medium, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkTertiary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(palette.surfaceElevated, in: Capsule())
                }
                Spacer()
            }

            if !summary.activeAccounts.isEmpty {
                LazyVGrid(columns: compactAccountColumns, alignment: .leading, spacing: 9) {
                    ForEach(Array(summary.activeAccounts.enumerated()), id: \.offset) { _, account in
                        MacCompactPoolAccountCard(account: account)
                    }
                }
            }

            if !summary.expiredAccounts.isEmpty {
                LazyVGrid(columns: compactAccountColumns, alignment: .leading, spacing: 9) {
                    ForEach(Array(summary.expiredAccounts.enumerated()), id: \.offset) { _, account in
                        MacCompactPoolAccountCard(account: account)
                            .opacity(0.65)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }
}

private struct MacCompactPoolAccountCard: View {
    let account: LicensePoolAccountTelemetry
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let badge = FleetDashboardFormatter.accountBadge(for: account)
        let badgeColor = color(for: badge.tone)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(badgeColor)
                    .frame(width: 6, height: 6)

                Text(account.label)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)

                if let plan = account.planLabel, !plan.isEmpty {
                    Text(plan)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(palette.surface, in: Capsule())
                }

                Spacer(minLength: 4)

                Text(badge.label)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(badgeColor.opacity(0.14), in: Capsule())
            }

            if let pct = account.fiveHourPct {
                compactBar(title: "5h", pct: pct, resetAt: account.fiveHourResetsAt)
            }
            if let pct = account.weeklyPct {
                compactBar(title: "Wk", pct: pct, resetAt: account.weeklyResetsAt)
            }
            if let pct = account.modelPct, pct > 0 || (account.fiveHourPct == nil && account.weeklyPct == nil) {
                compactBar(title: "Mod", pct: pct, resetAt: account.modelResetsAt)
            }

            if !account.cappedModels.isEmpty {
                Text("Capped: \(account.cappedModels.joined(separator: ", "))")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.blocked)
                    .lineLimit(1)
            }
            if !account.ready, let reason = account.reason, !reason.isEmpty, reason.lowercased() != "ready" {
                Text(reason.replacingOccurrences(of: "_", with: " "))
                    .font(.system(size: 10))
                    .foregroundStyle(badge.tone == .expired ? palette.blocked : palette.waiting)
                    .lineLimit(1)
            } else if badge.tone == .expired {
                Text("Subscription expired")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.blocked)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    badge.tone == .capped || badge.tone == .expired ? palette.blocked.opacity(0.28) : palette.hairline,
                    lineWidth: 1
                )
        )
    }

    private func compactBar(title: String, pct: Double, resetAt: String?) -> some View {
        let clamped = min(100, max(0, pct))
        let fillColor = clamped >= 85 ? palette.blocked : (clamped >= 60 ? palette.accent : palette.working)
        return HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.inkTertiary)
                .frame(width: 24, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.surfaceMuted)
                    Capsule()
                        .fill(fillColor)
                        .frame(width: max(clamped > 0 ? 3 : 0, geo.size.width * (clamped / 100.0)))
                }
            }
            .frame(height: 4.5)

            Text("\(Int(clamped.rounded()))%")
                .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(clamped >= 85 ? palette.blocked : palette.inkPrimary)
                .frame(minWidth: 28, alignment: .trailing)

            if let countdown = FleetDashboardFormatter.formatResetCountdown(isoString: resetAt) {
                Text(countdown)
                    .font(.system(size: 9.5, design: .monospaced))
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

// MARK: - Compact Daily Token Bar Chart (Inside Details Drawer)

private struct MacCompactDailyTokenChartCard: View {
    let telemetry: FleetTelemetry
    @Binding var windowDays: Int
    @Environment(\.deskPalette) private var palette
    @State private var selectedDayId: String?

    var body: some View {
        let metrics = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: windowDays)
        let selectedDay = metrics.days.first(where: { $0.day == selectedDayId })

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Daily Token Usage (\(metrics.windowDays)d)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                Text(FleetDashboardFormatter.formatCompactTokens(metrics.totalTokens))
                    .font(.system(size: 12, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)

                Text("· \(metrics.activeDays) active days")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkTertiary)

                Spacer()

                HStack(spacing: 10) {
                    legendDot("Antigravity", color: palette.voiceActive)
                    legendDot("Claude", color: palette.accent)
                    legendDot("Codex", color: palette.working)
                }

                if telemetry.tokenSummary30d != nil {
                    HStack(spacing: 2) {
                        windowToggleButton(days: 7, label: "7D")
                        windowToggleButton(days: 30, label: "30D")
                    }
                    .padding(2)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
                }
            }

            if !metrics.days.isEmpty {
                MacCompactTokenBarChart(days: metrics.days, selectedDayId: $selectedDayId)

                if let day = selectedDay {
                    HStack(spacing: 12) {
                        Text(FleetDashboardFormatter.formatShortDayLabel(day.day))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.inkPrimary)
                        Text("Total \(FleetDashboardFormatter.formatCompactTokens(day.totalTokens ?? 0))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkSecondary)
                        Text("Agy \(FleetDashboardFormatter.formatCompactTokens(day.agyTokens ?? 0))")
                            .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.voiceActive)
                        Text("Claude \(FleetDashboardFormatter.formatCompactTokens(day.claudeTokens ?? 0))")
                            .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.accent)
                        Text("Codex \(FleetDashboardFormatter.formatCompactTokens(day.codexTokens ?? 0))")
                            .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.working)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            } else {
                Text(metrics.reason ?? "No daily token ledger entries yet.")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private func legendDot(_ title: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.inkTertiary)
        }
    }

    private func windowToggleButton(days: Int, label: String) -> some View {
        let isSelected = windowDays == days
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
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
                    isSelected ? palette.surface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct MacCompactTokenBarChart: View {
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
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let barHeight = max(20, geo.size.height)
                HStack(alignment: .bottom, spacing: days.count > 14 ? 4 : 9) {
                    ForEach(days) { day in
                        let c = max(0, day.claudeTokens ?? 0)
                        let cx = max(0, day.codexTokens ?? 0)
                        let g = max(0, day.agyTokens ?? 0)
                        let stackSum = c + cx + g
                        let total = max(day.totalTokens ?? 0, stackSum)
                        let totalHeight = total > 0 ? max(4, barHeight * (total / maxDayTokens)) : 2
                        let isSelected = selectedDayId == day.day

                        Button {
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
                                            if gH > 0 {
                                                Rectangle().fill(palette.voiceActive).frame(height: gH)
                                            }
                                            if cxH > 0 {
                                                Rectangle().fill(palette.working).frame(height: cxH)
                                            }
                                            if cH > 0 {
                                                Rectangle().fill(palette.accent).frame(height: cH)
                                            }
                                        } else {
                                            Rectangle().fill(palette.accent).frame(height: totalHeight)
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: days.count > 14 ? 3 : 4.5, style: .continuous))
                                    .opacity(day.partial ? 0.65 : (selectedDayId == nil || isSelected ? 1.0 : 0.45))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: days.count > 14 ? 3 : 4.5, style: .continuous)
                                            .strokeBorder(isSelected ? palette.inkPrimary : Color.clear, lineWidth: 1.2)
                                    )
                                } else {
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .fill(palette.surfaceMuted)
                                        .frame(height: 2)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("\(FleetDashboardFormatter.formatShortDayLabel(day.day)): \(FleetDashboardFormatter.formatCompactTokens(total)) tokens")
                    }
                }
            }
            .frame(height: 80)

            if let first = days.first, let last = days.last {
                HStack {
                    Text(FleetDashboardFormatter.formatShortDayLabel(first.day))
                    Spacer()
                    if days.count >= 5 {
                        Text(FleetDashboardFormatter.formatShortDayLabel(days[days.count / 2].day))
                        Spacer()
                    }
                    Text(FleetDashboardFormatter.formatShortDayLabel(last.day))
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
            }
        }
    }
}
