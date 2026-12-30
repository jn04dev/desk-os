import Foundation

// MARK: - Agenda v2 (JND-125 on the server, JND-215 here)
//
// Objectives with sub-tasks, one level deep. The server owns the order, the hierarchy and the rule that a
// person's edit beats an agent's. See `docs/AGENDA-V2.md` in desk-server.

public enum AgendaItemStatus: String, Codable, Sendable, Hashable {
    case open, waiting, done, snoozed
    case inProgress = "in_progress"

    public init(from decoder: Decoder) throws {
        self = AgendaItemStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .open
    }
}

public enum AgendaHorizon: String, Codable, Sendable, Hashable, CaseIterable {
    case today, later
    case thisWeek = "this_week"

    public static let allCases: [AgendaHorizon] = [.today, .thisWeek, .later]

    public var title: String {
        switch self {
        case .today: return "Today"
        case .thisWeek: return "This Week"
        case .later: return "Later"
        }
    }

    public init(from decoder: Decoder) throws {
        self = AgendaHorizon(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .later
    }
}

public enum AgendaPriority: String, Codable, Sendable, Hashable {
    case high, normal

    public init(from decoder: Decoder) throws {
        self = AgendaPriority(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .normal
    }
}

public struct AgendaLink: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case file, url, linear, space
    }

    public let id: String
    public let label: String
    public let kind: Kind
    public let target: String

    public init(id: String, label: String, kind: Kind, target: String) {
        self.id = id
        self.label = label
        self.kind = kind
        self.target = target
    }

    /// The web page of a `url` or `linear` link. A Linear target is a full link or a bare key (`JND-125`).
    public var webURL: URL? {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .linear, target.wholeMatch(of: /[A-Za-z][A-Za-z0-9]*-[0-9]+/) != nil {
            return URL(string: "https://linear.app/issue/\(target.uppercased())")
        }
        guard kind == .url || kind == .linear,
              let url = URL(string: target), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false
        else { return nil }
        return url
    }
}

public struct AgendaItem: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let parentId: String?
    public var title: String
    public var subtitle: String?
    /// Nil inside a snapshot, where `hasDetails` tells whether there is one to fetch.
    public var detailsMarkdown: String?
    public var hasDetails: Bool
    public var status: AgendaItemStatus
    public var horizon: AgendaHorizon
    public var priority: AgendaPriority
    public var rank: Int
    /// The workspace id, not the Space key.
    public var spaceId: String?
    public var spaceLabel: String?
    public var links: [AgendaLink]
    public var sourceRef: String?
    /// Set by every edit of a person. Agents then leave the edited fields alone.
    public var userEditedAt: String?
    public var dismissedAt: String?
    public var local: Bool
    public var updatedAt: String

    public init(
        id: String,
        parentId: String? = nil,
        title: String,
        subtitle: String? = nil,
        detailsMarkdown: String? = nil,
        hasDetails: Bool = false,
        status: AgendaItemStatus = .open,
        horizon: AgendaHorizon = .today,
        priority: AgendaPriority = .normal,
        rank: Int = 0,
        spaceId: String? = nil,
        spaceLabel: String? = nil,
        links: [AgendaLink] = [],
        sourceRef: String? = nil,
        userEditedAt: String? = nil,
        dismissedAt: String? = nil,
        local: Bool = false,
        updatedAt: String = ""
    ) {
        self.id = id
        self.parentId = parentId
        self.title = title
        self.subtitle = subtitle
        self.detailsMarkdown = detailsMarkdown
        self.hasDetails = hasDetails
        self.status = status
        self.horizon = horizon
        self.priority = priority
        self.rank = rank
        self.spaceId = spaceId
        self.spaceLabel = spaceLabel
        self.links = links
        self.sourceRef = sourceRef
        self.userEditedAt = userEditedAt
        self.dismissedAt = dismissedAt
        self.local = local
        self.updatedAt = updatedAt
    }

    static let pendingIDPrefix = "pending-"

    /// Just added here; the server has not given it an id yet.
    public var isPending: Bool { id.hasPrefix(Self.pendingIDPrefix) }
    public var isObjective: Bool { parentId == nil }
    public var isDone: Bool { status == .done }

    /// Not marked `local`, and neither tied to nor linking a Space that is not known to be public. A sub-task
    /// is only public when its objective is too.
    func isPublic(in publicWorkspaceIds: Set<String>) -> Bool {
        !local
            && spaceId.map(publicWorkspaceIds.contains) ?? true
            && links.allSatisfy { $0.kind != .space || publicWorkspaceIds.contains($0.target) }
    }

    private enum CodingKeys: String, CodingKey {
        case id, parentId, title, subtitle, detailsMarkdown, hasDetails, status, horizon, priority, rank
        case spaceId, spaceLabel, links, sourceRef, userEditedAt, dismissedAt, local, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        detailsMarkdown = try c.decodeIfPresent(String.self, forKey: .detailsMarkdown)
        hasDetails = try c.decodeIfPresent(Bool.self, forKey: .hasDetails) ?? (detailsMarkdown?.isEmpty == false)
        status = try c.decodeIfPresent(AgendaItemStatus.self, forKey: .status) ?? .open
        horizon = try c.decodeIfPresent(AgendaHorizon.self, forKey: .horizon) ?? .today
        priority = try c.decodeIfPresent(AgendaPriority.self, forKey: .priority) ?? .normal
        rank = try c.decodeIfPresent(Int.self, forKey: .rank) ?? 0
        spaceId = try c.decodeIfPresent(String.self, forKey: .spaceId)
        spaceLabel = try c.decodeIfPresent(String.self, forKey: .spaceLabel)
        links = try c.decodeIfPresent([Lenient<AgendaLink>].self, forKey: .links)?.compactMap(\.value) ?? []
        sourceRef = try c.decodeIfPresent(String.self, forKey: .sourceRef)
        userEditedAt = try c.decodeIfPresent(String.self, forKey: .userEditedAt)
        dismissedAt = try c.decodeIfPresent(String.self, forKey: .dismissedAt)
        // An item that does not say so is private: a missing flag must never show it while locked.
        local = try c.decodeIfPresent(Bool.self, forKey: .local) ?? true
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    }
}

