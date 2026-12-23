import Foundation

/// The Lanes of one roadmap under one filter, with every issue classified once and every level sorted once.
/// Which rows are open is not part of it, so a tap on a chevron only walks the finished tree (`rows`).
public struct LinearLanesModel: Sendable {
    /// Every project the filters keep, in display order. Goals Only leaves projects without a goal here but
    /// gives them no row.
    public let projects: [LinearProject]
    public let nightlySummary: LinearNightlyGoalsSummary
    public let expandableIds: LinearLaneExpandableIds
    private let lanes: [ProjectLane]

    public init(projects: [LinearProject] = [], goalsOnly: Bool = false) {
        self.projects = projects
        let itemsByProject = projects.map { $0.issues.map(Item.init) }
        nightlySummary = Self.nightlySummary(of: itemsByProject)

        var projectIds = Set<String>()
        var milestoneIds = Set<String>()
        var parentIssueIds = Set<String>()
        lanes = zip(projects, itemsByProject).compactMap { project, items in
            let visible = items.filter { $0.isVisible(goalsOnly: goalsOnly) }
            if goalsOnly && visible.isEmpty { return nil }

            let hasChildren = !project.milestones.isEmpty || !visible.isEmpty
            if hasChildren { projectIds.insert(project.id) }

            let visibleIds = Set(visible.map(\.issue.id))
            for case let parentId? in visible.map(\.issue.parentId) where visibleIds.contains(parentId) {
                parentIssueIds.insert(parentId)
            }

            let sections = Self.sections(of: project, visible: visible, goalsOnly: goalsOnly)
            for section in sections where !section.items.isEmpty {
                if let milestone = section.milestone { milestoneIds.insert(milestone.id) }
            }
            return ProjectLane(
                project: project,
                hasChildren: hasChildren,
                rollup: Self.rollup(of: visible),
                sections: sections
            )
        }
        expandableIds = LinearLaneExpandableIds(
            projectIds: projectIds,
            milestoneIds: milestoneIds,
            parentIssueIds: parentIssueIds
        )
    }

    public func rows(
        expandedProjects: Set<String>,
        expandedMilestones: Set<String>,
        expandedParents: Set<String>
    ) -> [LinearLaneRow] {
        var rows: [LinearLaneRow] = []

        func appendIssues(
            _ items: [Item],
            in section: Section,
            of project: LinearProject,
            depth: Int,
            visited: inout Set<String>
        ) {
            for item in items where visited.insert(item.issue.id).inserted {
                let children = section.childrenByParent[item.issue.id] ?? []
                let expanded = !children.isEmpty && expandedParents.contains(item.issue.id)
                rows.append(
                    .issue(
                        id: "issue:\(item.issue.id)",
                        depth: depth,
                        project: project,
                        milestoneId: section.isSyntheticOther ? nil : section.milestone?.id,
                        issue: item.issue,
                        stage: item.stage,
                        stagingKind: item.stagingKind,
                        isParent: !children.isEmpty,
                        expanded: expanded,
                        rollup: children.isEmpty ? nil : Self.rollup(of: [item] + section.descendants(of: item))
                    )
                )
                if expanded {
                    appendIssues(children, in: section, of: project, depth: depth + 1, visited: &visited)
                }
            }
        }

        for lane in lanes {
            let project = lane.project
            let projectExpanded = lane.hasChildren && expandedProjects.contains(project.id)
            rows.append(
                .project(
                    id: "project:\(project.id)",
                    project: project,
                    expanded: projectExpanded,
                    hasChildren: lane.hasChildren,
                    rollup: lane.rollup
                )
            )
            guard projectExpanded else { continue }

            for section in lane.sections {
                var visited = Set<String>()
                guard let milestone = section.milestone else {
                    appendIssues(section.topLevel, in: section, of: project, depth: 1, visited: &visited)
                    continue
                }
                let expanded = !section.items.isEmpty && expandedMilestones.contains(milestone.id)
                rows.append(
                    .milestone(
                        id: "milestone:\(milestone.id)",
                        project: project,
                        milestone: milestone,
                        isSyntheticOther: section.isSyntheticOther,
                        expanded: expanded,
                        hasChildren: !section.items.isEmpty,
                        rollup: section.rollup
                    )
                )
                if expanded {
                    appendIssues(section.topLevel, in: section, of: project, depth: 2, visited: &visited)
                }
            }
        }
        return rows
    }

    // MARK: - Tree

    /// One classified issue. A class, so that sorting moves references instead of whole issues.
    private final class Item: Sendable {
        let issue: LinearIssue
        let stage: LinearLaneStage
        let stagingKind: LinearIssueStagingKind?
        let isCanceled: Bool

        init(_ issue: LinearIssue) {
            self.issue = issue
            stage = LinearLanesFormatter.classifyIssueLaneStage(issue)
            stagingKind = LinearLanesFormatter.getIssueStagingKind(issue)
            isCanceled = issue.stateCategory == .canceled
        }

        func isVisible(goalsOnly: Bool) -> Bool {
            !isCanceled && (!goalsOnly || stagingKind == .overnight || stagingKind == .stretch)
        }

        /// Active work first, then goals, then urgency, then the issue number.
        static func precedes(_ a: Item, _ b: Item) -> Bool {
            let (stageA, stageB) = (a.stage.issueSortRank, b.stage.issueSortRank)
            if stageA != stageB { return stageA < stageB }

            let (goalA, goalB) = (goalRank(a.stagingKind), goalRank(b.stagingKind))
            if goalA != goalB { return goalA < goalB }

            let priorityA = a.issue.priority == 0 ? 9 : a.issue.priority
            let priorityB = b.issue.priority == 0 ? 9 : b.issue.priority
            if priorityA != priorityB { return priorityA < priorityB }

            return a.issue.identifier.localizedStandardCompare(b.issue.identifier) == .orderedAscending
        }

