import DeskCore
import SwiftUI

/// Mobile-first Lanes-only Linear Roadmap embedded inside the iOS navigation shelf. Equatable, because its
/// body lays out every issue: a workspace change behind the shelf must not run it.
struct RoadmapContentView: View, Equatable {
    let store: DeskStore
    let onInspect: (LinearRoadmapInspectTarget) -> Void

    @Environment(\.deskPalette) private var palette

    @State private var goalsOnly: Bool = false
    @State private var scope: LinearRoadmapScopeFilter = .myWork
    @State private var statusFilter: LinearRoadmapStatusFilter = .active
    @State private var expandedProjectIds: Set<String> = []
    @State private var expandedMilestoneIds: Set<String> = []
    @State private var expandedParentIds: Set<String> = []

    private var roadmap: LinearRoadmapSnapshot? { store.linearRoadmap }

    nonisolated static func == (lhs: RoadmapContentView, rhs: RoadmapContentView) -> Bool {
        lhs.store === rhs.store
    }

    var body: some View {
        let filteredProjects: [LinearFilteredProject] = {
            guard let roadmap, roadmap.available else { return [] }
            return LinearRoadmapFormatter.filterProjects(
                from: roadmap,
                scope: scope,
                status: statusFilter
            )
        }()
        let rawProjects = filteredProjects.map(\.project)
        let nightlySummary = LinearLanesFormatter.computeNightlyGoalsSummary(projects: rawProjects)
        let laneExpandable = LinearLanesFormatter.collectLaneExpandableIds(projects: rawProjects, goalsOnly: goalsOnly)
        let laneRows = LinearLanesFormatter.buildLaneTreeRows(
            projects: rawProjects,
            expandedProjects: expandedProjectIds,
            expandedMilestones: expandedMilestoneIds,
            expandedParents: expandedParentIds,
            goalsOnly: goalsOnly
        )
        let isAllExpanded: Bool = {
            guard !laneExpandable.projectIds.isEmpty else { return false }
            return laneExpandable.projectIds.isSubset(of: expandedProjectIds)
                && laneExpandable.milestoneIds.isSubset(of: expandedMilestoneIds)
                && laneExpandable.parentIssueIds.isSubset(of: expandedParentIds)
        }()

        VStack(spacing: 0) {
            filterHeader(
                filteredProjects: filteredProjects,
                nightlySummary: nightlySummary,
                isAllExpanded: isAllExpanded,
                laneExpandable: laneExpandable
            )
            Rectangle().fill(palette.hairline).frame(height: 1)

            if let err = store.roadmapError, let snap = roadmap, snap.available {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.waiting)
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(palette.waiting.opacity(0.10))
            }

            contentList(filteredProjects: filteredProjects, laneRows: laneRows, nightlySummary: nightlySummary)
        }
        .task {
            await store.loadLinearRoadmap()
        }
    }

    // MARK: - Compact Lanes Filter Header

    private func filterHeader(
        filteredProjects: [LinearFilteredProject],
        nightlySummary: LinearNightlyGoalsSummary,
        isAllExpanded: Bool,
        laneExpandable: LinearLaneExpandableIds
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    filterChip("My Work", isSelected: scope == .myWork) {
                        DeskHaptics.light()
                        scope = .myWork
                    }
                    filterChip("All Linear", isSelected: scope == .allLinear) {
                        DeskHaptics.light()
                        scope = .allLinear
                    }

                    if let teams = roadmap?.teams, !teams.isEmpty {
                        let selectedTeamKey: String? = {
                            if case .team(let k) = scope { return k }
                            return nil
                        }()
                        Menu {
                            ForEach(teams) { team in
                                Button {
                                    DeskHaptics.light()
                                    scope = .team(team.key)
                                } label: {
                                    HStack {
                                        Text("\(team.key) · \(team.name)\(team.isPersonal ? " (Personal)" : "")")
                                        if selectedTeamKey == team.key {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(selectedTeamKey.map { "Team: \($0)" } ?? "Team")
                                    .font(.system(size: 11, weight: selectedTeamKey != nil ? .semibold : .medium))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            .foregroundStyle(selectedTeamKey != nil ? palette.inkPrimary : palette.inkSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                selectedTeamKey != nil ? palette.surfaceElevated : palette.canvas,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    selectedTeamKey != nil ? palette.accent.opacity(0.55) : palette.hairline,
                                    lineWidth: 1
                                )
                            )
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(LinearRoadmapStatusFilter.allCases) { item in
                        let isSel = statusFilter == item
                        Button {
                            DeskHaptics.light()
                            statusFilter = item
                        } label: {
                            Text(item.rawValue)
                                .font(.system(size: 10.5, weight: isSel ? .semibold : .medium))
                                .foregroundStyle(isSel ? palette.inkPrimary : palette.inkSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    isSel ? palette.surfaceElevated : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(isSel ? palette.hairlineStrong : Color.clear, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(palette.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

                Spacer(minLength: 4)

                if !filteredProjects.isEmpty {
                    Button {
                        DeskHaptics.light()
                        withAnimation(.easeOut(duration: 0.16)) {
                            if isAllExpanded {
                                expandedProjectIds.removeAll()
                                expandedMilestoneIds.removeAll()
                                expandedParentIds.removeAll()
                            } else {
                                expandedProjectIds = laneExpandable.projectIds
                                expandedMilestoneIds = laneExpandable.milestoneIds
                                expandedParentIds = laneExpandable.parentIssueIds
                            }
                        }
                    } label: {
                        Text(isAllExpanded ? "Collapse" : "Expand")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.inkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(palette.surfaceElevated, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }

            HStack(spacing: 6) {
                Button {
                    DeskHaptics.light()
                    withAnimation(.easeOut(duration: 0.14)) {
                        goalsOnly.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: goalsOnly ? "moon.stars.fill" : "moon.stars")
                            .font(.system(size: 10))
                        Text("Goals Only")
                            .font(.system(size: 10.5, weight: goalsOnly ? .semibold : .medium))
                        if nightlySummary.totalGoals > 0 {
                            Text("\(nightlySummary.completedGoals)/\(nightlySummary.totalGoals)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced).monospacedDigit())
                        }
                    }
                    .foregroundStyle(goalsOnly ? palette.waiting : palette.inkSecondary)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4.5)
                    .background(goalsOnly ? palette.waiting.opacity(0.16) : palette.canvas, in: Capsule())
                    .overlay(Capsule().strokeBorder(goalsOnly ? palette.waiting.opacity(0.55) : palette.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                if let updated = roadmap?.updatedDate {
                    HStack(spacing: 3) {
                        Text("Synced")
                        Text(updated, style: .relative)
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.surface)
    }

    private func filterChip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 5)
                .background(
                    isSelected ? palette.surfaceElevated : palette.canvas,
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        isSelected ? palette.accent.opacity(0.55) : palette.hairline,
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Lanes Content

    @ViewBuilder
    private func contentList(
        filteredProjects: [LinearFilteredProject],
        laneRows: [LinearLaneRow],
        nightlySummary: LinearNightlyGoalsSummary
    ) -> some View {
        if store.isLoadingRoadmap && roadmap == nil {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(palette.accent)
                Text("Loading Linear roadmap...")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let roadmap, roadmap.isUnsupportedServer {
            statusCard(
                icon: "arrow.triangle.2.circlepath.circle",
                color: palette.waiting,
                title: "Server Update Needed",
                detail: roadmap.error ?? "Update and restart Desk v2 to enable the Linear Roadmap endpoint.",
                buttonTitle: "Check Again",
                action: { Task { await store.loadLinearRoadmap(force: true) } }
            )
        } else if let roadmap, !roadmap.available {
            statusCard(
                icon: "exclamationmark.triangle",
                color: palette.waiting,
                title: "Roadmap Unavailable",
                detail: roadmap.error ?? "Linear roadmap data is currently unavailable.",
                buttonTitle: "Retry",
                action: { Task { await store.refreshLinearRoadmap() } }
            )
        } else if roadmap == nil, let err = store.roadmapError {
            statusCard(
                icon: "wifi.exclamationmark",
                color: palette.blocked,
                title: "Could Not Load",
                detail: err,
                buttonTitle: "Retry",
                action: { Task { await store.loadLinearRoadmap(force: true) } }
            )
        } else if filteredProjects.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "calendar.badge.exclamationmark")
                    .font(.system(size: 24))
                    .foregroundStyle(palette.inkTertiary)
                Text("No matching projects")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text("Filter: \(scope.displayLabel) · \(statusFilter.rawValue)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkSecondary)

                HStack(spacing: 8) {
                    if scope != .allLinear {
                        Button("All Linear") {
                            DeskHaptics.light()
                            scope = .allLinear
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(palette.accent, in: Capsule())
                    }
                    if statusFilter != .all {
                        Button("All Status") {
                            DeskHaptics.light()
                            statusFilter = .all
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(palette.surfaceElevated, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.hairlineStrong, lineWidth: 1))
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    if nightlySummary.totalGoals > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "moon.stars.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(palette.waiting)
                            Text("Nightly \(nightlySummary.overnightDone)/\(nightlySummary.overnightTotal)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                                .foregroundStyle(palette.waiting)
                            if nightlySummary.stretchTotal > 0 {
                                Text("· Stretch \(nightlySummary.stretchDone)/\(nightlySummary.stretchTotal)")
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                                    .foregroundStyle(palette.voiceActive)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.waiting.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }

                    if laneRows.isEmpty && goalsOnly {
                        VStack(spacing: 8) {
                            Text("No staged Nightly Goals")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                            Button("Show All Issues") {
                                DeskHaptics.light()
                                goalsOnly = false
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(palette.accent, in: Capsule())
                            .buttonStyle(ScalePressButtonStyle())
                        }
                        .padding(.vertical, 24)
                    } else {
                        ForEach(laneRows) { row in
                            mobileLaneRow(row)
                        }
                    }
                }
                .padding(10)
            }
            .refreshable {
                await store.refreshLinearRoadmap()
            }
        }
    }

    // MARK: - Helpers

    private func statusCard(
        icon: String,
        color: Color,
        title: String,
        detail: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(palette.inkSecondary)
                .multilineTextAlignment(.center)
            Button(buttonTitle, action: action)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(palette.accent, in: Capsule())
                .buttonStyle(ScalePressButtonStyle())
                .padding(.top, 2)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func mobileLaneRow(_ row: LinearLaneRow) -> some View {
        switch row {
        case .project(_, let project, let expanded, let hasChildren, let rollup):
            let color: Color = {
                if let rgb = LinearRoadmapFormatter.parseHexColor(project.color) {
                    return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
                }
                return palette.accent
            }()
            HStack(spacing: 6) {
                if hasChildren {
                    Button {
                        DeskHaptics.light()
                        withAnimation(.easeOut(duration: 0.14)) {
                            if expandedProjectIds.contains(project.id) {
                                expandedProjectIds.remove(project.id)
                            } else {
                                expandedProjectIds.insert(project.id)
                            }
                        }
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(palette.inkTertiary)
                            .frame(width: 22, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    DeskHaptics.light()
                    onInspect(.project(project))
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 3, height: 14)
                            Text(project.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                            Spacer()
                            Text("\(rollup.done)/\(rollup.total)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                                .foregroundStyle(palette.inkSecondary)
                        }
                        HStack(spacing: 4) {
                            ForEach(LinearLaneStage.allCases) { st in
                                let cnt = rollup.stageCounts[st]
                                if cnt > 0 {
                                    Text("\(st.label) \(cnt)")
                                        .font(.system(size: 9, weight: .semibold, design: .monospaced).monospacedDigit())
                                        .foregroundStyle(laneStageColor(st))
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(laneStageColor(st).opacity(0.14), in: Capsule())
                                }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(palette.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

        case .milestone(_, let project, let milestone, let isSyntheticOther, let expanded, let hasChildren, let rollup):
            HStack(spacing: 6) {
                if hasChildren {
                    Button {
                        DeskHaptics.light()
                        withAnimation(.easeOut(duration: 0.14)) {
                            if expandedMilestoneIds.contains(milestone.id) {
                                expandedMilestoneIds.remove(milestone.id)
                            } else {
                                expandedMilestoneIds.insert(milestone.id)
                            }
                        }
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(palette.inkTertiary)
                            .frame(width: 20, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    DeskHaptics.light()
                    let msIssues = isSyntheticOther
                        ? project.issues.filter { iss in !project.milestones.contains(where: { $0.id == iss.milestoneId }) }
                        : project.issues.filter { $0.milestoneId == milestone.id }
                    onInspect(.milestone(milestone, project: project, issues: msIssues))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isSyntheticOther ? "tray" : "diamond.fill")
                            .font(.system(size: 8.5))
                            .foregroundStyle(palette.accent)
                        Text(milestone.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(rollup.done)/\(rollup.total)")
                            .font(.system(size: 9.5, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(palette.surfaceElevated.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        case .issue(_, let depth, let project, let milestoneId, let issue, let stage, let stagingKind, let isParent, let expanded, _):
            let stageColor = laneStageColor(stage)
            HStack(spacing: 6) {
                if isParent {
                    Button {
                        DeskHaptics.light()
                        withAnimation(.easeOut(duration: 0.14)) {
                            if expandedParentIds.contains(issue.id) {
                                expandedParentIds.remove(issue.id)
                            } else {
                                expandedParentIds.insert(issue.id)
                            }
                        }
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(palette.inkTertiary)
                            .frame(width: 18, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    DeskHaptics.light()
                    let ms = milestoneId.flatMap { mid in project.milestones.first { $0.id == mid } }
                    onInspect(.issue(issue, project: project, milestone: ms))
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(issue.identifier)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.inkTertiary)
                            Text(stage.label)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(stageColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(stageColor.opacity(0.15), in: Capsule())
                            if let stagingKind {
                                let kColor = stagingKind == .overnight ? palette.waiting : palette.voiceActive
                                Text(stagingKind.shortLabel)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(kColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(kColor.opacity(0.15), in: Capsule())
                            }
                            Spacer()
                        }
                        Text(issue.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(issue.stateCategory == .completed ? palette.inkTertiary : palette.inkPrimary)
                            .strikethrough(issue.stateCategory == .completed, color: palette.inkTertiary)
                            .lineLimit(2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, CGFloat(8 + min(depth, 3) * 10))
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(palette.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        }
    }

    private func laneStageColor(_ stage: LinearLaneStage) -> Color {
        switch stage {
        case .backlog: return palette.inkSecondary
        case .staged: return palette.waiting
        case .building: return palette.voiceActive
        case .review: return Color.purple
        case .ready: return palette.accent
        case .done: return palette.working
        }
    }
}

/// Full-width iOS detail sheet for a Linear Project, Milestone, or Issue (with personal-team staging controls).
struct RoadmapDetailSheet: View {
    @Bindable var store: DeskStore
    let target: LinearRoadmapInspectTarget
    let snapshot: LinearRoadmapSnapshot?
    var onSelectTarget: (LinearRoadmapInspectTarget) -> Void = { _ in }

    @Environment(\.deskPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var liveTarget: LinearRoadmapInspectTarget {
        guard let snap = store.linearRoadmap ?? snapshot else { return target }
        switch target {
        case .issue(let oldIssue, let oldProj, let oldMs):
            for proj in snap.projects {
                if let updated = proj.issues.first(where: { $0.id == oldIssue.id }) {
                    let ms = updated.milestoneId.flatMap { mid in proj.milestones.first { $0.id == mid } } ?? oldMs
                    return .issue(updated, project: proj, milestone: ms)
                }
            }
            return .issue(oldIssue, project: oldProj, milestone: oldMs)
        default:
            return target
        }
    }

    var body: some View {
        let activeTarget = liveTarget
        let activeSnapshot = store.linearRoadmap ?? snapshot
        let personalTeamKey = LinearLanesFormatter.personalTeamKey(in: activeSnapshot)
        let isPersonalWritable: Bool = {
            if case .issue(let iss, _, _) = activeTarget {
                return LinearLanesFormatter.isPersonalWritable(iss, personalTeamKey: personalTeamKey)
            }
            return false
        }()

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 6) {
                        pill(kindLabel, color: accentColor)
                        if let statusBadge {
                            pill(statusBadge.text, color: statusBadge.color)
                        }
                        Spacer()
                        Text(isPersonalWritable ? "STAGING" : "READ-ONLY")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(isPersonalWritable ? palette.accent : palette.inkTertiary)
                    }

                    Text(titleText)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)

                    switch activeTarget {
                    case .project(let project):
                        projectDetails(project)
                    case .milestone(let milestone, let project, let issues):
                        milestoneDetails(milestone, project: project, issues: issues)
                    case .issue(let issue, let project, let milestone):
                        issueDetails(issue, project: project, milestone: milestone)
                    }

                    if let linearURL {
                        Button {
                            DeskHaptics.light()
                            openURL(linearURL)
                        } label: {
                            HStack(spacing: 6) {
                                Text("Open in Linear")
                                    .font(.system(size: 14, weight: .semibold))
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 12, weight: .bold))
                            }
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .padding(.top, 4)
                    }
                }
                .padding(16)
            }
            .background(palette.canvas)
            .navigationTitle(kindLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(palette.accent)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func projectDetails(_ project: LinearProject) -> some View {
        let span = LinearRoadmapFormatter.projectSpan(for: project, today: LinearRoadmapFormatter.utcToday())
        let pct = Int((project.clampedProgress * 100).rounded())

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Progress")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
                Spacer()
                Text("\(pct)%")
                    .font(.system(size: 12, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(accentColor)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.surfaceMuted)
                    Capsule().fill(accentColor).frame(width: max(0, geo.size.width * project.clampedProgress))
                }
            }
            .frame(height: 7)
        }
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

        infoRows([
            ("Teams", project.teamKeys.isEmpty ? "--" : project.teamKeys.joined(separator: ", ")),
            ("Lead", project.leadName ?? "Unassigned"),
            ("Start", LinearRoadmapFormatter.formatMediumDate(LinearRoadmapFormatter.parseDate(project.startDate))),
            ("Target", LinearRoadmapFormatter.formatMediumDate(LinearRoadmapFormatter.parseDate(project.targetDate))),
            ("Span", span.map {
                let text = LinearRoadmapFormatter.formatDateRange(span: $0)
                return $0.isInferred ? "\(text) (inferred)" : text
            } ?? "Unscheduled"),
        ])

        if let desc = cleaned(project.description) {
            textBox("DESCRIPTION", text: desc)
        }
    }

    @ViewBuilder
    private func milestoneDetails(_ milestone: LinearMilestone, project: LinearProject, issues: [LinearIssue]) -> some View {
        let doneCount = issues.filter { $0.stateCategory == .completed }.count
        infoRows([
            ("Project", project.name),
            ("Target Date", LinearRoadmapFormatter.formatMediumDate(LinearRoadmapFormatter.parseDate(milestone.targetDate))),
            ("Completion", "\(doneCount) / \(issues.count) issues done"),
        ])
        if let desc = cleaned(milestone.description) {
            textBox("DESCRIPTION", text: desc)
        }
    }

    @ViewBuilder
    private func issueDetails(_ issue: LinearIssue, project: LinearProject, milestone: LinearMilestone?) -> some View {
        let activeSnapshot = store.linearRoadmap ?? snapshot
        let allById = LinearLanesFormatter.allIssuesById(in: activeSnapshot)
        let upstream = LinearLanesFormatter.resolveUpstreamIssues(for: issue, allIssuesById: allById)
        let downstream = LinearLanesFormatter.resolveDownstreamIssues(for: issue, allIssuesById: allById)
        let stage = LinearLanesFormatter.classifyIssueLaneStage(issue)
        let stagingKind = LinearLanesFormatter.getIssueStagingKind(issue)
        let happeningNow = LinearLanesFormatter.describeIssueHappeningNow(issue, allIssuesById: allById)
        let personalTeamKey = LinearLanesFormatter.personalTeamKey(in: activeSnapshot)
        let isPersonalWritable = LinearLanesFormatter.isPersonalWritable(issue, personalTeamKey: personalTeamKey)
        let isStagingBusy = store.stagingIssueId == issue.id

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("WHAT'S HAPPENING RIGHT NOW")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                pill("Lane: \(stage.label)", color: palette.accent)
            }
            Text(happeningNow)
                .font(.system(size: 13.5))
                .foregroundStyle(palette.inkPrimary)
            if let desc = cleaned(issue.description) {
                Text(desc.count > 300 ? "\(desc.prefix(297))..." : desc)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkSecondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

        VStack(alignment: .leading, spacing: 8) {
            Text("STAGING PRIORITY")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(palette.inkTertiary)

            if isPersonalWritable {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(LinearStagingAction.allCases) { action in
                        let isCurrent: Bool = {
                            switch action {
                            case .overnightGoal: return stagingKind == .overnight
                            case .stretchGoal: return stagingKind == .stretch
                            case .stagedNext: return stagingKind == .stagedNext
                            case .backlog: return stagingKind == nil
                            }
                        }()
                        let isThisActionBusy = isStagingBusy && store.stagingAction == action
                        Button {
                            DeskHaptics.light()
                            Task { _ = await store.stageLinearIssue(issueId: issue.id, action: action) }
                        } label: {
                            HStack(spacing: 5) {
                                if isThisActionBusy {
                                    ProgressView().controlSize(.mini)
                                } else if isCurrent {
                                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                                }
                                Text(action.displayTitle)
                                    .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .foregroundStyle(isCurrent ? .black : palette.inkPrimary)
                            .background(isCurrent ? palette.accent : palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isCurrent ? palette.accent : palette.hairlineStrong, lineWidth: 1))
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(isStagingBusy)
                    }
                }
                if let err = store.stagingError, store.stagingErrorIssueId == issue.id {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.blocked)
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(palette.inkTertiary)
                    Text("Read-only for team \(issue.teamKey.isEmpty ? "shared" : issue.teamKey). Staging is restricted to personal team issues.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.inkSecondary)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
            }
        }

        if !upstream.isEmpty {
            relatedIssueBox(title: "CAME BEFORE (\(upstream.count))", refs: upstream, snapshot: activeSnapshot, color: palette.waiting)
        }

        if !downstream.isEmpty {
            relatedIssueBox(title: "DEPENDS ON THIS (\(downstream.count))", refs: downstream, snapshot: activeSnapshot, color: palette.voiceActive)
        }

        infoRows([
            ("Identifier", issue.identifier),
            ("State", issue.stateName.isEmpty ? issue.stateType.capitalized : issue.stateName),
            ("Lane", stage.label),
            ("Priority", issue.priorityLabel.isEmpty ? "None" : issue.priorityLabel),
            ("Assignee", issue.assigneeName ?? "Unassigned"),
            ("Project", project.name),
            ("Milestone", milestone?.name ?? "Ungrouped"),
            ("Due Date", LinearRoadmapFormatter.formatMediumDate(LinearRoadmapFormatter.parseDate(issue.dueDate))),
            ("Started", LinearRoadmapFormatter.formatMediumDate(LinearRoadmapFormatter.parseDate(issue.startedAt))),
            ("Completed", LinearRoadmapFormatter.formatMediumDate(LinearRoadmapFormatter.parseDate(issue.completedAt))),
        ])
    }

    private func relatedIssueBox(
        title: String,
        refs: [LinearRelatedIssueRef],
        snapshot: LinearRoadmapSnapshot?,
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(palette.inkTertiary)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(refs) { ref in
                    Button {
                        guard let targetIssue = ref.issue, let snap = snapshot,
                              let proj = snap.projects.first(where: { $0.issues.contains(where: { $0.id == targetIssue.id }) })
                        else { return }
                        DeskHaptics.light()
                        let ms = targetIssue.milestoneId.flatMap { mid in proj.milestones.first { $0.id == mid } }
                        onSelectTarget(.issue(targetIssue, project: proj, milestone: ms))
                    } label: {
                        HStack(spacing: 6) {
                            Text(ref.issue?.identifier ?? ref.id)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(color)
                            Text(ref.issue?.title ?? "")
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer()
                            if ref.issue != nil {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(palette.inkTertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(ref.issue == nil)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(color.opacity(0.35), lineWidth: 1))
        }
    }

    private func infoRows(_ pairs: [(String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { idx, pair in
                HStack {
                    Text(pair.0)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                    Spacer(minLength: 10)
                    Text(pair.1)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .multilineTextAlignment(.trailing)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                if idx < pairs.count - 1 {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                }
            }
        }
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
    }

    private func textBox(_ heading: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(heading)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(palette.inkTertiary)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(palette.inkSecondary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        }
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var kindLabel: String {
        switch target {
        case .project: return "Project"
        case .milestone: return "Milestone"
        case .issue(let i, _, _): return i.identifier
        }
    }

    private var statusBadge: (text: String, color: Color)? {
        switch target {
        case .project(let p):
            return (p.stateCategory.displayLabel, accentColor)
        case .milestone(let m, _, _):
            if let d = LinearRoadmapFormatter.parseDate(m.targetDate) {
                return (LinearRoadmapFormatter.formatShortDate(d), palette.inkSecondary)
            }
            return nil
        case .issue(let i, _, _):
            let label = i.stateName.isEmpty ? i.stateType.capitalized : i.stateName
            return (label, palette.voiceActive)
        }
    }

    private var titleText: String {
        switch target {
        case .project(let p): return p.name
        case .milestone(let m, _, _): return m.name
        case .issue(let i, _, _): return i.title
        }
    }

    private var linearURL: URL? {
        switch target {
        case .project(let p):
            return LinearRoadmapFormatter.safeExternalLinearURL(p.url)
        case .milestone(_, let p, _):
            return LinearRoadmapFormatter.safeExternalLinearURL(p.url)
        case .issue(let i, let p, _):
            return LinearRoadmapFormatter.safeExternalLinearURL(i.url)
                ?? LinearRoadmapFormatter.safeExternalLinearURL(p.url)
        }
    }

    private var accentColor: Color {
        let hex: String?
        switch target {
        case .project(let p): hex = p.color
        case .milestone(_, let p, _): hex = p.color
        case .issue(_, let p, _): hex = p.color
        }
        if let rgb = LinearRoadmapFormatter.parseHexColor(hex) {
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return palette.accent
    }

    private func cleaned(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
