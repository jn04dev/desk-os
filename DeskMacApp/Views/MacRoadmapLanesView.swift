import DeskCore
import SwiftUI

/// The row under the pointer. An object read only by the row backgrounds, so that moving the pointer
/// repaints those and not the whole list.
@MainActor @Observable
private final class MacLaneHover {
    var rowId: String?
}

private struct MacLaneRowBackground: View {
    let hover: MacLaneHover
    let rowId: String
    let isProject: Bool
    let index: Int
    @Environment(\.deskPalette) private var palette

    private var color: Color {
        if hover.rowId == rowId { return palette.accent.opacity(0.07) }
        if isProject { return palette.surface.opacity(0.65) }
        return index % 2 == 1
            ? (palette.isDark ? Color.white.opacity(0.015) : Color.black.opacity(0.014))
            : Color.clear
    }

    var body: some View {
        color
    }
}

/// Collapsible `Project -> Milestone -> Parent -> Issue` outline paired with 6 live stage columns
/// (`Backlog | Staged | Building | Review | Ready | Done`), matching `desk-v2`'s `LinearLanesMatrix`.
struct MacRoadmapLanesView: View {
    let rows: [LinearLaneRow]
    let nightlySummary: LinearNightlyGoalsSummary
    let onToggleProject: (String) -> Void
    let onToggleMilestone: (String) -> Void
    let onToggleParent: (String) -> Void
    let onInspect: (LinearRoadmapInspectTarget) -> Void

    @Environment(\.deskPalette) private var palette
    @State private var hover = MacLaneHover()

    private let outlineMinWidth: CGFloat = 310
    private let stageColumnWidth: CGFloat = 96
    private let rowHeight: CGFloat = 34

