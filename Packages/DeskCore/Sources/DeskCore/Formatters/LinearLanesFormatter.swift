import Foundation

// MARK: - Linear Lanes & Nightly Goal Staging (`desk-v2/packages/client-core/src/linearLanes.ts` parity)

public enum LinearLaneStage: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case backlog
    case staged
    case building
    case review
    case ready
    case done

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .backlog: return "Backlog"
        case .staged: return "Staged"
        case .building: return "Building"
        case .review: return "Review"
        case .ready: return "Ready"
        case .done: return "Done"
        }
    }

    public var columnIndex: Int {
        switch self {
        case .backlog: return 0
        case .staged: return 1
        case .building: return 2
        case .review: return 3
        case .ready: return 4
        case .done: return 5
        }
    }

    /// Sort priority matching `desk-v2` `compareLaneIssues` (active work first, done last).
    public var issueSortRank: Int {
        switch self {
        case .building: return 0
        case .review: return 1
        case .ready: return 2
        case .staged: return 3
        case .backlog: return 4
        case .done: return 5
        }
    }
}

public enum LinearIssueStagingKind: String, Equatable, Hashable, Sendable {
    case overnight
    case stretch
    case stagedNext = "staged_next"

    public var label: String {
        switch self {
        case .overnight: return "Overnight Goal"
        case .stretch: return "Stretch Goal"
        case .stagedNext: return "Staged Next"
        }
    }

    public var shortLabel: String {
        switch self {
        case .overnight: return "Overnight"
        case .stretch: return "Stretch"
        case .stagedNext: return "Staged"
        }
    }

    public var matchingAction: LinearStagingAction {
        switch self {
        case .overnight: return .overnightGoal
        case .stretch: return .stretchGoal
        case .stagedNext: return .stagedNext
        }
    }
}

public struct LinearLaneStageCounts: Equatable, Hashable, Sendable {
    public var backlog: Int
    public var staged: Int
    public var building: Int
    public var review: Int
    public var ready: Int
    public var done: Int

    public init(
        backlog: Int = 0,
        staged: Int = 0,
        building: Int = 0,
        review: Int = 0,
        ready: Int = 0,
        done: Int = 0
    ) {
        self.backlog = backlog
        self.staged = staged
        self.building = building
        self.review = review
        self.ready = ready
        self.done = done
    }

    public subscript(stage: LinearLaneStage) -> Int {
        get {
            switch stage {
            case .backlog: return backlog
            case .staged: return staged
            case .building: return building
            case .review: return review
            case .ready: return ready
            case .done: return done
            }
        }
        set {
            switch stage {
            case .backlog: backlog = newValue
            case .staged: staged = newValue
            case .building: building = newValue
            case .review: review = newValue
            case .ready: ready = newValue
            case .done: done = newValue
            }
        }
    }
}

public struct LinearLaneRollup: Equatable, Hashable, Sendable {
    public let stageCounts: LinearLaneStageCounts
    public let total: Int
    public let done: Int
    public let open: Int

    public init(stageCounts: LinearLaneStageCounts, total: Int, done: Int, open: Int) {
        self.stageCounts = stageCounts
        self.total = total
        self.done = done
        self.open = open
    }
}

public struct LinearNightlyGoalsSummary: Equatable, Hashable, Sendable {
    public let overnightDone: Int
    public let overnightTotal: Int
    public let stretchDone: Int
    public let stretchTotal: Int
    public let stageTotals: LinearLaneStageCounts
    public let totalIssues: Int

    public init(
        overnightDone: Int = 0,
        overnightTotal: Int = 0,
        stretchDone: Int = 0,
        stretchTotal: Int = 0,
        stageTotals: LinearLaneStageCounts = LinearLaneStageCounts(),
        totalIssues: Int = 0
    ) {
        self.overnightDone = overnightDone
        self.overnightTotal = overnightTotal
        self.stretchDone = stretchDone
        self.stretchTotal = stretchTotal
        self.stageTotals = stageTotals
        self.totalIssues = totalIssues
    }

    public var totalGoals: Int {
        overnightTotal + stretchTotal
    }

    public var completedGoals: Int {
        overnightDone + stretchDone
    }
}

public struct LinearRelatedIssueRef: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let issue: LinearIssue?
    public let label: String

    public init(id: String, issue: LinearIssue?, label: String) {
        self.id = id
        self.issue = issue
        self.label = label
    }
}

