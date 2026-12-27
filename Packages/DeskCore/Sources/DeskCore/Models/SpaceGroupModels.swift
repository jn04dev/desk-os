import Foundation

// MARK: - Space groups (JND-182)
//
// Named groups that a person makes in the left rail, and which Space is in which one. Agents and the server
// sort Spaces too, but never against a choice that a person made: the server sees to that.

public enum SpaceGroupActor: String, Codable, Sendable, Hashable {
    /// `agent` is also the server itself, when it sorts a new Space.
    case user, agent

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .agent
    }
}

/// Who may read the name of a group while private Spaces are locked.
public enum SpaceGroupPrivacy: String, Codable, Sendable, Hashable {
    /// Whoever sees a public Space in it.
    case members
    /// Nobody: the name was made for a private Space.
    case `private`
    case `public`

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .private
    }
}

public struct SpaceGroup: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let createdBy: SpaceGroupActor
    public let privacy: SpaceGroupPrivacy

    public init(id: String, name: String, createdBy: SpaceGroupActor, privacy: SpaceGroupPrivacy) {
        self.id = id
        self.name = name
        self.createdBy = createdBy
        self.privacy = privacy
    }
}

public struct SpaceGroupAssignment: Codable, Sendable, Hashable {
    public let workspaceId: String
    public let spaceKey: String
    /// Nil: in no group, by choice. A Space that nobody placed has no assignment at all.
    public let groupId: String?
    public let assignedBy: SpaceGroupActor

    public init(workspaceId: String, spaceKey: String, groupId: String?, assignedBy: SpaceGroupActor) {
        self.workspaceId = workspaceId
        self.spaceKey = spaceKey
        self.groupId = groupId
        self.assignedBy = assignedBy
    }
}

public struct SpaceGroupsSummary: Codable, Sendable, Hashable {
    /// In the order of the rail.
    public let groups: [SpaceGroup]
    public let assignments: [SpaceGroupAssignment]

    public init(groups: [SpaceGroup] = [], assignments: [SpaceGroupAssignment] = []) {
        self.groups = groups
        self.assignments = assignments
    }

    private enum CodingKeys: String, CodingKey { case groups, assignments }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            groups: try c.decodeIfPresent(LenientList<SpaceGroup>.self, forKey: .groups)?.elements ?? [],
            assignments: try c.decodeIfPresent(LenientList<SpaceGroupAssignment>.self, forKey: .assignments)?.elements ?? []
        )
    }

    /// What may be shown while private content is locked: the same rule as on the server.
    public func redacted(publicWorkspaceIds: Set<String>) -> SpaceGroupsSummary {
        let open = assignments.filter { publicWorkspaceIds.contains($0.workspaceId) }
        let withPublicSpace = Set(open.compactMap(\.groupId))
        let shown = groups.filter { $0.privacy == .public || ($0.privacy == .members && withPublicSpace.contains($0.id)) }
        let ids = Set(shown.map(\.id))
        return SpaceGroupsSummary(groups: shown, assignments: open.filter { $0.groupId.map(ids.contains) ?? true })
    }
}

// MARK: - Drag and drop in the rail

/// What a person drags in the rail, as the text that the system carries. A Space is its bare workspace id, which
/// is what reordering the flat list has always sent.
public enum RailDragItem: Equatable, Sendable {
    case space(workspaceId: String)
    case group(id: String)

    private static let groupPrefix = "desk-group:"

    public init(payload: String) {
        if payload.hasPrefix(Self.groupPrefix) {
            self = .group(id: String(payload.dropFirst(Self.groupPrefix.count)))
        } else {
            self = .space(workspaceId: payload)
        }
    }

    public var payload: String {
        switch self {
        case .space(let workspaceId): return workspaceId
        case .group(let id): return Self.groupPrefix + id
        }
    }
}

/// The parts of the rail that take a drop. The two that are no group take a Space out of its group.
public enum RailDropTarget: Hashable, Sendable {
    case group(id: String)
    case needsYou, working
}

/// What a drop changes.
public enum RailDropAction: Equatable, Sendable {
    case assign(spaceKey: String, groupId: String?)
    /// Nil: to the end.
    case moveGroup(id: String, beforeId: String?)
}

// MARK: - Requests

struct CreateSpaceGroupRequest: Encodable, Sendable {
    let name: String
    let spaceKey: String?
}

struct RenameSpaceGroupRequest: Encodable, Sendable { let name: String }

struct MoveSpaceGroupRequest: Encodable, Sendable {
    let beforeId: String?

    private enum CodingKeys: String, CodingKey { case beforeId }

    /// The server tells "to the end" (null) from "not moved" (missing).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(beforeId, forKey: .beforeId)
    }
}

/// Always in the name of the person: an app has no other choices to send.
enum AssignSpaceGroupRequest: Encodable, Sendable {
    case group(String?)
    case auto

    private enum CodingKeys: String, CodingKey { case groupId, auto, source }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .group(let id): try c.encode(id, forKey: .groupId)
        case .auto: try c.encode(true, forKey: .auto)
        }
        try c.encode(SpaceGroupActor.user, forKey: .source)
    }
}

struct SpaceGroupsResponse: ServerAnswer, Equatable {
    let ok: Bool
    let error: String?

    var explainsRefusal: Bool { error != nil }
}