/// One entry this version cannot read must not hide the others.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

/// `DeskSnapshot.agenda`: each active objective followed by its sub-tasks, in the server's order.
public struct AgendaSummary: Codable, Sendable, Hashable {
    public static let supportedVersion = 2

    public let version: Int
    public let openObjectiveCount: Int
    public let openSubtaskCount: Int
    public let items: [AgendaItem]
    /// The server left out the lowest-ranked objectives to keep the snapshot small.
    public let truncated: Bool

    /// The counts always follow from the items, so they can never hint at an item that was taken out.
    public init(items: [AgendaItem], truncated: Bool = false) {
        version = Self.supportedVersion
        self.items = items
        self.truncated = truncated
        let open = items.filter { $0.dismissedAt == nil && $0.status != .done && $0.status != .snoozed }
        openObjectiveCount = open.count(where: \.isObjective)
        openSubtaskCount = open.count - openObjectiveCount
    }

    private enum CodingKeys: String, CodingKey {
        case version, openObjectiveCount, openSubtaskCount, items, truncated
    }

    /// Another version reads as no agenda at all, and the app shows the older review queue instead.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version == Self.supportedVersion else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "Unknown agenda version \(version)")
        }
        self.init(
            items: try c.decode([Lenient<AgendaItem>].self, forKey: .items).compactMap(\.value),
            truncated: try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        )
    }

    /// What may be shown while private content is locked, by the server's rule (`redactAgendaForRemote`):
    /// nothing marked `local`, nothing tied to or linking a Space that is not known to be public, no sub-task
    /// of a hidden objective, and no file links.
    public func redacted(publicWorkspaceIds: Set<String>) -> AgendaSummary {
        let objectives = Set(items.lazy.filter { $0.isObjective && $0.isPublic(in: publicWorkspaceIds) }.map(\.id))
        let shown = items.compactMap { item -> AgendaItem? in
            guard item.isPublic(in: publicWorkspaceIds), objectives.contains(item.parentId ?? item.id) else { return nil }
            var item = item
            item.links.removeAll { $0.kind == .file }
            return item
        }
        // Whether more was left out would hint at hidden items.
        return AgendaSummary(items: shown, truncated: truncated && shown.count == items.count)
    }

    /// `item` in place of the one with its id. A new sub-task goes to the end of its objective, a new
    /// objective to the end of the list. The server's own order follows with the next snapshot.
    func replacing(_ item: AgendaItem) -> AgendaSummary {
        var next = items
        if let index = next.firstIndex(where: { $0.id == item.id }) {
            next[index] = item
        } else if let parentId = item.parentId {
            guard let last = next.lastIndex(where: { $0.id == parentId || $0.parentId == parentId }) else { return self }
            next.insert(item, at: last + 1)
        } else {
            next.append(item)
        }
        return AgendaSummary(items: next, truncated: truncated)
    }

    /// Without `id` and, for an objective, without its sub-tasks.
    func removing(id: String) -> AgendaSummary {
        AgendaSummary(items: items.filter { $0.id != id && $0.parentId != id }, truncated: truncated)
    }
}

/// An objective with its sub-tasks, as the Agenda shows it.
public struct AgendaObjective: Sendable, Hashable, Identifiable {
    public let item: AgendaItem
    public let subtasks: [AgendaItem]

