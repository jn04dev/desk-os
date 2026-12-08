import DeskCore
import SwiftUI

struct MacRoadmapInspectorSheet: View {
    @Bindable var store: DeskStore
    let target: LinearRoadmapInspectTarget
    let snapshot: LinearRoadmapSnapshot?
    var onSelectTarget: (LinearRoadmapInspectTarget) -> Void = { _ in }

    @Environment(\.deskPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    /// Resolves live target from `store.linearRoadmap` so staging updates reflect immediately in-place.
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
        VStack(spacing: 0) {
            header
            Rectangle().fill(palette.hairline).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch activeTarget {
                    case .project(let project):
                        projectBody(project)
                    case .milestone(let milestone, let project, let issues):
                        milestoneBody(milestone, project: project, issues: issues)
                    case .issue(let issue, let project, let milestone):
                        issueBody(issue, project: project, milestone: milestone)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Rectangle().fill(palette.hairline).frame(height: 1)
            footer
        }
        .frame(width: 560, height: 560)
        .background(palette.canvas)
    }

    // MARK: - Header & Footer

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    badge(kindLabel, color: accentColor)
                    if let secondaryBadge {
                        badge(secondaryBadge.text, color: secondaryBadge.color)
                    }
                }
                Text(titleText)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: 26, height: 26)
                    .background(palette.surfaceElevated, in: Circle())
                    .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(palette.surface)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: isPersonalWritableTarget ? "slider.horizontal.3" : "eye")
                    .font(.system(size: 10.5))
                Text(isPersonalWritableTarget ? "Personal staging enabled" : "Read-only Linear roadmap")
                    .font(.system(size: 11))
            }
            .foregroundStyle(palette.inkTertiary)

            Spacer()

            if let linearURL {
                Button {
                    openURL(linearURL)
                } label: {
                    HStack(spacing: 5) {
                        Text("Open in Linear")
                            .font(.system(size: 12, weight: .semibold))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(MacScalePressButtonStyle())
            }

            Button("Done") {
                dismiss()
            }
            .buttonStyle(.plain)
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
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(palette.surface)
    }

    // MARK: - Project Inspector

    @ViewBuilder
    private func projectBody(_ project: LinearProject) -> some View {
        let today = LinearRoadmapFormatter.utcToday()
        let span = LinearRoadmapFormatter.projectSpan(for: project, today: today)
        let pct = Int((project.clampedProgress * 100).rounded())
        let doneCount = project.issues.filter { $0.stateCategory == .completed }.count

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("PROGRESS")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                Text("\(pct)% • \(doneCount)/\(project.issues.count) issues done")
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.surfaceMuted)
                    Capsule()
                        .fill(accentColor)
                        .frame(width: max(0, geo.size.width * project.clampedProgress))
                }
            }
            .frame(height: 7)
        }
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

        metadataGrid([
            ("Status", project.stateCategory.displayLabel),
            ("Teams", project.teamKeys.isEmpty ? "--" : project.teamKeys.joined(separator: ", ")),
            ("Lead", project.leadName ?? "Unassigned"),
            ("Start Date", LinearRoadmapFormatter.formatMediumDate(LinearRoadmapFormatter.parseDate(project.startDate))),
            ("Target Date", LinearRoadmapFormatter.formatMediumDate(LinearRoadmapFormatter.parseDate(project.targetDate))),
            ("Timeline Span", span.map {
                let range = LinearRoadmapFormatter.formatDateRange(span: $0)
                return $0.isInferred ? "\(range) (inferred)" : range
            } ?? "Unscheduled"),
        ])

        if let desc = cleanedText(project.description) {
            sectionBlock("DESCRIPTION") {
                Text(desc)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if !project.milestones.isEmpty {
            let sorted = LinearRoadmapFormatter.sortMilestones(project.milestones)
            sectionBlock("MILESTONES (\(sorted.count))") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(sorted) { m in
                        let mIssues = project.issues.filter { $0.milestoneId == m.id }
                        let mDone = mIssues.filter { $0.stateCategory == .completed }.count
                        HStack(spacing: 8) {
                            Image(systemName: "diamond.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(accentColor)
                            Text(m.name)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                            Spacer()
                            if !mIssues.isEmpty {
                                Text("\(mDone)/\(mIssues.count)")
                                    .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
                                    .foregroundStyle(palette.inkTertiary)
                            }
                            Text(LinearRoadmapFormatter.formatShortDate(LinearRoadmapFormatter.parseDate(m.targetDate)))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.inkSecondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Milestone Inspector

    @ViewBuilder
    private func milestoneBody(_ milestone: LinearMilestone, project: LinearProject, issues: [LinearIssue]) -> some View {
        let doneCount = issues.filter { $0.stateCategory == .completed }.count
        metadataGrid([
            ("Project", project.name),
            ("Target Date", LinearRoadmapFormatter.formatMediumDate(LinearRoadmapFormatter.parseDate(milestone.targetDate))),
            ("Issues", "\(doneCount) / \(issues.count) completed"),
            ("Teams", project.teamKeys.isEmpty ? "--" : project.teamKeys.joined(separator: ", ")),
        ])

        if let desc = cleanedText(milestone.description) {
            sectionBlock("DESCRIPTION") {
                Text(desc)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if !issues.isEmpty {
            sectionBlock("ISSUES (\(issues.count))") {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(issues) { issue in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(issueStateColor(issue.stateCategory))
                                .frame(width: 7, height: 7)
                            Text(issue.identifier)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.inkTertiary)
                            Text(issue.title)
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                            Spacer()
                            Text(issue.stateName)
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.inkSecondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Issue Inspector

    @ViewBuilder
    private func issueBody(_ issue: LinearIssue, project: LinearProject, milestone: LinearMilestone?) -> some View {
        let activeSnapshot = store.linearRoadmap ?? snapshot
        let today = LinearRoadmapFormatter.utcToday()
        let span = LinearRoadmapFormatter.issueSpan(for: issue, today: today)
        let allById = LinearLanesFormatter.allIssuesById(in: activeSnapshot)
        let upstream = LinearLanesFormatter.resolveUpstreamIssues(for: issue, allIssuesById: allById)
        let downstream = LinearLanesFormatter.resolveDownstreamIssues(for: issue, allIssuesById: allById)
        let stage = LinearLanesFormatter.classifyIssueLaneStage(issue)
        let stagingKind = LinearLanesFormatter.getIssueStagingKind(issue)
        let happeningNow = LinearLanesFormatter.describeIssueHappeningNow(issue, allIssuesById: allById)
        let personalTeamKey = LinearLanesFormatter.personalTeamKey(in: activeSnapshot)
        let isPersonalWritable = LinearLanesFormatter.isPersonalWritable(issue, personalTeamKey: personalTeamKey)
        let isStagingBusy = store.stagingIssueId == issue.id

        // Plain-English "What's happening right now" header
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("WHAT'S HAPPENING RIGHT NOW")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                badge("Lane: \(stage.label)", color: palette.accent)
                if let stagingKind {
                    badge(stagingKind.label, color: stagingKind == .overnight ? palette.waiting : palette.voiceActive)
                }
            }

            Text(happeningNow)
                .font(.system(size: 13))
                .foregroundStyle(palette.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if let desc = cleanedText(issue.description) {
                Text(desc.count > 360 ? "\(desc.prefix(357))..." : desc)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

        // Personal-team Nightly Goal Staging Controls
        sectionBlock("STAGING PRIORITY") {
            if isPersonalWritable {
                VStack(alignment: .leading, spacing: 8) {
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
                                Task { _ = await store.stageLinearIssue(issueId: issue.id, action: action) }
                            } label: {
                                HStack(spacing: 6) {
                                    if isThisActionBusy {
                                        ProgressView().controlSize(.mini)
                                    } else if isCurrent {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 11))
                                    }
                                    Text(action.displayTitle)
                                        .font(.system(size: 11.5, weight: isCurrent ? .semibold : .medium))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .foregroundStyle(isCurrent ? .black : palette.inkPrimary)
                                .background(
                                    isCurrent ? palette.accent : palette.surfaceElevated,
                                    in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .strokeBorder(isCurrent ? palette.accent : palette.hairlineStrong, lineWidth: 1)
                                )
                            }
                            .buttonStyle(MacScalePressButtonStyle())
                            .disabled(isStagingBusy)
                        }
                    }

                    if let err = store.stagingError, store.stagingErrorIssueId == issue.id {
                        Text(err)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.blocked)
                    }
                }
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkTertiary)
                    Text("Read-only for team \(issue.teamKey.isEmpty ? "shared" : issue.teamKey). Staging is restricted to personal team issues.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkSecondary)
                }
            }
        }

        // Came Before (upstream dependencies)
        if !upstream.isEmpty {
            sectionBlock("CAME BEFORE (\(upstream.count))") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(upstream) { ref in
                        relatedIssueRow(ref: ref, snapshot: activeSnapshot, icon: "arrow.left.circle.fill", color: palette.waiting)
                    }
                }
            }
        }

        // Depends On This (downstream issues)
        if !downstream.isEmpty {
            sectionBlock("DEPENDS ON THIS (\(downstream.count))") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(downstream) { ref in
                        relatedIssueRow(ref: ref, snapshot: activeSnapshot, icon: "arrow.right.circle.fill", color: palette.voiceActive)
                    }
                }
            }
        }

        metadataGrid([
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
            ("Timeline Span", span.map {
                let range = LinearRoadmapFormatter.formatDateRange(span: $0)
                return $0.isInferred ? "\(range) (inferred)" : range
            } ?? "Unscheduled"),
        ])
    }

    @ViewBuilder
    private func relatedIssueRow(
        ref: LinearRelatedIssueRef,
        snapshot: LinearRoadmapSnapshot?,
        icon: String,
        color: Color
    ) -> some View {
        Button {
            guard let targetIssue = ref.issue, let snap = snapshot,
                  let proj = snap.projects.first(where: { $0.issues.contains(where: { $0.id == targetIssue.id }) })
            else { return }
            let ms = targetIssue.milestoneId.flatMap { mid in proj.milestones.first { $0.id == mid } }
            onSelectTarget(.issue(targetIssue, project: proj, milestone: ms))
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(color)
                if let targetIssue = ref.issue {
                    Text(targetIssue.identifier)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(color)
                    Text(targetIssue.title)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                    Spacer()
                    Text(targetIssue.stateName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.inkSecondary)
                } else {
                    Text(ref.id)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                    Spacer()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ref.issue == nil)
    }

    private var isPersonalWritableTarget: Bool {
        if case .issue(let issue, _, _) = liveTarget {
            let activeSnapshot = store.linearRoadmap ?? snapshot
            let personalTeamKey = LinearLanesFormatter.personalTeamKey(in: activeSnapshot)
            return LinearLanesFormatter.isPersonalWritable(issue, personalTeamKey: personalTeamKey)
        }
        return false
    }

    // MARK: - Helpers

    private var kindLabel: String {
        switch target {
        case .project: return "Project"
        case .milestone: return "Milestone"
        case .issue(let i, _, _): return i.identifier
        }
    }

    private var secondaryBadge: (text: String, color: Color)? {
        switch target {
        case .project(let p):
            return (p.stateCategory.displayLabel, projectStateColor(p.stateCategory))
        case .milestone(let m, _, _):
            if let d = LinearRoadmapFormatter.parseDate(m.targetDate) {
                return (LinearRoadmapFormatter.formatShortDate(d), palette.inkSecondary)
            }
            return nil
        case .issue(let i, _, _):
            let label = i.stateName.isEmpty ? i.stateType.capitalized : i.stateName
            return (label, issueStateColor(i.stateCategory))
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

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 7.5)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(color.opacity(0.32), lineWidth: 1))
    }

    private func metadataGrid(_ items: [(String, String)]) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(), alignment: .leading),
                GridItem(.flexible(), alignment: .leading),
            ],
            alignment: .leading,
            spacing: 10
        ) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, pair in
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(pair.0.uppercased())
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(palette.inkTertiary)
                    Text(pair.1)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
            }
        }
    }

    private func sectionBlock<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(palette.inkTertiary)
            content()
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        }
    }

    private func projectStateColor(_ state: LinearProjectStateCategory) -> Color {
        switch state {
        case .started: return palette.voiceActive
        case .completed: return palette.working
        case .paused: return palette.waiting
        case .canceled: return palette.inkTertiary
        case .planned, .backlog, .unknown: return palette.inkSecondary
        }
    }

    private func issueStateColor(_ state: LinearIssueStateCategory) -> Color {
        switch state {
        case .started: return palette.voiceActive
        case .completed: return palette.working
        case .triage: return palette.waiting
        case .canceled: return palette.inkTertiary
        case .unstarted, .backlog, .unknown: return palette.inkSecondary
        }
    }

    private func cleanedText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
