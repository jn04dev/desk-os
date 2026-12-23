import Foundation
import Testing
@testable import DeskCore

/// The Lanes model and the integer date reader replaced code that rebuilt and re-parsed everything on every
/// tap. These tests hold them to exactly what that code returned, over random and deliberately odd roadmaps.
@Suite("Roadmap Lanes match the previous implementation")
struct RoadmapLanesEquivalenceTests {
    @Test("LinearLanesModel gives the same summary, expandable ids and rows")
    func modelMatchesPreviousRows() {
        var random = SeededRandom(seed: 7)
        for _ in 0..<60 {
            let projects = RandomRoadmap.projects(using: &random)
            for goalsOnly in [false, true] {
                let model = LinearLanesModel(projects: projects, goalsOnly: goalsOnly)
                let ids = PreviousLanes.collectLaneExpandableIds(projects: projects, goalsOnly: goalsOnly)
                #expect(model.nightlySummary == PreviousLanes.computeNightlyGoalsSummary(projects: projects))
                #expect(model.expandableIds == ids)

                let someProjects = ids.projectIds.filter { _ in Bool.random(using: &random) }
                let someMilestones = ids.milestoneIds.filter { _ in Bool.random(using: &random) }
                let someParents = ids.parentIssueIds.filter { _ in Bool.random(using: &random) }
                for (openProjects, openMilestones, openParents) in [
                    ([], [], []),
                    (ids.projectIds, ids.milestoneIds, ids.parentIssueIds),
                    (someProjects, someMilestones, someParents),
                ] as [(Set<String>, Set<String>, Set<String>)] {
                    let rows = model.rows(
                        expandedProjects: openProjects,
                        expandedMilestones: openMilestones,
                        expandedParents: openParents
                    )
                    let previous = PreviousLanes.buildLaneTreeRows(
                        projects: projects,
                        expandedProjects: openProjects,
                        expandedMilestones: openMilestones,
                        expandedParents: openParents,
                        goalsOnly: goalsOnly
                    )
                    #expect(rows == previous)
                }
            }
        }
    }

    /// A trailing space keeps a date away from the integer reader, so the padded text shows what Foundation
    /// makes of it.
    @Test("parseDate reads every date the way Foundation does")
    func parseDateMatchesFoundation() {
        var random = SeededRandom(seed: 11)
        var texts = RandomRoadmap.oddDates
        for _ in 0..<1500 {
            let day = String(
                format: "%04d-%02d-%02d",
                Int.random(in: 1590...2410, using: &random),
                Int.random(in: 0...13, using: &random),
                Int.random(in: 0...32, using: &random)
            )
            let time = String(
                format: "T%02d:%02d:%02d",
                Int.random(in: 0...25, using: &random),
                Int.random(in: 0...61, using: &random),
                Int.random(in: 0...61, using: &random)
            )
            texts += [day, day + time + "Z", day + time + ".123Z"]
            texts.append(day + time + ["+02:00", "-0530", ".5Z", ".123456Z", "z", ""].randomElement(using: &random)!)
        }
        for text in texts {
            #expect(LinearRoadmapFormatter.parseDate(text) == LinearRoadmapFormatter.parseDate(text + " "), "\(text)")
        }
    }

    @Test("Project order and spans do not depend on which date reader ran")
    func projectOrderMatchesFoundationDates() {
        var random = SeededRandom(seed: 23)
        let today = LinearRoadmapFormatter.parseDate("2026-12-02")!
        for _ in 0..<20 {
            let projects = RandomRoadmap.projects(using: &random)
            let roadmap = LinearRoadmapSnapshot(available: true, projects: projects)
            let padded = LinearRoadmapSnapshot(available: true, projects: projects.map(RandomRoadmap.paddingDates))
            for scope in [LinearRoadmapScopeFilter.myWork, .allLinear, .team("OPS")] {
                for status in LinearRoadmapStatusFilter.allCases {
                    let kept = LinearRoadmapFormatter.filterProjects(from: roadmap, scope: scope, status: status, today: today)
                    let expected = LinearRoadmapFormatter.filterProjects(from: padded, scope: scope, status: status, today: today)
                    #expect(kept.map(\.id) == expected.map(\.id))
                    #expect(kept.map(\.span) == expected.map(\.span))
                }
            }
        }
    }