public struct LinearLaneExpandableIds: Equatable, Sendable {
    public let projectIds: Set<String>
    public let milestoneIds: Set<String>
    public let parentIssueIds: Set<String>

    public init(projectIds: Set<String>, milestoneIds: Set<String>, parentIssueIds: Set<String>) {
        self.projectIds = projectIds
        self.milestoneIds = milestoneIds
        self.parentIssueIds = parentIssueIds
    }
}

public enum LinearLaneRow: Identifiable, Equatable, Sendable {
    case project(
        id: String,
        project: LinearProject,
        expanded: Bool,
        hasChildren: Bool,
        rollup: LinearLaneRollup
    )
    case milestone(
        id: String,
        project: LinearProject,
        milestone: LinearMilestone,
        isSyntheticOther: Bool,
        expanded: Bool,
        hasChildren: Bool,
        rollup: LinearLaneRollup
    )
    case issue(
        id: String,
        depth: Int,
        project: LinearProject,
        milestoneId: String?,
        issue: LinearIssue,
        stage: LinearLaneStage,
        stagingKind: LinearIssueStagingKind?,
        isParent: Bool,
        expanded: Bool,
        rollup: LinearLaneRollup?
    )

    public var id: String {
        switch self {
        case .project(let id, _, _, _, _): return id
        case .milestone(let id, _, _, _, _, _, _): return id
        case .issue(let id, _, _, _, _, _, _, _, _, _): return id
        }
    }
}

