import Foundation

// MARK: - Frozen Linear Roadmap Contract (`GET /api/linear/roadmap`, `POST /api/linear/refresh`)

public struct LinearViewer: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    enum CodingKeys: String, CodingKey {
        case id, name
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

public struct LinearTeam: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let key: String
    public let name: String
    public let isPersonal: Bool

    public init(id: String, key: String, name: String, isPersonal: Bool = false) {
        self.id = id
        self.key = key
        self.name = name
        self.isPersonal = isPersonal
    }

    enum CodingKeys: String, CodingKey {
        case id, key, name, isPersonal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        key = try c.decode(String.self, forKey: .key)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? key
        isPersonal = try c.decodeIfPresent(Bool.self, forKey: .isPersonal) ?? false
    }
}

public struct LinearMilestone: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let description: String?
    public let targetDate: String?
    public let sortOrder: Double

    public init(
        id: String,
        name: String,
        description: String? = nil,
        targetDate: String? = nil,
        sortOrder: Double = 0
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.targetDate = targetDate
        self.sortOrder = sortOrder
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, targetDate, sortOrder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Milestone"
        description = try c.decodeIfPresent(String.self, forKey: .description)
        targetDate = try c.decodeIfPresent(String.self, forKey: .targetDate)
        sortOrder = try c.decodeIfPresent(Double.self, forKey: .sortOrder) ?? 0
    }
}

public enum LinearIssueStateCategory: String, Equatable, Hashable, Sendable {
    case triage
    case backlog
    case unstarted
    case started
    case completed
    case canceled
    case unknown

    public init(rawStateType: String) {
        switch rawStateType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "triage": self = .triage
        case "backlog": self = .backlog
        case "unstarted": self = .unstarted
        case "started": self = .started
        case "completed": self = .completed
        case "canceled", "cancelled": self = .canceled
        default: self = .unknown
        }
    }

    public var isFinished: Bool {
        self == .completed || self == .canceled
    }

    public var sortRank: Int {
        switch self {
        case .started: return 0
        case .unstarted: return 1
        case .triage: return 2
        case .backlog: return 3
        case .unknown: return 4
        case .completed: return 5
        case .canceled: return 6
        }
    }
}

public struct LinearIssue: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let identifier: String
    public let title: String
    public let url: String?
    public let teamKey: String
    public let stateName: String
    public let stateType: String
    public let priority: Int
    public let priorityLabel: String
    public let assigneeId: String?
    public let assigneeName: String?
    public let isMine: Bool
    public let milestoneId: String?
    public let parentId: String?
    public let createdAt: String?
    public let startedAt: String?
    public let completedAt: String?
    public let dueDate: String?
    public let cycleStartsAt: String?
    public let cycleEndsAt: String?
    public let blockedByIds: [String]
    public let blocksIds: [String]
    public let labels: [String]
    public let description: String?

    public var stateCategory: LinearIssueStateCategory {
        LinearIssueStateCategory(rawStateType: stateType)
    }

    public init(
        id: String,
        identifier: String,
        title: String,
        url: String? = nil,
        teamKey: String = "",
        stateName: String = "",
        stateType: String = "unstarted",
        priority: Int = 0,
        priorityLabel: String = "No priority",
        assigneeId: String? = nil,
        assigneeName: String? = nil,
        isMine: Bool = false,
        milestoneId: String? = nil,
        parentId: String? = nil,
        createdAt: String? = nil,
        startedAt: String? = nil,
        completedAt: String? = nil,
        dueDate: String? = nil,
        cycleStartsAt: String? = nil,
        cycleEndsAt: String? = nil,
        blockedByIds: [String] = [],
        blocksIds: [String] = [],
        labels: [String] = [],
        description: String? = nil
    ) {
        self.id = id
        self.identifier = identifier
        self.title = title
        self.url = url
        self.teamKey = teamKey
        self.stateName = stateName
        self.stateType = stateType
        self.priority = priority
        self.priorityLabel = priorityLabel
        self.assigneeId = assigneeId
        self.assigneeName = assigneeName
        self.isMine = isMine
        self.milestoneId = milestoneId
        self.parentId = parentId
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.dueDate = dueDate
        self.cycleStartsAt = cycleStartsAt
        self.cycleEndsAt = cycleEndsAt
        self.blockedByIds = blockedByIds
        self.blocksIds = blocksIds
        self.labels = labels
        self.description = description
    }

    enum CodingKeys: String, CodingKey {
        case id, identifier, title, url, teamKey, stateName, stateType
        case priority, priorityLabel, assigneeId, assigneeName, isMine
        case milestoneId, parentId, createdAt, startedAt, completedAt
        case dueDate, cycleStartsAt, cycleEndsAt, blockedByIds
        case blocksIds, labels, description
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        identifier = try c.decodeIfPresent(String.self, forKey: .identifier) ?? id
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url)
        teamKey = try c.decodeIfPresent(String.self, forKey: .teamKey) ?? ""
        stateName = try c.decodeIfPresent(String.self, forKey: .stateName) ?? ""
        stateType = try c.decodeIfPresent(String.self, forKey: .stateType) ?? "unstarted"
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        priorityLabel = try c.decodeIfPresent(String.self, forKey: .priorityLabel) ?? ""
        assigneeId = try c.decodeIfPresent(String.self, forKey: .assigneeId)
        assigneeName = try c.decodeIfPresent(String.self, forKey: .assigneeName)
        isMine = try c.decodeIfPresent(Bool.self, forKey: .isMine) ?? false
        milestoneId = try c.decodeIfPresent(String.self, forKey: .milestoneId)
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        startedAt = try c.decodeIfPresent(String.self, forKey: .startedAt)
        completedAt = try c.decodeIfPresent(String.self, forKey: .completedAt)
        dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate)
        cycleStartsAt = try c.decodeIfPresent(String.self, forKey: .cycleStartsAt)
        cycleEndsAt = try c.decodeIfPresent(String.self, forKey: .cycleEndsAt)
        blockedByIds = try c.decodeIfPresent([String].self, forKey: .blockedByIds) ?? []
        blocksIds = try c.decodeIfPresent([String].self, forKey: .blocksIds) ?? []
        labels = try c.decodeIfPresent([String].self, forKey: .labels) ?? []
        description = try c.decodeIfPresent(String.self, forKey: .description)
    }

    public func updatingStaging(stateName: String?, stateType: String?, labels: [String]?) -> LinearIssue {
        LinearIssue(
            id: id,
            identifier: identifier,
            title: title,
            url: url,
            teamKey: teamKey,
            stateName: stateName ?? self.stateName,
            stateType: stateType ?? self.stateType,
            priority: priority,
            priorityLabel: priorityLabel,
            assigneeId: assigneeId,
            assigneeName: assigneeName,
            isMine: isMine,
            milestoneId: milestoneId,
            parentId: parentId,
            createdAt: createdAt,
            startedAt: startedAt,
            completedAt: completedAt,
            dueDate: dueDate,
            cycleStartsAt: cycleStartsAt,
            cycleEndsAt: cycleEndsAt,
            blockedByIds: blockedByIds,
            blocksIds: blocksIds,
            labels: labels ?? self.labels,
            description: description
        )
    }
}

