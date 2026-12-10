import DeskCore
import SwiftUI

/// Redesigned 3-section Consolidated Fleet Summary embedded in the iOS navigation shelf:
/// 1. Top Health Strip (Minis disclosure pill, Live Voice, Server, GCP Spot)
/// 2. Fleet & Session Review (centerpiece: Needs You / Working / Idle with direct Open & Roll Over)
/// 3. Quotas & Burn (Antigravity / Claude / Codex cards + collapsed-by-default Details)
struct TelemetryContentView: View {
    @Bindable var store: DeskStore
    let onSelectSpace: (Space) -> Void
    let onRollover: (Space) -> Void

    @Environment(\.deskPalette) private var palette
    @State private var showMinisDisclosure = false
    @State private var showQuotaDetails = false
    @State private var tokenWindowDays: Int = 30

    private var telemetry: FleetTelemetry { store.telemetrySnapshot }

    var body: some View {
        let baseSnapshot = store.snapshot
        let liveSnapshot = DeskSnapshot(
            schemaVersion: baseSnapshot.schemaVersion,
            generatedAt: store.lastSnapshotGeneratedAt > 0 ? store.lastSnapshotGeneratedAt : baseSnapshot.generatedAt,
            port: baseSnapshot.port,
            portKind: baseSnapshot.portKind,
            herdrOnline: baseSnapshot.herdrOnline,
            herdrError: baseSnapshot.herdrError,
            spaces: baseSnapshot.spaces,
            decisions: baseSnapshot.decisions,
            permissions: baseSnapshot.permissions,
            rolloverCandidates: baseSnapshot.rolloverCandidates,
            voice: baseSnapshot.voice,
            telemetry: telemetry,
            reviewQueue: baseSnapshot.reviewQueue,
            security: baseSnapshot.security
        )
        let strip = FleetDashboardFormatter.healthStrip(snapshot: liveSnapshot)
        let groups = FleetDashboardFormatter.reviewGroups(snapshot: baseSnapshot)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 1. Top Health Strip
                healthStripSection(strip: strip)

                // 2. Fleet & Session Review (centerpiece)
                sessionReviewSection(groups: groups)

                // 3. Quotas & Burn (compact bottom section, Details collapsed by default)
                IOSFleetQuotasSection(
                    telemetry: telemetry,
                    showDetails: $showQuotaDetails,
                    tokenWindowDays: $tokenWindowDays
                )
            }
            .padding(12)
        }
        .refreshable {
            await store.refreshNow()
        }
    }

    // MARK: - Section 1: Top Health Strip

    private func healthStripSection(strip: FleetHealthStripSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                sectionEyebrow("HEALTH")
                Spacer()
                if strip.overallTone == .warn || strip.overallTone == .error {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(palette.color(for: strip.overallTone))
                            .frame(width: 5.5, height: 5.5)
                        Text(strip.overallTone == .error ? "Attention" : "Degraded")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.color(for: strip.overallTone))
                    }
                }
            }

            WrappingPillLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                // Interactive Minis pill -> toggles inline per-machine disclosure
                Button {
                    DeskHaptics.light()
                    withAnimation(.easeOut(duration: 0.16)) {
                        showMinisDisclosure.toggle()
                    }
                } label: {
                    healthPillBody(
                        title: strip.minisTitle,
                        tone: strip.minisTone,
                        isQuiet: false,
                        trailingChevronExpanded: showMinisDisclosure
                    )
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("\(strip.minisTitle). Tap to \(showMinisDisclosure ? "hide" : "show") machine details.")

                healthPillBody(
                    title: strip.voiceTitle,
                    tone: strip.voiceTone,
                    isQuiet: strip.voiceTone == .neutral,
                    trailingChevronExpanded: nil
                )
                .accessibilityLabel("\(strip.voiceTitle). \(strip.voiceDetail)")

                healthPillBody(
                    title: strip.serverTitle,
                    tone: strip.serverTone,
                    isQuiet: false,
                    trailingChevronExpanded: nil
                )

                healthPillBody(
                    title: strip.gcpTitle,
                    tone: strip.gcpTone,
                    isQuiet: strip.gcpIsQuiet,
                    trailingChevronExpanded: nil
                )
                .accessibilityLabel("\(strip.gcpTitle). \(strip.gcpDetail)")
            }

            if showMinisDisclosure {
                minisDisclosureCard
                    .transition(.opacity)
            }
        }
    }

    private func healthPillBody(
        title: String,
        tone: FleetHealthTone,
        isQuiet: Bool,
        trailingChevronExpanded: Bool?
    ) -> some View {
        let toneColor = palette.color(for: tone)
        let isAlert = tone == .warn || tone == .error
        let fill: Color = {
            if tone == .error { return palette.blocked.opacity(0.15) }
            if tone == .warn { return palette.waiting.opacity(0.14) }
            return palette.canvas
        }()
        let border: Color = {
            if tone == .error { return palette.blocked.opacity(0.48) }
            if tone == .warn { return palette.waiting.opacity(0.45) }
            return palette.hairline
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(toneColor)
                .frame(width: 6, height: 6)

            Text(title)
                .font(.system(size: 11, weight: isAlert ? .semibold : .medium, design: .monospaced).monospacedDigit())
                .foregroundStyle(isQuiet ? palette.inkTertiary : (isAlert ? toneColor : palette.inkPrimary))
                .lineLimit(1)

            if let expanded = trailingChevronExpanded {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(isAlert ? toneColor : palette.inkTertiary)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(fill, in: Capsule())
        .overlay(Capsule().strokeBorder(border, lineWidth: 1))
    }

    private var minisDisclosureCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if telemetry.machines.isEmpty {
                Text("Waiting for machine telemetry...")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkTertiary)
            } else {
                ForEach(Array(telemetry.machines.enumerated()), id: \.element.id) { index, machine in
                    if index > 0 {
                        Rectangle()
                            .fill(palette.hairline)
                            .frame(height: 1)
                    }
                    FleetMiniDetailRow(machine: machine)
                }
            }
        }
        .padding(10)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.hairlineStrong, lineWidth: 1)
        )
    }

    // MARK: - Section 2: Fleet & Session Review (Centerpiece)

    private func sessionReviewSection(groups: [FleetSpaceReviewGroup]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                sectionEyebrow("FLEET & SESSION REVIEW")
                Spacer()
                Text("\(store.snapshot.spaces.count) Space\(store.snapshot.spaces.count == 1 ? "" : "s")")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkTertiary)
            }

            if groups.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "square.stack")
                        .font(.system(size: 20))
                        .foregroundStyle(palette.inkTertiary)
                    Text("No active Spaces")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(palette.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
            } else {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(groupColor(for: group.kind))
                                .frame(width: 6, height: 6)
                            Text(group.kind.title.uppercased())
                                .font(.system(size: 9.5, weight: .bold))
                                .tracking(0.8)
                                .foregroundStyle(group.kind == .needsYou ? palette.blocked : palette.inkSecondary)
                            Text("\(group.rows.count)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced).monospacedDigit())
                                .foregroundStyle(palette.inkTertiary)
                            Spacer()
                        }
                        .padding(.horizontal, 2)

                        VStack(spacing: 6) {
                            ForEach(group.rows) { row in
                                FleetSpaceReviewCard(
                                    row: row,
                                    isRollingOver: store.isRollingOver,
                                    onOpen: { onSelectSpace(row.space) },
                                    onRollover: { onRollover(row.space) }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private func groupColor(for kind: FleetSpaceReviewGroupKind) -> Color {
        switch kind {
        case .needsYou: return palette.blocked
        case .working: return palette.working
        case .idleStale: return palette.inkTertiary
        }
    }

    private func sectionEyebrow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .tracking(0.9)
            .foregroundStyle(palette.inkTertiary)
            .padding(.horizontal, 2)
    }
}

// MARK: - Inline Minis Disclosure Row

private struct FleetMiniDetailRow: View {
    let machine: MachineTelemetry
    @Environment(\.deskPalette) private var palette

    private var statusColor: Color {
        machine.reachable ? palette.color(for: machine.health) : palette.blocked
    }

    private var loadCpuText: String {
        let load = machine.load1m.map { String(format: "%.1f", $0) } ?? "--"
        if let cpus = machine.cpus, cpus > 0 {
            return "\(load)/\(cpus)c"
        }
        return load
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6.5, height: 6.5)

                Text(FleetDashboardFormatter.shortMachineCode(from: machine.label))
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)

                Text(machine.label)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)

                if machine.isLocal {
                    Text("CTRL")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                }

                Spacer(minLength: 4)

                Text(machine.reachable ? machine.health.rawValue.uppercased() : "OFFLINE")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(statusColor)
            }

            HStack(spacing: 10) {
                miniMetric("Load", loadCpuText)
                miniMetric("RAM", machine.memFreeGb.map { String(format: "%.1fG", $0) } ?? "--")
                miniMetric("Disk", machine.diskFreeGb.map { String(format: "%.0fG", $0) } ?? "--")
                miniMetric("Jobs", machine.jobs.map(String.init) ?? "0")
                Spacer(minLength: 0)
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
    }

    private func miniMetric(_ label: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(palette.inkTertiary)
            Text(value)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.inkPrimary)
        }
    }
}