    @MainActor
    @Test("The cached Lanes follow the roadmap, the filters and the day")
    func cacheFollowsItsInputs() {
        let goal = LinearIssue(id: "i1", identifier: "PER-1", title: "Goal", isMine: true, labels: ["Overnight Goal"])
        let plain = LinearIssue(id: "i2", identifier: "PER-2", title: "Plain", startedAt: "2026-12-01")
        func project(_ id: String, _ issue: LinearIssue, start: String? = nil) -> LinearProject {
            LinearProject(id: id, name: id, state: "started", startDate: start, targetDate: nil, issues: [issue])
        }
        let day = LinearRoadmapFormatter.parseDate("2026-12-02")!
        let roadmap = LinearRoadmapSnapshot(available: true, projects: [project("goal", goal), project("plain", plain)])
        let cache = LinearLanesModelCache()

        func ids(_ roadmap: LinearRoadmapSnapshot?, _ scope: LinearRoadmapScopeFilter = .allLinear, goalsOnly: Bool = false, today: Date? = nil) -> [String] {
            cache.model(roadmap: roadmap, scope: scope, status: .active, goalsOnly: goalsOnly, today: today ?? day)
                .rows(expandedProjects: [], expandedMilestones: [], expandedParents: []).map(\.id)
        }
        #expect(ids(roadmap) == ["project:plain", "project:goal"])
        #expect(ids(roadmap, .myWork) == ["project:goal"])
        #expect(ids(roadmap, goalsOnly: true) == ["project:goal"])

        // Staging an issue replaces the snapshot with a patched copy.
        let staged = LinearIssue(id: "i2", identifier: "PER-2", title: "Plain", startedAt: "2026-12-01", labels: ["Stretch Goal"])
        let patched = LinearRoadmapSnapshot(available: true, projects: [project("goal", goal), project("plain", staged)])
        #expect(ids(patched, goalsOnly: true) == ["project:plain", "project:goal"])

        // "plain" is inferred to run until today, so its place next to a project with an equal start can change.
        let twin = LinearProject(id: "twin", name: "a", state: "started", startDate: "2026-12-01", targetDate: "2026-12-05")
        let pair = LinearRoadmapSnapshot(available: true, projects: [project("plain", plain), twin])
        #expect(ids(pair) == ["project:plain", "project:twin"])
        #expect(ids(pair, today: LinearRoadmapFormatter.parseDate("2026-12-20")) == ["project:twin", "project:plain"])

        #expect(ids(nil).isEmpty)
        #expect(ids(LinearRoadmapSnapshot(available: false, projects: roadmap.projects)).isEmpty)
    }
}

private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Small roadmaps where ids, names and dates collide on purpose: parents missing, in another milestone, or
/// in a loop, issues repeated within and across projects, unknown milestones, dates of every kind.
private enum RandomRoadmap {
    static let oddDates = [
        "", " ", "2026-02-31", "2026-02-31T10:00:00.000Z", "2024-02-29", "2023-02-29", "2100-02-29T00:00:00Z",
        "2026-12-31T23:59:59.999Z", "2026-12-31T23:59:59.999-08:00", "2027-01-01T00:30:00+02:00", "2026-12-01T24:00:00Z",
        "2026-12-01T10:00Z", "2026-12-01 10:00:00Z", "2026-12-01T10:00:00", "2026/12/01", "26-12-01", "2026-1-5",
        "20261201", "0000-00-00", "+026-12-01", "2026-12-0a", "\u{0662}026-12-01", "not a date", "2026-12-01T10:00:00.12Z",
    ]

    static func projects(using random: inout SeededRandom) -> [LinearProject] {
        (0..<Int.random(in: 0...6, using: &random)).map { project(number: $0, using: &random) }
    }

    private static func project(number: Int, using random: inout SeededRandom) -> LinearProject {
        let milestoneCount = [0, 0, 1, 3].randomElement(using: &random)!
        let milestones = (0..<milestoneCount).map { index in
            LinearMilestone(id: "m\(number)-\(index)", name: "M\(index)", targetDate: date(using: &random), sortOrder: Double(index % 2))
        }
        let issueCount = Int.random(in: 0...14, using: &random)
        return LinearProject(
            id: "p\(number)",
            name: ["Desk", "desk", "Ops \(number)"].randomElement(using: &random)!,
            state: ["started", "planned", "completed", "canceled"].randomElement(using: &random)!,
            startDate: date(using: &random),
            targetDate: date(using: &random),
            teamKeys: [["PER"], ["OPS"], ["PER", "OPS"]].randomElement(using: &random)!,
            isMine: Bool.random(using: &random),
            milestones: milestones,
            issues: (0..<issueCount).map { _ in issue(project: number, count: issueCount, milestones: milestones, using: &random) }
        )
    }