public enum LinearStagingAction: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case overnightGoal = "overnight_goal"
    case stretchGoal = "stretch_goal"
    case stagedNext = "staged_next"
    case backlog = "backlog"

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .overnightGoal: return "Overnight Goal"
        case .stretchGoal: return "Stretch Goal"
        case .stagedNext: return "Staged Next"
        case .backlog: return "Back to Backlog"
        }
    }
}

public struct LinearStageIssueRequest: Codable, Equatable, Sendable {
    public let action: LinearStagingAction

    public init(action: LinearStagingAction) {
        self.action = action
    }
}

public struct LinearStageIssueResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let issueId: String?
    public let identifier: String?
    public let teamKey: String?
    public let action: LinearStagingAction?
    public let stateName: String?
    public let stateType: String?
    public let labels: [String]?
    public let error: String?

    public init(
        ok: Bool,
        issueId: String? = nil,
        identifier: String? = nil,
        teamKey: String? = nil,
        action: LinearStagingAction? = nil,
        stateName: String? = nil,
        stateType: String? = nil,
        labels: [String]? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        self.issueId = issueId
        self.identifier = identifier
        self.teamKey = teamKey
        self.action = action
        self.stateName = stateName
        self.stateType = stateType
        self.labels = labels
        self.error = error
    }
}

public enum LinearProjectStateCategory: String, Equatable, Hashable, Sendable {
    case backlog
    case planned
    case started
    case paused
    case completed
    case canceled
    case unknown

    public init(rawState: String) {
        switch rawState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "backlog": self = .backlog
        case "planned": self = .planned
        case "started", "in_progress", "in progress", "active": self = .started
        case "paused": self = .paused
        case "completed", "done": self = .completed
        case "canceled", "cancelled": self = .canceled
        default: self = .unknown
        }
    }

    public var isActive: Bool {
        switch self {
        case .backlog, .planned, .started, .paused, .unknown:
            return true
        case .completed, .canceled:
            return false
        }
    }

    public var isCompleted: Bool {
        self == .completed
    }

    public var displayLabel: String {
        switch self {
        case .backlog: return "Backlog"
        case .planned: return "Planned"
        case .started: return "In Progress"
        case .paused: return "Paused"
        case .completed: return "Completed"
        case .canceled: return "Canceled"
        case .unknown: return "Active"
        }
    }
}