    var body: some View {
        VStack(spacing: 0) {
            matrixHeader
            Rectangle().fill(palette.hairline).frame(height: 1)

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        laneRowView(row, index: index)
                    }
                }
            }
        }
        .background(palette.canvas)
    }

    // MARK: - Sticky 6-Stage Column Header

    private var matrixHeader: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("OUTLINE")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                Text("\(nightlySummary.totalIssues) issues")
                    .font(.system(size: 10, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkTertiary)
            }
            .padding(.horizontal, 14)
            .frame(minWidth: outlineMinWidth, maxWidth: .infinity, alignment: .leading)

            Rectangle().fill(palette.hairline).frame(width: 1, height: 32)

            HStack(spacing: 0) {
                ForEach(LinearLaneStage.allCases) { stage in
                    let count = nightlySummary.stageTotals[stage]
                    HStack(spacing: 5) {
                        Circle()
                            .fill(stageColor(stage))
                            .frame(width: 6, height: 6)
                        Text(stage.label)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                        if count > 0 {
                            Text("\(count)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced).monospacedDigit())
                                .foregroundStyle(palette.inkTertiary)
                        }
                    }
                    .frame(width: stageColumnWidth, height: 32)
                    .overlay(alignment: .trailing) {
                        if stage != .done {
                            Rectangle().fill(palette.hairline.opacity(0.6)).frame(width: 1)
                        }
                    }
                }
            }
        }
        .frame(height: 32)
        .background(palette.surface)
    }

    // MARK: - Matrix Row

    @ViewBuilder
    private func laneRowView(_ row: LinearLaneRow, index: Int) -> some View {
        let isProject = if case .project = row { true } else { false }

        HStack(spacing: 0) {
            outlineCell(for: row)
                .frame(minWidth: outlineMinWidth, maxWidth: .infinity, alignment: .leading)

            Rectangle().fill(palette.hairline).frame(width: 1, height: rowHeight)

            stageCells(for: row)
        }
        .frame(height: rowHeight)
        .background(MacLaneRowBackground(hover: hover, rowId: row.id, isProject: isProject, index: index))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline.opacity(0.7)).frame(height: 0.75)
        }
        .onHover { hovering in
            if hovering {
                hover.rowId = row.id
            } else if hover.rowId == row.id {
                hover.rowId = nil
            }
        }
    }

    @ViewBuilder
    private func outlineCell(for row: LinearLaneRow) -> some View {
        switch row {
        case .project(_, let project, let expanded, let hasChildren, let rollup):
            let color = projectColor(project)
            HStack(spacing: 6) {
                chevronButton(expanded: expanded, visible: hasChildren) {
                    onToggleProject(project.id)
                }

                Button {
                    onInspect(.project(project))
                } label: {
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(color)
                            .frame(width: 3.5, height: 15)

                        Text(project.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)

                        if !project.teamKeys.isEmpty {
                            Text(project.teamKeys.joined(separator: "/"))
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.inkTertiary)
                        }

                        Spacer(minLength: 4)

                        Text("\(rollup.done)/\(rollup.total)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 10)
            .padding(.trailing, 10)

        case .milestone(_, let project, let milestone, let isSyntheticOther, let expanded, let hasChildren, let rollup):
            let color = projectColor(project)
            HStack(spacing: 6) {
                chevronButton(expanded: expanded, visible: hasChildren) {
                    onToggleMilestone(milestone.id)
                }

                Button {
                    let msIssues: [LinearIssue]
                    if isSyntheticOther {
                        let msIds = Set(project.milestones.map(\.id))
                        msIssues = project.issues.filter { $0.milestoneId == nil || !msIds.contains($0.milestoneId ?? "") }
                    } else {
                        msIssues = project.issues.filter { $0.milestoneId == milestone.id }
                    }
                    onInspect(.milestone(milestone, project: project, issues: msIssues))
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isSyntheticOther ? "tray" : "diamond.fill")
                            .font(.system(size: isSyntheticOther ? 9.5 : 8))
                            .foregroundStyle(isSyntheticOther ? palette.inkTertiary : color)

                        Text(milestone.name)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(isSyntheticOther ? palette.inkSecondary : palette.inkPrimary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if let date = LinearRoadmapFormatter.parseDate(milestone.targetDate) {
                            Text(LinearRoadmapFormatter.formatShortDate(date))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(palette.inkTertiary)
                        }

                        Text("\(rollup.done)/\(rollup.total)")
                            .font(.system(size: 9.5, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 24)
            .padding(.trailing, 10)

        case .issue(_, let depth, let project, let milestoneId, let issue, _, let stagingKind, let isParent, let expanded, _):
            let leadingPad = CGFloat(10 + depth * 16)
            HStack(spacing: 5) {
                if isParent {
                    chevronButton(expanded: expanded, visible: true) {
                        onToggleParent(issue.id)
                    }
                } else {
                    Spacer().frame(width: 16)
                }

                Button {
                    let ms = milestoneId.flatMap { mid in project.milestones.first { $0.id == mid } }
                    onInspect(.issue(issue, project: project, milestone: ms))
                } label: {
                    HStack(spacing: 6) {
                        Text(issue.identifier)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.inkTertiary)
                            .fixedSize()

                        Text(issue.title)
                            .font(.system(size: 12, weight: isParent ? .medium : .regular))
                            .foregroundStyle(issue.stateCategory == .completed ? palette.inkTertiary : palette.inkPrimary)
                            .strikethrough(issue.stateCategory == .completed, color: palette.inkTertiary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if let stagingKind {
                            stagingPill(stagingKind)
                        }

                        if !issue.blockedByIds.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(palette.waiting)
                                .help("Blocked by \(issue.blockedByIds.count) upstream issue(s)")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, leadingPad)
            .padding(.trailing, 10)
        }
    }

    @ViewBuilder
    private func stageCells(for row: LinearLaneRow) -> some View {
        HStack(spacing: 0) {
            ForEach(LinearLaneStage.allCases) { stage in
                stageCellContent(for: row, stage: stage)
                    .frame(width: stageColumnWidth, height: rowHeight)
                    .overlay(alignment: .trailing) {
                        if stage != .done {
                            Rectangle().fill(palette.hairline.opacity(0.45)).frame(width: 1)
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func stageCellContent(for row: LinearLaneRow, stage: LinearLaneStage) -> some View {
        switch row {
        case .project(_, _, _, _, let rollup), .milestone(_, _, _, _, _, _, let rollup):
            let count = rollup.stageCounts[stage]
            if count > 0 {
                let color = stageColor(stage)
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(color.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(color.opacity(0.32), lineWidth: 1))
            } else {
                Text("·")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkTertiary.opacity(0.35))
            }

        case .issue(_, _, let project, let milestoneId, let issue, let issueStage, let stagingKind, _, _, let rollup):
            if issueStage == stage {
                let color = stageColor(stage)
                Button {
                    let ms = milestoneId.flatMap { mid in project.milestones.first { $0.id == mid } }
                    onInspect(.issue(issue, project: project, milestone: ms))
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(color)
                            .frame(width: 6.5, height: 6.5)
                        Text(stagingKind == .overnight && stage == .staged ? "Overnight" : stage.label)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(color)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(color.opacity(0.16), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            stagingKind == .overnight ? palette.waiting.opacity(0.75) : color.opacity(0.45),
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
            } else if let rollup, rollup.stageCounts[stage] > 0 {
                let color = stageColor(stage)
                Text("\(rollup.stageCounts[stage])")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(color.opacity(0.8))
            } else {
                Color.clear
            }
        }
    }

    private func chevronButton(expanded: Bool, visible: Bool, action: @escaping () -> Void) -> some View {
        Group {
            if visible {
                Button(action: action) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.inkTertiary)
                        .frame(width: 16, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 16)
            }
        }
    }

    private func stagingPill(_ kind: LinearIssueStagingKind) -> some View {
        let color: Color = {
            switch kind {
            case .overnight: return palette.waiting
            case .stretch: return palette.voiceActive
            case .stagedNext: return palette.inkSecondary
            }
        }()
        return Text(kind.shortLabel)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.38), lineWidth: 1))
    }

    private func stageColor(_ stage: LinearLaneStage) -> Color {
        switch stage {
        case .backlog: return palette.inkSecondary
        case .staged: return palette.waiting
        case .building: return palette.voiceActive
        case .review: return Color.purple
        case .ready: return palette.accent
        case .done: return palette.working
        }
    }

    private func projectColor(_ project: LinearProject) -> Color {
        if let rgb = LinearRoadmapFormatter.parseHexColor(project.color) {
            return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }
        return palette.accent
    }
}