    public var id: String { item.id }
    public var doneCount: Int { subtasks.count(where: \.isDone) }

    public init(item: AgendaItem, subtasks: [AgendaItem] = []) {
        self.item = item
        self.subtasks = subtasks
    }

    /// The objectives still to do, in the server's order. A done sub-task stays under its objective.
    static func tree(of summary: AgendaSummary) -> [AgendaObjective] {
        let shown = summary.items.filter { $0.dismissedAt == nil }
        let children = Dictionary(grouping: shown.lazy.filter { !$0.isObjective }) { $0.parentId ?? "" }
        return shown
            .filter { $0.isObjective && $0.status != .done && $0.status != .snoozed }
            .map { AgendaObjective(item: $0, subtasks: children[$0.id] ?? []) }
    }
}

// MARK: - Requests

/// What a person changes on an item. A nil field stays as it is.
public struct AgendaItemPatch: Encodable, Sendable, Hashable {
    public var title: String?
    public var status: AgendaItemStatus?
    public var horizon: AgendaHorizon?
    public var priority: AgendaPriority?

    public init(
        title: String? = nil,
        status: AgendaItemStatus? = nil,
        horizon: AgendaHorizon? = nil,
        priority: AgendaPriority? = nil
    ) {
        self.title = title
        self.status = status
        self.horizon = horizon
        self.priority = priority
    }

    public var isEmpty: Bool { self == AgendaItemPatch() }

    func applied(to item: AgendaItem) -> AgendaItem {
        var item = item
        if let title { item.title = title }
        if let status { item.status = status }
        if let horizon { item.horizon = horizon }
        if let priority { item.priority = priority }
        return item
    }
}

struct AgendaCreateRequest: Encodable, Sendable {
    let title: String
    let parent: String?
    let horizon: AgendaHorizon?
}

public struct AgendaItemResponse: ServerAnswer, Equatable {
    public let ok: Bool
    public let item: AgendaItem?
    public let error: String?

    var explainsRefusal: Bool { error != nil }
}

// MARK: - Edits on their way

/// Edits the server has not answered yet, laid over the agenda of every snapshot that arrives meanwhile. So a
/// tapped checkbox never jumps back while an agent streams, and a refused edit is undone by dropping it.
struct PendingAgendaEdits {
    enum Edit {
        /// `knownIds` are the items before it, so the server's own copy of it is told from an older twin.
        case add(AgendaItem, knownIds: Set<String>)
        case patch(id: String, AgendaItemPatch)
        case dismiss(id: String)

        /// The agenda once the server has accepted this edit. An answer that comes after a newer snapshot
        /// changes nothing.
        func settled(in summary: AgendaSummary, with answer: AgendaItem?) -> AgendaSummary {
            if case .dismiss(let id) = self { return summary.removing(id: id) }
            guard var answer else { return summary }
            guard answer.dismissedAt == nil else { return summary.removing(id: answer.id) }
            if let current = summary.items.first(where: { $0.id == answer.id }) {
                guard current.updatedAt <= answer.updatedAt else { return summary }
            } else if case .patch = self {
                // Dismissed or finished meanwhile: the answer must not bring it back.
                return summary
            }
            answer.hasDetails = answer.hasDetails || answer.detailsMarkdown?.isEmpty == false
            answer.detailsMarkdown = nil
            return summary.replacing(answer)
        }
    }

    private var edits: [(token: UUID, edit: Edit)] = []

    var isEmpty: Bool { edits.isEmpty }

    mutating func begin(_ edit: Edit) -> UUID {
        let token = UUID()
        edits.append((token, edit))
        return token
    }

    /// False when the edit was forgotten before its answer came, as a lock does.
    mutating func end(_ token: UUID) -> Bool {
        guard let index = edits.firstIndex(where: { $0.token == token }) else { return false }
        edits.remove(at: index)
        return true
    }

    func applied(to summary: AgendaSummary) -> AgendaSummary {
        edits.reduce(summary) { summary, entry in
            switch entry.edit {
            case .add(let item, let knownIds):
                let hasArrived = summary.items.contains {
                    !$0.isPending && $0.title == item.title && $0.parentId == item.parentId && !knownIds.contains($0.id)
                }
                return hasArrived ? summary : summary.replacing(item)
            case .patch(let id, let patch):
                guard let item = summary.items.first(where: { $0.id == id }) else { return summary }
                return summary.replacing(patch.applied(to: item))
            case .dismiss(let id):
                return summary.removing(id: id)
            }
        }
    }

    func applied(to snapshot: DeskSnapshot) -> DeskSnapshot {
        guard !isEmpty, let agenda = snapshot.agenda else { return snapshot }
        return snapshot.replacing(agenda: applied(to: agenda))
    }
}