    private static func issue(
        project: Int,
        count: Int,
        milestones: [LinearMilestone],
        using random: inout SeededRandom
    ) -> LinearIssue {
        let (type, name) = [
            ("started", "In Progress"), ("started", "In Review"), ("started", "Ready to land"), ("started", "QA"),
            ("Started ", " Testing"), ("started", "Preview"), ("unstarted", "Todo"), ("backlog", "Backlog"), ("triage", "Triage"),
            ("completed", "Done"), ("canceled", "Canceled"), ("Cancelled", "Dropped"), ("", ""),
        ].randomElement(using: &random)!
        // Drawing ids from a small range repeats some and closes some parent loops.
        let id = { (random: inout SeededRandom) in "i\(Int.random(in: 0...1, using: &random) + project)-\(Int.random(in: 0...count, using: &random))" }
        return LinearIssue(
            id: id(&random),
            identifier: "PER-\(Int.random(in: 1...30, using: &random))",
            title: "Issue",
            teamKey: ["PER", "ops"].randomElement(using: &random)!,
            stateName: name,
            stateType: type,
            priority: Int.random(in: 0...4, using: &random),
            isMine: Bool.random(using: &random),
            milestoneId: (milestones.map { $0.id as String? } + [nil, "unknown"]).randomElement(using: &random)!,
            parentId: Bool.random(using: &random) ? id(&random) : nil,
            createdAt: date(using: &random),
            startedAt: date(using: &random),
            completedAt: date(using: &random),
            dueDate: date(using: &random),
            cycleStartsAt: date(using: &random),
            cycleEndsAt: date(using: &random),
            labels: [[], ["Overnight Goal"], [" stretch "], ["staged next", "bug"], ["In Review"], ["ready to land"]]
                .randomElement(using: &random)!
        )
    }

    private static func date(using random: inout SeededRandom) -> String? {
        switch Int.random(in: 0...9, using: &random) {
        case 0...4: return nil
        case 5: return oddDates.randomElement(using: &random)
        case 6: return String(format: "2026-12-%02d", Int.random(in: 1...31, using: &random))
        case 7: return String(format: "2026-11-%02dT23:30:00-07:00", Int.random(in: 1...30, using: &random))
        default: return String(format: "2026-%02d-15T10:20:30.456Z", Int.random(in: 1...12, using: &random))
        }
    }

    static func paddingDates(_ project: LinearProject) -> LinearProject {
        func pad(_ date: String?) -> String? { date.map { $0 + " " } }
        return LinearProject(
            id: project.id, name: project.name, state: project.state,
            startDate: pad(project.startDate), targetDate: pad(project.targetDate),
            teamKeys: project.teamKeys, isMine: project.isMine,
            milestones: project.milestones.map {
                LinearMilestone(id: $0.id, name: $0.name, targetDate: pad($0.targetDate), sortOrder: $0.sortOrder)
            },
            issues: project.issues.map {
                LinearIssue(
                    id: $0.id, identifier: $0.identifier, title: $0.title, teamKey: $0.teamKey, stateType: $0.stateType,
                    isMine: $0.isMine, createdAt: pad($0.createdAt), startedAt: pad($0.startedAt),
                    completedAt: pad($0.completedAt), dueDate: pad($0.dueDate),
                    cycleStartsAt: pad($0.cycleStartsAt), cycleEndsAt: pad($0.cycleEndsAt)
                )
            }
        )
    }
}

/// The Lanes code as it was before `LinearLanesModel`, kept only as the reference for these tests.
private enum PreviousLanes {
    static func summarizeIssuesRollup(_ issues: [LinearIssue]) -> LinearLaneRollup {
        var counts = LinearLaneStageCounts()
        var done = 0
        var open = 0
        for issue in issues {
            let st = issue.stateType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if st == "canceled" || st == "cancelled" { continue }
            let stage = LinearLanesFormatter.classifyIssueLaneStage(issue)
            counts[stage] += 1
            if stage == .done {
                done += 1
            } else {
                open += 1
            }
        }
        return LinearLaneRollup(stageCounts: counts, total: done + open, done: done, open: open)
    }

    static func computeNightlyGoalsSummary(projects: [LinearProject]) -> LinearNightlyGoalsSummary {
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
                let stage = LinearLanesFormatter.classifyIssueLaneStage(issue)
                stageTotals[stage] += 1
                totalIssues += 1
                if let kind = LinearLanesFormatter.getIssueStagingKind(issue) {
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

    static func collectLaneExpandableIds(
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

    static func buildLaneTreeRows(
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
                        stage: LinearLanesFormatter.classifyIssueLaneStage(iss),
                        stagingKind: LinearLanesFormatter.getIssueStagingKind(iss),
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

    private static func isIssueVisibleInLanes(_ issue: LinearIssue, goalsOnly: Bool) -> Bool {
        let st = issue.stateType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if st == "canceled" || st == "cancelled" { return false }
        guard goalsOnly else { return true }
        let kind = LinearLanesFormatter.getIssueStagingKind(issue)
        return kind == .overnight || kind == .stretch
    }

    private static func compareLaneIssues(_ a: LinearIssue, _ b: LinearIssue) -> Bool {
        let sa = LinearLanesFormatter.classifyIssueLaneStage(a).issueSortRank
        let sb = LinearLanesFormatter.classifyIssueLaneStage(b).issueSortRank
        if sa != sb { return sa < sb }

        let ga = stagingSortRank(LinearLanesFormatter.getIssueStagingKind(a))
        let gb = stagingSortRank(LinearLanesFormatter.getIssueStagingKind(b))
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
}