        private static func goalRank(_ kind: LinearIssueStagingKind?) -> Int {
            switch kind {
            case .overnight: return 0
            case .stretch: return 1
            case .stagedNext, .none: return 2
            }
        }
    }

    /// The issues under one milestone, under "Other issues", or (`milestone` nil) directly under a project
    /// that has no milestones.
    private struct Section: Sendable {
        let milestone: LinearMilestone?
        let isSyntheticOther: Bool
        let items: [Item]
        let rollup: LinearLaneRollup
        let topLevel: [Item]
        let childrenByParent: [String: [Item]]

        init(milestone: LinearMilestone?, isSyntheticOther: Bool = false, items: [Item]) {
            self.milestone = milestone
            self.isSyntheticOther = isSyntheticOther
            self.items = items
            rollup = LinearLanesModel.rollup(of: items)

            let ids = Set(items.map(\.issue.id))
            var topLevel: [Item] = []
            var childrenByParent: [String: [Item]] = [:]
            for item in items {
                if let parentId = item.issue.parentId, ids.contains(parentId) {
                    childrenByParent[parentId, default: []].append(item)
                } else {
                    topLevel.append(item)
                }
            }
            self.topLevel = topLevel.sorted(by: Item.precedes)
            self.childrenByParent = childrenByParent.mapValues { $0.sorted(by: Item.precedes) }
        }

        func descendants(of root: Item) -> [Item] {
            var seen: Set<String> = [root.issue.id]
            var found: [Item] = []
            func collect(_ parentId: String) {
                for child in childrenByParent[parentId] ?? [] where seen.insert(child.issue.id).inserted {
                    found.append(child)
                    collect(child.issue.id)
                }
            }
            collect(root.issue.id)
            return found
        }
    }

    private struct ProjectLane: Sendable {
        let project: LinearProject
        let hasChildren: Bool
        let rollup: LinearLaneRollup
        let sections: [Section]
    }

    private static func sections(of project: LinearProject, visible: [Item], goalsOnly: Bool) -> [Section] {
        guard !project.milestones.isEmpty else { return [Section(milestone: nil, items: visible)] }

        let milestoneIds = Set(project.milestones.map(\.id))
        let otherId = "\(project.id)::other"
        let itemsByMilestone = Dictionary(grouping: visible) { item in
            item.issue.milestoneId.flatMap { milestoneIds.contains($0) ? $0 : nil }
        }
        var sections = project.milestones.map { Section(milestone: $0, items: itemsByMilestone[$0.id] ?? []) }
        if goalsOnly {
            sections.removeAll(where: \.items.isEmpty)
        }
        if let others = itemsByMilestone[nil] {
            let milestone = LinearMilestone(id: otherId, name: "Other issues", description: nil, targetDate: nil, sortOrder: 999_999)
            sections.append(Section(milestone: milestone, isSyntheticOther: true, items: others))
        }
        return sections
    }

    // MARK: - Counts

    private static func rollup(of items: [Item]) -> LinearLaneRollup {
        var counts = LinearLaneStageCounts()
        for item in items { counts[item.stage] += 1 }
        return LinearLaneRollup(
            stageCounts: counts,
            total: items.count,
            done: counts.done,
            open: items.count - counts.done
        )
    }

    /// Counts an issue listed under several projects once.
    private static func nightlySummary(of itemsByProject: [[Item]]) -> LinearNightlyGoalsSummary {
        var seen = Set<String>()
        let items = itemsByProject.joined().filter { seen.insert($0.issue.id).inserted }.filter { !$0.isCanceled }
        let overnight = items.filter { $0.stagingKind == .overnight }
        let stretch = items.filter { $0.stagingKind == .stretch }
        return LinearNightlyGoalsSummary(
            overnightDone: overnight.filter { $0.stage == .done }.count,
            overnightTotal: overnight.count,
            stretchDone: stretch.filter { $0.stage == .done }.count,
            stretchTotal: stretch.count,
            stageTotals: rollup(of: items).stageCounts,
            totalIssues: items.count
        )
    }
}

/// Keeps the Lanes of the current roadmap and filter, so that a view body run for another reason (a chevron,
/// a loading flag) does not build them again.
@MainActor
public final class LinearLanesModelCache {
    private struct Key: Equatable {
        let roadmap: LinearRoadmapSnapshot?
        let scope: LinearRoadmapScopeFilter
        let status: LinearRoadmapStatusFilter
        let goalsOnly: Bool
        let today: Date
    }

    private var key: Key?
    private var model = LinearLanesModel()

    public init() {}

    public func model(
        roadmap: LinearRoadmapSnapshot?,
        scope: LinearRoadmapScopeFilter,
        status: LinearRoadmapStatusFilter,
        goalsOnly: Bool,
        today: Date = LinearRoadmapFormatter.utcToday()
    ) -> LinearLanesModel {
        // Cheap while the roadmap is unchanged: arrays that share their storage compare equal at once.
        let key = Key(roadmap: roadmap, scope: scope, status: status, goalsOnly: goalsOnly, today: today)
        guard key != self.key else { return model }
        self.key = key
        if let roadmap, roadmap.available {
            let projects = LinearRoadmapFormatter.filterProjects(from: roadmap, scope: scope, status: status, today: today)
            model = LinearLanesModel(projects: projects.map(\.project), goalsOnly: goalsOnly)
        } else {
            model = LinearLanesModel()
        }
        return model
    }
}
