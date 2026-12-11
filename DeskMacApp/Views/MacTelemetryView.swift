import DeskCore
import SwiftUI

/// Consolidated 3-Section Fleet Summary (`Top Health Strip`, `Fleet & Session Review`, `Quotas & Burn`).
struct MacTelemetryView: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette

    @State private var showMinisPopover = false
    @State private var showVoicePopover = false
    @State private var showServerPopover = false
    @State private var showGcpPopover = false
    @State private var showQuotaDetails = false
    @State private var tokenWindowDays: Int = 7

    private var telemetry: FleetTelemetry { store.telemetrySnapshot }

    private var liveTelemetrySnapshot: DeskSnapshot {
        let base = store.snapshot
        return DeskSnapshot(
            schemaVersion: base.schemaVersion,
            generatedAt: store.lastSnapshotGeneratedAt > 0 ? store.lastSnapshotGeneratedAt : base.generatedAt,
            port: base.port,
            portKind: base.portKind,
            herdrOnline: base.herdrOnline,
            herdrError: base.herdrError,
            spaces: base.spaces,
            decisions: base.decisions,
            permissions: base.permissions,
            rolloverCandidates: base.rolloverCandidates,
            voice: base.voice,
            telemetry: telemetry,
            reviewQueue: base.reviewQueue,
            security: base.security
        )
    }

    private let providerColumns = [
        GridItem(.adaptive(minimum: 230, maximum: 460), spacing: 12)
    ]

    var body: some View {
        let liveSnapshot = liveTelemetrySnapshot
        let healthStrip = FleetDashboardFormatter.healthStrip(snapshot: liveSnapshot)
        let reviewGroups = FleetDashboardFormatter.reviewGroups(snapshot: store.snapshot)
        let providerCards = FleetDashboardFormatter.providerReviewCards(from: telemetry)

        VStack(spacing: 0) {
            headerBar(healthStrip: healthStrip, reviewGroups: reviewGroups)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // 1. Top Health Strip (4 compact status pills with on-demand popovers)
                    topHealthStripSection(healthStrip)

                    // 2. Fleet & Session Review (centerpiece)
                    fleetSessionReviewSection(reviewGroups)

                    // 3. Quotas & Burn (3 concise provider cards + collapsed Show Details drawer)
                    quotasAndBurnSection(providerCards)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(palette.canvas)
    }

    // MARK: - Top Header Bar

    private func headerBar(
        healthStrip: FleetHealthStripSummary,
        reviewGroups: [FleetSpaceReviewGroup]
    ) -> some View {
        let needsCount = reviewGroups.first(where: { $0.kind == .needsYou })?.rows.count ?? 0
        let workingCount = reviewGroups.first(where: { $0.kind == .working })?.rows.count ?? 0

        return HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(palette.color(for: healthStrip.overallTone))
                    .frame(width: 7.5, height: 7.5)
                Text("Fleet Summary")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
            }

            if needsCount > 0 {
                Text("\(needsCount) need you")
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(palette.blocked, in: Capsule())
            }

            if workingCount > 0 {
                Text("\(workingCount) working")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(palette.working)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(palette.working.opacity(0.14), in: Capsule())
            }

            Spacer()

            if telemetry.updatedAt > 0 {
                let updatedDate = Date(timeIntervalSince1970: telemetry.updatedAt > 10_000_000_000 ? telemetry.updatedAt / 1000.0 : telemetry.updatedAt)
                HStack(spacing: 4) {
                    Text("Updated")
                    Text(updatedDate, style: .relative)
                    Text("ago")
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
            }

            Button {
                Task { await store.refreshNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: 28, height: 28)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
            }
            .buttonStyle(MacScalePressButtonStyle())
            .help("Refresh Fleet Summary (⌘R)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    // MARK: - Section 1: Top Health Strip

    private func topHealthStripSection(_ strip: FleetHealthStripSummary) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Pill 1: Minis (clickable popover with per-machine CPU, RAM, load, disk, work)
                Button {
                    showMinisPopover.toggle()
                } label: {
                    healthPillLabel(
                        icon: "desktopcomputer",
                        title: strip.minisTitle,
                        tone: strip.minisTone,
                        isQuiet: false,
                        hasChevron: true
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .popover(isPresented: $showMinisPopover, arrowEdge: .bottom) {
                    MacMinisHealthPopover(machines: telemetry.machines)
                        .environment(\.deskPalette, palette)
                        .preferredColorScheme(palette.isDark ? .dark : .light)
                }
                .help("Click to inspect CPU, RAM, load, disk, and jobs on each Mac mini")

                // Pill 2: Live Voice Audio Route
                Button {
                    showVoicePopover.toggle()
                } label: {
                    healthPillLabel(
                        icon: "waveform",
                        title: strip.voiceTitle,
                        tone: strip.voiceTone,
                        isQuiet: strip.voiceTone == .neutral,
                        hasChevron: false
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .popover(isPresented: $showVoicePopover, arrowEdge: .bottom) {
                    MacVoiceHealthPopover(
                        strip: strip,
                        audioRoute: telemetry.audioRoute,
                        voiceStatus: store.snapshot.voice,
                        activeVoiceSessions: telemetry.techStats?.activeVoiceSessions
                    )
                    .environment(\.deskPalette, palette)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
                }
                .help(strip.voiceDetail)

                // Pill 3: Server + Herdr
                Button {
                    showServerPopover.toggle()
                } label: {
                    healthPillLabel(
                        icon: "server.rack",
                        title: strip.serverTitle,
                        tone: strip.serverTone,
                        isQuiet: false,
                        hasChevron: false
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .popover(isPresented: $showServerPopover, arrowEdge: .bottom) {
                    MacServerHealthPopover(
                        snapshot: store.snapshot,
                        telemetry: telemetry,
                        strip: strip
                    )
                    .environment(\.deskPalette, palette)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
                }
                .help("Click to inspect Desk v2 runtime stats")

                // Pill 4: GCP Spot (quiet muted when idle, highlighted amber/red when active or near cap)
                Button {
                    showGcpPopover.toggle()
                } label: {
                    healthPillLabel(
                        icon: "cloud",
                        title: strip.gcpTitle,
                        tone: strip.gcpTone,
                        isQuiet: strip.gcpIsQuiet,
                        hasChevron: false
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .popover(isPresented: $showGcpPopover, arrowEdge: .bottom) {
                    MacGcpHealthPopover(burst: telemetry.gcpBurst, strip: strip)
                        .environment(\.deskPalette, palette)
                        .preferredColorScheme(palette.isDark ? .dark : .light)
                }
                .help(strip.gcpDetail)
            }
            .padding(.vertical, 1)
        }
    }

    private func healthPillLabel(
        icon: String,
        title: String,
        tone: FleetHealthTone,
        isQuiet: Bool,
        hasChevron: Bool
    ) -> some View {
        let toneColor = palette.color(for: tone)
        let isAlert = tone == .warn || tone == .error

        return HStack(spacing: 6.5) {
            Circle()
                .fill(isQuiet ? palette.inkTertiary.opacity(0.6) : toneColor)
                .frame(width: 6.5, height: 6.5)

            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isAlert ? toneColor : (isQuiet ? palette.inkTertiary : palette.inkSecondary))

            Text(title)
                .font(.system(size: 11.5, weight: isAlert ? .semibold : .medium, design: .monospaced).monospacedDigit())
                .foregroundStyle(isAlert ? palette.inkPrimary : (isQuiet ? palette.inkTertiary : palette.inkPrimary))
                .lineLimit(1)

            if hasChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6.5)
        .background(
            isAlert ? toneColor.opacity(palette.isDark ? 0.16 : 0.11) : palette.surface,
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    isAlert ? toneColor.opacity(0.45) : (isQuiet ? palette.hairline : palette.hairlineStrong.opacity(0.75)),
                    lineWidth: 1
                )
        )
    }

    // MARK: - Section 2: Fleet & Session Review (Centerpiece)

    private func fleetSessionReviewSection(_ groups: [FleetSpaceReviewGroup]) -> some View {
        let totalSpaces = groups.reduce(0) { $0 + $1.rows.count }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                sectionHeader("FLEET & SESSION REVIEW")
                Text("\(totalSpaces) space\(totalSpaces == 1 ? "" : "s")")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
            }

            if groups.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 24))
                        .foregroundStyle(palette.inkTertiary)
                    Text(store.isConnected ? "No active Spaces" : "Connecting to Desk v2...")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(groups) { group in
                        reviewGroupCard(group)
                    }
                }
            }
        }
    }

    private func reviewGroupCard(_ group: FleetSpaceReviewGroup) -> some View {
        let groupAccent: Color = {
            switch group.kind {
            case .needsYou: return palette.blocked
            case .working: return palette.working
            case .idleStale: return palette.inkTertiary
            }
        }()

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Circle()
                    .fill(groupAccent)
                    .frame(width: 7, height: 7)

                Text(group.kind.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(group.kind == .needsYou ? palette.blocked : palette.inkPrimary)

                Text("\(group.rows.count)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(group.kind == .idleStale ? palette.inkTertiary : groupAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(groupAccent.opacity(0.14), in: Capsule())

                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                group.kind == .needsYou
                    ? palette.blocked.opacity(palette.isDark ? 0.08 : 0.05)
                    : palette.surfaceElevated.opacity(0.55)
            )

            Rectangle().fill(palette.hairline).frame(height: 1)

            VStack(spacing: 0) {
                ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                    MacFleetSpaceReviewRowView(
                        row: row,
                        isRollingOver: store.isRollingOver,
                        onOpen: {
                            router.selectSpace(row.space, store: store)
                        },
                        onRollOver: {
                            router.rolloverConfirmSpace = row.space
                        }
                    )

                    if index < group.rows.count - 1 {
                        Rectangle()
                            .fill(palette.hairline.opacity(0.75))
                            .frame(height: 1)
                            .padding(.leading, 14)
                    }
                }
            }
        }
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    group.kind == .needsYou ? palette.blocked.opacity(0.32) : palette.hairline,
                    lineWidth: 1
                )
        )
    }

    // MARK: - Section 3: Quotas & Burn (Compact Bottom Row + Collapsed Details)

    private func quotasAndBurnSection(_ cards: [FleetProviderReviewCard]) -> some View {
        let poolError = telemetry.licensePool?.error?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                sectionHeader("QUOTAS & BURN")

                if let pool = telemetry.licensePool, pool.totalAccountCount > 0 {
                    let allReady = pool.totalReadyCount == pool.totalAccountCount
                    let readyColor = allReady ? palette.working : (pool.totalReadyCount > 0 ? palette.accent : palette.blocked)
                    Text("\(pool.totalReadyCount)/\(pool.totalAccountCount) seats ready")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(readyColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(readyColor.opacity(0.14), in: Capsule())
                }

                Spacer()
            }

            if let poolError, !poolError.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.waiting)
                    Text(poolError)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.waiting.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.waiting.opacity(0.30), lineWidth: 1)
                )
            }

            if cards.isEmpty {
                Text("Waiting for provider quota telemetry...")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkTertiary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
            } else {
                LazyVGrid(columns: providerColumns, alignment: .leading, spacing: 12) {
                    ForEach(cards) { card in
                        MacProviderReviewCardView(card: card)
                    }
                }
            }

            // Single collapsed-by-default "Show Details" disclosure for per-account pools + daily token chart
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        showQuotaDetails.toggle()
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(palette.inkTertiary)
                            .rotationEffect(.degrees(showQuotaDetails ? 90 : 0))
                        Text(showQuotaDetails ? "Hide Details" : "Show Details")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("Per-account pools & daily token chart")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.inkTertiary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8.5)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showQuotaDetails {
                    MacQuotaDetailsDrawer(
                        telemetry: telemetry,
                        cards: cards,
                        tokenWindowDays: $tokenWindowDays
                    )
                    .transition(.opacity)
                }
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .bold))
            .tracking(1.0)
            .foregroundStyle(palette.inkTertiary)
    }
}