public struct LinearProject: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let description: String?
    public let url: String?
    public let state: String
    public let progress: Double
    public let color: String?
    public let startDate: String?
    public let targetDate: String?
    public let teamIds: [String]
    public let teamKeys: [String]
    public let leadId: String?
    public let leadName: String?
    public let isMine: Bool
    public let milestones: [LinearMilestone]
    public let issues: [LinearIssue]

    public var stateCategory: LinearProjectStateCategory {
        LinearProjectStateCategory(rawState: state)
    }

    public var clampedProgress: Double {
        guard progress.isFinite else { return 0 }
        return min(1.0, max(0.0, progress))
    }

    public init(
        id: String,
        name: String,
        description: String? = nil,
        url: String? = nil,
        state: String = "planned",
        progress: Double = 0,
        color: String? = nil,
        startDate: String? = nil,
        targetDate: String? = nil,
        teamIds: [String] = [],
        teamKeys: [String] = [],
        leadId: String? = nil,
        leadName: String? = nil,
        isMine: Bool = false,
        milestones: [LinearMilestone] = [],
        issues: [LinearIssue] = []
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.url = url
        self.state = state
        self.progress = progress
        self.color = color
        self.startDate = startDate
        self.targetDate = targetDate
        self.teamIds = teamIds
        self.teamKeys = teamKeys
        self.leadId = leadId
        self.leadName = leadName
        self.isMine = isMine
        self.milestones = milestones
        self.issues = issues
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, url, state, progress, color
        case startDate, targetDate, teamIds, teamKeys, leadId, leadName
        case isMine, milestones, issues
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled Project"
        description = try c.decodeIfPresent(String.self, forKey: .description)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? "planned"
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        color = try c.decodeIfPresent(String.self, forKey: .color)
        startDate = try c.decodeIfPresent(String.self, forKey: .startDate)
        targetDate = try c.decodeIfPresent(String.self, forKey: .targetDate)
        teamIds = try c.decodeIfPresent([String].self, forKey: .teamIds) ?? []
        teamKeys = try c.decodeIfPresent([String].self, forKey: .teamKeys) ?? []
        leadId = try c.decodeIfPresent(String.self, forKey: .leadId)
        leadName = try c.decodeIfPresent(String.self, forKey: .leadName)
        isMine = try c.decodeIfPresent(Bool.self, forKey: .isMine) ?? false
        milestones = try c.decodeIfPresent([LinearMilestone].self, forKey: .milestones) ?? []
        issues = try c.decodeIfPresent([LinearIssue].self, forKey: .issues) ?? []
    }
}

public struct LinearRoadmapSnapshot: Codable, Equatable, Sendable {
    public let version: Int
    public let available: Bool
    public let updatedAt: Double
    public let error: String?
    public let viewer: LinearViewer?
    public let defaultTeamKey: String?
    public let teams: [LinearTeam]
    public let projects: [LinearProject]

    /// Client-side flag set when an older `desk-v2` server returns 404 or SPA HTML fallback.
    public let isUnsupportedServer: Bool

    public init(
        version: Int = 1,
        available: Bool = false,
        updatedAt: Double = 0,
        error: String? = nil,
        viewer: LinearViewer? = nil,
        defaultTeamKey: String? = nil,
        teams: [LinearTeam] = [],
        projects: [LinearProject] = [],
        isUnsupportedServer: Bool = false
    ) {
        self.version = version
        self.available = available
        self.updatedAt = updatedAt
        self.error = error
        self.viewer = viewer
        self.defaultTeamKey = defaultTeamKey
        self.teams = teams
        self.projects = projects
        self.isUnsupportedServer = isUnsupportedServer
    }

    public static let unsupportedServer = LinearRoadmapSnapshot(
        version: 1,
        available: false,
        updatedAt: 0,
        error: "This Desk v2 server does not yet support the Linear Roadmap endpoint. Update and restart Desk v2 to enable it.",
        viewer: nil,
        defaultTeamKey: nil,
        teams: [],
        projects: [],
        isUnsupportedServer: true
    )

    public var updatedDate: Date? {
        guard updatedAt > 0 else { return nil }
        return Date(timeIntervalSince1970: updatedAt / 1000.0)
    }

    enum CodingKeys: String, CodingKey {
        case version, available, updatedAt, error, viewer, defaultTeamKey, teams, projects
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        available = try c.decodeIfPresent(Bool.self, forKey: .available) ?? false
        updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
        error = try c.decodeIfPresent(String.self, forKey: .error)
        viewer = try c.decodeIfPresent(LinearViewer.self, forKey: .viewer)
        defaultTeamKey = try c.decodeIfPresent(String.self, forKey: .defaultTeamKey)
        teams = try c.decodeIfPresent([LinearTeam].self, forKey: .teams) ?? []
        projects = try c.decodeIfPresent([LinearProject].self, forKey: .projects) ?? []
        isUnsupportedServer = false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(available, forKey: .available)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(viewer, forKey: .viewer)
        try c.encodeIfPresent(defaultTeamKey, forKey: .defaultTeamKey)
        try c.encode(teams, forKey: .teams)
        try c.encode(projects, forKey: .projects)
    }
}

/// Shared read-only inspection target across macOS and iOS Roadmap views.
public enum LinearRoadmapInspectTarget: Identifiable, Hashable, Sendable {
    case project(LinearProject)
    case milestone(LinearMilestone, project: LinearProject, issues: [LinearIssue])
    case issue(LinearIssue, project: LinearProject, milestone: LinearMilestone?)

    public var id: String {
        switch self {
        case .project(let p): return "project:\(p.id)"
        case .milestone(let m, let p, _): return "milestone:\(p.id):\(m.id)"
        case .issue(let i, let p, _): return "issue:\(p.id):\(i.id)"
        }
    }
}