// MARK: - Space Review Card

private struct FleetSpaceReviewCard: View {
    let row: FleetSpaceReviewRow
    let isRollingOver: Bool
    let onOpen: () -> Void
    let onRollover: () -> Void
    @Environment(\.deskPalette) private var palette

    private var ctxColor: Color {
        switch row.contextSeverity {
        case .normal: return palette.inkSecondary
        case .warning: return palette.waiting
        case .critical: return palette.blocked
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Line 1: status dot, Space label, lock glyph, ctx%, idle age
            HStack(spacing: 6) {
                Circle()
                    .fill(palette.color(for: row.space.status))
                    .frame(width: 7, height: 7)

                Text(row.space.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)

                if row.space.local || row.space.isPrivateLocal {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                }

                Spacer(minLength: 4)

                if let ctx = row.ctxPct {
                    Text("\(ctx)%")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(ctxColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(
                            row.contextSeverity == .normal ? palette.surfaceElevated : ctxColor.opacity(0.15),
                            in: Capsule()
                        )
                }

                if let age = row.idleAgeText, !age.isEmpty {
                    Text(age)
                        .font(.system(size: 10, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkTertiary)
                }
            }

            // Line 2: active agent/model + 1-line latest update
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(row.agentModelLabel)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(1)

                    if row.waitingPermissionCount > 0 {
                        Text("\(row.waitingPermissionCount) perm")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.blocked)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(palette.blocked.opacity(0.14), in: Capsule())
                    }

                    if row.openDecisionCount > 0 {
                        Text("\(row.openDecisionCount) dec")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(palette.accent.opacity(0.14), in: Capsule())
                    }
                }

                Text(row.latestUpdate)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            // Line 3: direct Open + conditional Roll Over
            HStack(spacing: 6) {
                Button(action: onOpen) {
                    HStack(spacing: 4) {
                        Text("Open")
                            .font(.system(size: 11.5, weight: .semibold))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(palette.inkPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                    )
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Open \(row.space.label)")

                if row.showsRolloverButton {
                    Button {
                        DeskHaptics.light()
                        onRollover()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Roll Over")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .disabled(isRollingOver)
                    .accessibilityLabel("Roll over \(row.space.label)")
                }

                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    row.group == .needsYou ? palette.blocked.opacity(0.36) : palette.hairline,
                    lineWidth: 1
                )
        )
    }
}