public enum LinearLanesFormatter {
    private static let readyRegex = try? NSRegularExpression(pattern: #"\bready(?:\s+to\s+land)?\b"#, options: [.caseInsensitive])
    private static let verifiedRegex = try? NSRegularExpression(pattern: #"\bverified\b"#, options: [.caseInsensitive])
    private static let reviewRegex = try? NSRegularExpression(pattern: #"\b(?:in\s+)?review\b"#, options: [.caseInsensitive])
    private static let testingRegex = try? NSRegularExpression(pattern: #"\btesting\b"#, options: [.caseInsensitive])
    private static let qaRegex = try? NSRegularExpression(pattern: #"\bqa\b"#, options: [.caseInsensitive])

    /// Returns the configured personal writable Linear team key from the roadmap snapshot, if any.
    public static func personalTeamKey(in snapshot: LinearRoadmapSnapshot?) -> String? {
        guard let teams = snapshot?.teams else { return nil }
        for team in teams where team.isPersonal {
            let trimmed = team.key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    /// Returns `true` strictly for issues belonging to the configured personal Linear team
    /// (matching the server-side write guard).
    public static func isPersonalWritable(_ issue: LinearIssue, personalTeamKey: String?) -> Bool {
        guard let allowed = personalTeamKey?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased(),
            !allowed.isEmpty
        else {
            return false
        }
        let team = issue.teamKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let identifier = issue.identifier.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return team == allowed && (identifier.isEmpty || identifier.hasPrefix("\(allowed)-"))
    }

    public static func getIssueStagingKind(_ issue: LinearIssue) -> LinearIssueStagingKind? {
        let normalized = issue.labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if normalized.contains(where: { $0 == "overnight goal" || $0 == "overnight" || $0 == "nightly goal" }) {
            return .overnight
        }
        if normalized.contains(where: { $0 == "stretch goal" || $0 == "stretch" }) {
            return .stretch
        }
        if normalized.contains(where: { $0 == "staged next" || $0 == "staged" }) {
            return .stagedNext
        }
        return nil
    }

    public static func classifyIssueLaneStage(_ issue: LinearIssue) -> LinearLaneStage {
        let stateType = issue.stateType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stateName = issue.stateName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let labels = issue.labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        if stateType == "completed" || stateType == "canceled" || stateType == "cancelled" {
            return .done
        }

        if labels.contains("ready to land")
            || (stateType == "started" && (matches(readyRegex, stateName) || matches(verifiedRegex, stateName)))
        {
            return .ready
        }

        if labels.contains(where: { $0 == "in review" || $0 == "review" })
            || (stateType == "started" && (matches(reviewRegex, stateName) || matches(testingRegex, stateName) || matches(qaRegex, stateName)))
        {
            return .review
        }

        if stateType == "started" {
            return .building
        }

        let stagingKind = getIssueStagingKind(issue)
        if stateType == "unstarted" || stagingKind != nil {
            return .staged
        }

        return .backlog
    }

    public static func summarizeIssuesRollup(_ issues: [LinearIssue]) -> LinearLaneRollup {
        var counts = LinearLaneStageCounts()
        var done = 0
        var open = 0
        for issue in issues {
            let st = issue.stateType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if st == "canceled" || st == "cancelled" { continue }
            let stage = classifyIssueLaneStage(issue)
            counts[stage] += 1
            if stage == .done {
                done += 1
            } else {
                open += 1
            }
        }
        return LinearLaneRollup(stageCounts: counts, total: done + open, done: done, open: open)
    }

    public static func computeNightlyGoalsSummary(projects: [LinearProject]) -> LinearNightlyGoalsSummary {
        var stageTotals = LinearLaneStageCounts()
        var overnightDone = 0
        var overnightTotal = 0
        var stretchDone = 0
        var stretchTotal = 0
        var totalIssues = 0
        var seen = Set<String>()

        for proj in projects {
            for issue in proj.issues {
                guard seen.insert(issue.id).inserted else { continue }
                let st = issue.stateType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if st == "canceled" || st == "cancelled" { continue }
                let stage = classifyIssueLaneStage(issue)
                stageTotals[stage] += 1
                totalIssues += 1
                if let kind = getIssueStagingKind(issue) {
                    if kind == .overnight {
                        overnightTotal += 1
                        if stage == .done { overnightDone += 1 }
                    } else if kind == .stretch {
                        stretchTotal += 1
                        if stage == .done { stretchDone += 1 }
                    }
                }
            }
        }

        return LinearNightlyGoalsSummary(
            overnightDone: overnightDone,
            overnightTotal: overnightTotal,
            stretchDone: stretchDone,
            stretchTotal: stretchTotal,
            stageTotals: stageTotals,
            totalIssues: totalIssues
        )
    }

    public static func allIssuesById(in snapshot: LinearRoadmapSnapshot?) -> [String: LinearIssue] {
        guard let snapshot else { return [:] }
        var map: [String: LinearIssue] = [:]
        for project in snapshot.projects {
            for issue in project.issues {
                map[issue.id] = issue
            }
        }
        return map
    }

    public static func resolveUpstreamIssues(
        for issue: LinearIssue,
        allIssuesById: [String: LinearIssue]
    ) -> [LinearRelatedIssueRef] {
        var seen = Set<String>()
        return issue.blockedByIds.compactMap { id in
            guard !id.isEmpty, id != issue.id, seen.insert(id).inserted else { return nil }
            let match = allIssuesById[id]
            let label = match.map { "\($0.identifier): \($0.title)" } ?? id
            return LinearRelatedIssueRef(id: id, issue: match, label: label)
        }
    }

    public static func resolveDownstreamIssues(
        for issue: LinearIssue,
        allIssuesById: [String: LinearIssue]
    ) -> [LinearRelatedIssueRef] {
        var ids = Set<String>()
        for bid in issue.blocksIds where !bid.isEmpty && bid != issue.id {
            ids.insert(bid)
        }
        for candidate in allIssuesById.values where candidate.id != issue.id {
            if candidate.blockedByIds.contains(issue.id) {
                ids.insert(candidate.id)
            }
        }
        return ids.sorted().map { id in
            let match = allIssuesById[id]
            let label = match.map { "\($0.identifier): \($0.title)" } ?? id
            return LinearRelatedIssueRef(id: id, issue: match, label: label)
        }
    }

    public static func describeIssueHappeningNow(
        _ issue: LinearIssue,
        allIssuesById: [String: LinearIssue]
    ) -> String {
        let stage = classifyIssueLaneStage(issue)
        let stagingKind = getIssueStagingKind(issue)
        let st = issue.stateType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if st == "canceled" || st == "cancelled" {
            return "Canceled in Linear. No active work is planned."
        }
        if stage == .done {
            return "Completed in Linear. Work on this item is finished."
        }

        let openBlockers = issue.blockedByIds.filter { id in
            guard let blocker = allIssuesById[id] else { return true }
            let bt = blocker.stateType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return bt != "completed" && bt != "canceled" && bt != "cancelled"
        }

        if !openBlockers.isEmpty && (stage == .backlog || stage == .staged) {
            return "Waiting on \(openBlockers.count) upstream \(openBlockers.count == 1 ? "dependency" : "dependencies") before work can start."
        }
        if stage == .ready {
            return "Ready to land. Implementation and checks are done; waiting for final ship or merge."
        }
        if stage == .review {
            return "In review and verification right now before landing."
        }
        if stage == .building {
            if let assignee = issue.assigneeName, !assignee.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Actively being built right now (\(assignee))."
            }
            return "Actively being built right now."
        }
        if stagingKind == .overnight {
            return "Priority-staged as an Overnight Goal and queued for the next open build slot."
        }
        if stagingKind == .stretch {
            return "Staged as a Stretch Goal to pick up after overnight priorities clear."
        }
        if stage == .staged {
            return "Staged next in Todo and ready to be picked up."
        }
        return "Sitting in backlog and not yet staged for active execution."
    }

    public static func collectLaneExpandableIds(
        projects: [LinearProject],
        goalsOnly: Bool = false
    ) -> LinearLaneExpandableIds {
        var projectIds = Set<String>()
        var milestoneIds = Set<String>()
        var parentIssueIds = Set<String>()

        for proj in projects {
            let visibleIssues = proj.issues.filter { isIssueVisibleInLanes($0, goalsOnly: goalsOnly) }
            if goalsOnly && visibleIssues.isEmpty { continue }

            let hasChildren = goalsOnly ? !visibleIssues.isEmpty : (!proj.milestones.isEmpty || !visibleIssues.isEmpty)
            if hasChildren { projectIds.insert(proj.id) }

            let visibleIdSet = Set(visibleIssues.map(\.id))
            for iss in visibleIssues {
                if let pid = iss.parentId, visibleIdSet.contains(pid) {
                    parentIssueIds.insert(pid)
                }
            }

            let msIdSet = Set(proj.milestones.map(\.id))
            for ms in proj.milestones {
                if visibleIssues.contains(where: { $0.milestoneId == ms.id }) {
                    milestoneIds.insert(ms.id)
                }
            }
            if !proj.milestones.isEmpty {
                let hasOther = visibleIssues.contains { iss in
                    guard let mid = iss.milestoneId else { return true }
                    return !msIdSet.contains(mid)
                }
                if hasOther {
                    milestoneIds.insert("\(proj.id)::other")
                }
            }
        }

        return LinearLaneExpandableIds(
            projectIds: projectIds,
            milestoneIds: milestoneIds,
            parentIssueIds: parentIssueIds
        )
    }

    public static func buildLaneTreeRows(
        projects: [LinearProject],
        expandedProjects: Set<String>,
        expandedMilestones: Set<String>,
        expandedParents: Set<String>,
        goalsOnly: Bool = false
    ) -> [LinearLaneRow] {
        var rows: [LinearLaneRow] = []

        func appendIssueHierarchy(
            proj: LinearProject,
            milestoneId: String?,
            scopedIssues: [LinearIssue],
            baseDepth: Int
        ) {
            let scopedIds = Set(scopedIssues.map(\.id))
            var childrenByParent: [String: [LinearIssue]] = [:]
            var topLevel: [LinearIssue] = []

            for iss in scopedIssues {
                if let pid = iss.parentId, scopedIds.contains(pid) {
                    childrenByParent[pid, default: []].append(iss)
                } else {
                    topLevel.append(iss)
                }
            }

            func collectAllDescendants(_ rootId: String, seen: inout Set<String>) -> [LinearIssue] {
                var out: [LinearIssue] = []
                let kids = (childrenByParent[rootId] ?? []).sorted(by: compareLaneIssues)
                for kid in kids {
                    guard seen.insert(kid.id).inserted else { continue }
                    out.append(kid)
                    out.append(contentsOf: collectAllDescendants(kid.id, seen: &seen))
                }
                return out
            }

            func visitIssue(_ iss: LinearIssue, depth: Int, visited: inout Set<String>) {
                guard visited.insert(iss.id).inserted else { return }
                let directChildren = (childrenByParent[iss.id] ?? []).sorted(by: compareLaneIssues)
                let isParent = !directChildren.isEmpty
                let rollup: LinearLaneRollup?
                if isParent {
                    var descSeen: Set<String> = [iss.id]
                    let allDescendants = collectAllDescendants(iss.id, seen: &descSeen)
                    rollup = summarizeIssuesRollup([iss] + allDescendants)
                } else {
                    rollup = nil
                }
                let expanded = isParent && expandedParents.contains(iss.id)
                rows.append(
                    .issue(
                        id: "issue:\(iss.id)",
                        depth: depth,
                        project: proj,
                        milestoneId: milestoneId,
                        issue: iss,
                        stage: classifyIssueLaneStage(iss),
                        stagingKind: getIssueStagingKind(iss),
                        isParent: isParent,
                        expanded: expanded,
                        rollup: rollup
                    )
                )
                if expanded {
                    for child in directChildren {
                        visitIssue(child, depth: depth + 1, visited: &visited)
                    }
                }
            }

            var visited = Set<String>()
            for iss in topLevel.sorted(by: compareLaneIssues) {
                visitIssue(iss, depth: baseDepth, visited: &visited)
            }
        }

        for proj in projects {
            let activeIssues = proj.issues.filter { isIssueVisibleInLanes($0, goalsOnly: goalsOnly) }
            if goalsOnly && activeIssues.isEmpty { continue }

            let projRollup = summarizeIssuesRollup(activeIssues)
            let hasChildren = goalsOnly ? !activeIssues.isEmpty : (!proj.milestones.isEmpty || !activeIssues.isEmpty)
            let projExpanded = hasChildren && expandedProjects.contains(proj.id)

            rows.append(
                .project(
                    id: "project:\(proj.id)",
                    project: proj,
                    expanded: projExpanded,
                    hasChildren: hasChildren,
                    rollup: projRollup
                )
            )
            guard projExpanded else { continue }

            if proj.milestones.isEmpty {
                appendIssueHierarchy(proj: proj, milestoneId: nil, scopedIssues: activeIssues, baseDepth: 1)
                continue
            }

            let milestoneIds = Set(proj.milestones.map(\.id))
            for ms in proj.milestones {
                let msIssues = activeIssues.filter { $0.milestoneId == ms.id }
                if goalsOnly && msIssues.isEmpty { continue }
                let msExpanded = !msIssues.isEmpty && expandedMilestones.contains(ms.id)
                rows.append(
                    .milestone(
                        id: "milestone:\(ms.id)",
                        project: proj,
                        milestone: ms,
                        isSyntheticOther: false,
                        expanded: msExpanded,
                        hasChildren: !msIssues.isEmpty,
                        rollup: summarizeIssuesRollup(msIssues)
                    )
                )
                if msExpanded {
                    appendIssueHierarchy(proj: proj, milestoneId: ms.id, scopedIssues: msIssues, baseDepth: 2)
                }
            }

            let otherIssues = activeIssues.filter { iss in
                guard let mid = iss.milestoneId else { return true }
                return !milestoneIds.contains(mid)
            }
            if !otherIssues.isEmpty {
                let syntheticId = "\(proj.id)::other"
                let otherExpanded = expandedMilestones.contains(syntheticId)
                let syntheticMs = LinearMilestone(
                    id: syntheticId,
                    name: "Other issues",
                    description: nil,
                    targetDate: nil,
                    sortOrder: 999_999
                )
                rows.append(
                    .milestone(
                        id: "milestone:\(syntheticId)",
                        project: proj,
                        milestone: syntheticMs,
                        isSyntheticOther: true,
                        expanded: otherExpanded,
                        hasChildren: true,
                        rollup: summarizeIssuesRollup(otherIssues)
                    )
                )
                if otherExpanded {
                    appendIssueHierarchy(proj: proj, milestoneId: nil, scopedIssues: otherIssues, baseDepth: 2)
                }
            }
        }

        return rows
    }

    // MARK: - Private Helpers

    private static func isIssueVisibleInLanes(_ issue: LinearIssue, goalsOnly: Bool) -> Bool {
        let st = issue.stateType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if st == "canceled" || st == "cancelled" { return false }
        guard goalsOnly else { return true }
        let kind = getIssueStagingKind(issue)
        return kind == .overnight || kind == .stretch
    }

    private static func compareLaneIssues(_ a: LinearIssue, _ b: LinearIssue) -> Bool {
        let sa = classifyIssueLaneStage(a).issueSortRank
        let sb = classifyIssueLaneStage(b).issueSortRank
        if sa != sb { return sa < sb }

        let ga = stagingSortRank(getIssueStagingKind(a))
        let gb = stagingSortRank(getIssueStagingKind(b))
        if ga != gb { return ga < gb }

        let pa = a.priority == 0 ? 9 : a.priority
        let pb = b.priority == 0 ? 9 : b.priority
        if pa != pb { return pa < pb }

        return a.identifier.localizedStandardCompare(b.identifier) == .orderedAscending
    }

    private static func stagingSortRank(_ kind: LinearIssueStagingKind?) -> Int {
        switch kind {
        case .overnight: return 0
        case .stretch: return 1
        case .stagedNext, .none: return 2
        }
    }

    private static func matches(_ regex: NSRegularExpression?, _ text: String) -> Bool {
        guard let regex else { return false }
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }
}
