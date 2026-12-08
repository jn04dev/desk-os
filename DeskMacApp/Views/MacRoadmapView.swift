import DeskCore
import SwiftUI

/// Full-width macOS Lanes-only Linear Roadmap View with personal Nightly Goal staging.
struct MacRoadmapView: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette

    @State private var inspectTarget: LinearRoadmapInspectTarget?

    private var roadmap: LinearRoadmapSnapshot? { store.linearRoadmap }

    var body: some View {
        let today = LinearRoadmapFormatter.utcToday()
        let filteredProjects: [LinearFilteredProject] = {
            guard let roadmap, roadmap.available else { return [] }
            return LinearRoadmapFormatter.filterProjects(
                from: roadmap,
                scope: router.roadmapScope,
                status: router.roadmapStatus,
                today: today
            )
        }()
        let rawFilteredProjects = filteredProjects.map(\.project)
        let nightlySummary = LinearLanesFormatter.computeNightlyGoalsSummary(projects: rawFilteredProjects)
        let laneExpandable = LinearLanesFormatter.collectLaneExpandableIds(
            projects: rawFilteredProjects,
            goalsOnly: router.roadmapGoalsOnly
        )
        let laneRows = LinearLanesFormatter.buildLaneTreeRows(
            projects: rawFilteredProjects,
            expandedProjects: router.roadmapExpandedProjectIds,
            expandedMilestones: router.roadmapExpandedMilestoneIds,
            expandedParents: router.roadmapExpandedParentIds,
            goalsOnly: router.roadmapGoalsOnly
        )
        let isAllExpanded: Bool = {
            guard !laneExpandable.projectIds.isEmpty else { return false }
            return laneExpandable.projectIds.isSubset(of: router.roadmapExpandedProjectIds)
                && laneExpandable.milestoneIds.isSubset(of: router.roadmapExpandedMilestoneIds)
                && laneExpandable.parentIssueIds.isSubset(of: router.roadmapExpandedParentIds)
        }()

        VStack(spacing: 0) {
            headerToolbar(
                filteredProjects: filteredProjects,
                nightlySummary: nightlySummary,
                isAllExpanded: isAllExpanded,
                laneExpandable: laneExpandable
            )
            filterControlBar(nightlySummary: nightlySummary)

            if let err = store.roadmapError, let snap = roadmap, snap.available {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.waiting)
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Retry") {
                        Task { await store.refreshLinearRoadmap() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(palette.waiting.opacity(0.10))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                }
            }

            contentBody(
                filteredProjects: filteredProjects,
                laneRows: laneRows,
                nightlySummary: nightlySummary
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.canvas)
        .task {
            await store.loadLinearRoadmap()
        }
        .sheet(item: $inspectTarget) { target in
            MacRoadmapInspectorSheet(
                store: store,
                target: target,
                snapshot: roadmap,
                onSelectTarget: { nextTarget in
                    inspectTarget = nextTarget
                }
            )
            .environment(\.deskPalette, palette)
            .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    // MARK: - Top Header & Controls

    private func headerToolbar(
        filteredProjects: [LinearFilteredProject],
        nightlySummary: LinearNightlyGoalsSummary,
        isAllExpanded: Bool,
        laneExpandable: LinearLaneExpandableIds
    ) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "calendar.day.timeline.left")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.accent)

                Text("Roadmap")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                if let roadmap, roadmap.available {
                    Text("\(filteredProjects.count) project\(filteredProjects.count == 1 ? "" : "s") · \(nightlySummary.totalIssues) issues")
                        .font(.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkSecondary)

                    if nightlySummary.totalGoals > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "moon.stars.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(palette.waiting)
                            Text("Nightly \(nightlySummary.overnightDone)/\(nightlySummary.overnightTotal)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                                .foregroundStyle(palette.waiting)
                            if nightlySummary.stretchTotal > 0 {
                                Text("· Stretch \(nightlySummary.stretchDone)/\(nightlySummary.stretchTotal)")
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                                    .foregroundStyle(palette.voiceActive)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.waiting.opacity(0.13), in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.waiting.opacity(0.35), lineWidth: 1))
                    }
                }
            }

            Spacer()

            if let updated = roadmap?.updatedDate {
                HStack(spacing: 4) {
                    Text("Synced")
                    Text(updated, style: .relative)
                    Text("ago")
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
            }

            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    if isAllExpanded {
                        router.roadmapExpandedProjectIds.removeAll()
                        router.roadmapExpandedMilestoneIds.removeAll()
                        router.roadmapExpandedParentIds.removeAll()
                    } else {
                        router.roadmapExpandedProjectIds = laneExpandable.projectIds
                        router.roadmapExpandedMilestoneIds = laneExpandable.milestoneIds
                        router.roadmapExpandedParentIds = laneExpandable.parentIssueIds
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isAllExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                    Text(isAllExpanded ? "Collapse All" : "Expand All")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
            }
            .buttonStyle(MacScalePressButtonStyle())
            .disabled(filteredProjects.isEmpty)

            Button {
                Task { await store.refreshLinearRoadmap() }
            } label: {
                HStack(spacing: 5) {
                    if store.isLoadingRoadmap {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text("Refresh")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
            }
            .buttonStyle(MacScalePressButtonStyle())
            .disabled(store.isLoadingRoadmap)
            .help("Re-fetch latest roadmap from Linear (⌘R)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private func filterControlBar(nightlySummary: LinearNightlyGoalsSummary) -> some View {
        HStack(spacing: 12) {
            // Scope Filter: My Work | All Linear | Team Picker
            HStack(spacing: 2) {
                scopePill("My Work", isSelected: router.roadmapScope == .myWork) {
                    router.roadmapScope = .myWork
                }
                scopePill("All Linear", isSelected: router.roadmapScope == .allLinear) {
                    router.roadmapScope = .allLinear
                }

                if let teams = roadmap?.teams, !teams.isEmpty {
                    let selectedTeamKey: String? = {
                        if case .team(let k) = router.roadmapScope { return k }
                        return nil
                    }()
                    Menu {
                        ForEach(teams) { team in
                            Button {
                                router.roadmapScope = .team(team.key)
                            } label: {
                                HStack {
                                    Text("\(team.key) • \(team.name)\(team.isPersonal ? " (Personal)" : "")")
                                    if selectedTeamKey == team.key {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(selectedTeamKey.map { "Team: \($0)" } ?? "Team")
                                .font(.system(size: 11, weight: selectedTeamKey != nil ? .semibold : .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .foregroundStyle(selectedTeamKey != nil ? palette.inkPrimary : palette.inkSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            selectedTeamKey != nil ? palette.surfaceElevated : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .strokeBorder(selectedTeamKey != nil ? palette.hairlineStrong : Color.clear, lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            .padding(2)
            .background(palette.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

            // Status Filter: Active | All | Completed
            HStack(spacing: 2) {
                ForEach(LinearRoadmapStatusFilter.allCases) { item in
                    scopePill(item.rawValue, isSelected: router.roadmapStatus == item) {
                        router.roadmapStatus = item
                    }
                }
            }
            .padding(2)
            .background(palette.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

            Spacer()

            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    router.roadmapGoalsOnly.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: router.roadmapGoalsOnly ? "moon.stars.fill" : "moon.stars")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Goals Only")
                        .font(.system(size: 11, weight: router.roadmapGoalsOnly ? .semibold : .medium))
                    if nightlySummary.totalGoals > 0 {
                        Text("\(nightlySummary.totalGoals)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced).monospacedDigit())
                    }
                }
                .foregroundStyle(router.roadmapGoalsOnly ? palette.waiting : palette.inkSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    router.roadmapGoalsOnly ? palette.waiting.opacity(0.16) : palette.canvas.opacity(0.75),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        router.roadmapGoalsOnly ? palette.waiting.opacity(0.55) : palette.hairline,
                        lineWidth: 1
                    )
                )
            }
            .buttonStyle(.plain)
            .help("Show only Overnight Goal and Stretch Goal issues")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(palette.surface.opacity(0.85))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private func scopePill(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    isSelected ? palette.surfaceElevated : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        .strokeBorder(isSelected ? palette.hairlineStrong : Color.clear, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Content Body

    @ViewBuilder
    private func contentBody(
        filteredProjects: [LinearFilteredProject],
        laneRows: [LinearLaneRow],
        nightlySummary: LinearNightlyGoalsSummary
    ) -> some View {
        if store.isLoadingRoadmap && roadmap == nil {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text("Loading Linear roadmap...")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let roadmap, roadmap.isUnsupportedServer {
            emptyStateCard(
                icon: "arrow.triangle.2.circlepath.circle",
                iconColor: palette.waiting,
                title: "Linear Roadmap Not Yet Enabled on Server",
                detail: roadmap.error ?? "This Desk v2 server does not expose /api/linear/roadmap yet. Update and restart Desk v2, then retry.",
                primaryLabel: "Check Again",
                primaryAction: { Task { await store.loadLinearRoadmap(force: true) } }
            )
        } else if let roadmap, !roadmap.available {
            emptyStateCard(
                icon: "exclamationmark.triangle",
                iconColor: palette.waiting,
                title: "Linear Roadmap Unavailable",
                detail: roadmap.error ?? "Desk v2 could not read Linear roadmap data right now.",
                primaryLabel: "Retry",
                primaryAction: { Task { await store.refreshLinearRoadmap() } }
            )
        } else if roadmap == nil, let err = store.roadmapError {
            emptyStateCard(
                icon: "wifi.exclamationmark",
                iconColor: palette.blocked,
                title: "Could Not Load Roadmap",
                detail: err,
                primaryLabel: "Retry",
                primaryAction: { Task { await store.loadLinearRoadmap(force: true) } }
            )
        } else if filteredProjects.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "calendar.badge.exclamationmark")
                    .font(.system(size: 28))
                    .foregroundStyle(palette.inkTertiary)
                Text("No Matching Linear Projects")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text("No projects match \(router.roadmapScope.displayLabel) • \(router.roadmapStatus.rawValue).")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkSecondary)

                HStack(spacing: 8) {
                    if router.roadmapScope != .allLinear {
                        Button("Show All Linear") {
                            router.roadmapScope = .allLinear
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    if router.roadmapStatus != .all {
                        Button("Show All Statuses") {
                            router.roadmapStatus = .all
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                        )
                    }
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if laneRows.isEmpty && router.roadmapGoalsOnly {
            VStack(spacing: 10) {
                Image(systemName: "moon.stars")
                    .font(.system(size: 28))
                    .foregroundStyle(palette.inkTertiary)
                Text("No Staged Nightly Goals Yet")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text("Click any personal team issue to stage it as an Overnight Goal or Stretch Goal.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkSecondary)
                Button("Show All Issues") {
                    router.roadmapGoalsOnly = false
                }
                .buttonStyle(MacScalePressButtonStyle())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            MacRoadmapLanesView(
                rows: laneRows,
                nightlySummary: nightlySummary,
                onToggleProject: { projectId in
                    withAnimation(.easeOut(duration: 0.14)) {
                        if router.roadmapExpandedProjectIds.contains(projectId) {
                            router.roadmapExpandedProjectIds.remove(projectId)
                        } else {
                            router.roadmapExpandedProjectIds.insert(projectId)
                        }
                    }
                },
                onToggleMilestone: { milestoneId in
                    withAnimation(.easeOut(duration: 0.14)) {
                        if router.roadmapExpandedMilestoneIds.contains(milestoneId) {
                            router.roadmapExpandedMilestoneIds.remove(milestoneId)
                        } else {
                            router.roadmapExpandedMilestoneIds.insert(milestoneId)
                        }
                    }
                },
                onToggleParent: { parentId in
                    withAnimation(.easeOut(duration: 0.14)) {
                        if router.roadmapExpandedParentIds.contains(parentId) {
                            router.roadmapExpandedParentIds.remove(parentId)
                        } else {
                            router.roadmapExpandedParentIds.insert(parentId)
                        }
                    }
                },
                onInspect: { target in
                    inspectTarget = target
                }
            )
        }
    }

    private func emptyStateCard(
        icon: String,
        iconColor: Color,
        title: String,
        detail: String,
        primaryLabel: String,
        primaryAction: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 30))
                .foregroundStyle(iconColor)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Text(detail)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button(primaryLabel, action: primaryAction)
                .buttonStyle(MacScalePressButtonStyle())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .padding(.vertical, 6.5)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
