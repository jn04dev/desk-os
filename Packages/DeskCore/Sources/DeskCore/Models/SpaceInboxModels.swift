import Foundation

// MARK: - Space inbox (JND-145)
//
// Which Spaces are pinned, which ones a person settled, and the calendar history that settling writes.
// Settling only moves a Space out of the inbox. Its agent keeps running, and the server brings the Space
// back when something new happens. Retiring a Space is the separate action that closes it.

/// What the person said about the work when they settled the Space.
public enum SpaceOutcome: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case finished, paused, dropped

    public var id: String { rawValue }

    public var title: String { rawValue.capitalized }

    public var symbolName: String {
        switch self {
        case .finished: return "checkmark.circle.fill"
        case .paused: return "pause.circle.fill"
        case .dropped: return "xmark.circle.fill"
        }
    }

    /// One line for menus and VoiceOver.
    public var help: String {
        switch self {
        case .finished: return "The work is done"
        case .paused: return "The work goes on later"
        case .dropped: return "The work is given up"
        }
    }
}

public struct SettledSpace: Codable, Sendable, Hashable {
    public let workspaceId: String
    public let spaceKey: String
    public let outcome: SpaceOutcome
    public let settledAt: String
    public let entryId: String

    public init(workspaceId: String, spaceKey: String, outcome: SpaceOutcome, settledAt: String, entryId: String) {
        self.workspaceId = workspaceId
        self.spaceKey = spaceKey
        self.outcome = outcome
        self.settledAt = settledAt
        self.entryId = entryId
    }
}

public struct SpaceInboxSummary: Codable, Sendable, Hashable {
    public let pinnedWorkspaceIds: [String]
    public let settled: [SettledSpace]
    /// Grows with every calendar change, so an open calendar knows when to load again.
    public let calendarRevision: Double

    public init(pinnedWorkspaceIds: [String] = [], settled: [SettledSpace] = [], calendarRevision: Double = 0) {
        self.pinnedWorkspaceIds = pinnedWorkspaceIds
        self.settled = settled
        self.calendarRevision = calendarRevision
    }

    private enum CodingKeys: String, CodingKey { case pinnedWorkspaceIds, settled, calendarRevision }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            pinnedWorkspaceIds: try c.decodeIfPresent([String].self, forKey: .pinnedWorkspaceIds) ?? [],
            settled: try c.decodeIfPresent(LenientList<SettledSpace>.self, forKey: .settled)?.elements ?? [],
            calendarRevision: try c.decodeIfPresent(Double.self, forKey: .calendarRevision) ?? 0
        )
    }

    /// What may be shown while private content is locked.
    public func redacted(publicWorkspaceIds: Set<String>) -> SpaceInboxSummary {
        SpaceInboxSummary(
            pinnedWorkspaceIds: pinnedWorkspaceIds.filter(publicWorkspaceIds.contains),
            settled: settled.filter { publicWorkspaceIds.contains($0.workspaceId) },
            calendarRevision: calendarRevision
        )
    }
}

/// One stretch of work on a Space, from when it became active until it was settled.
public struct CalendarEntry: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let workspaceId: String
    public let spaceKey: String
    public let label: String
    public let outcome: SpaceOutcome
    public let startAt: String
    public let endAt: String
    public let agendaItemId: String?
    public let local: Bool

    public init(
        id: String,
        workspaceId: String,
        spaceKey: String,
        label: String,
        outcome: SpaceOutcome,
        startAt: String,
        endAt: String,
        agendaItemId: String? = nil,
        local: Bool = true
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.spaceKey = spaceKey
        self.label = label
        self.outcome = outcome
        self.startAt = startAt
        self.endAt = endAt
        self.agendaItemId = agendaItemId
        self.local = local
    }

    private enum CodingKeys: String, CodingKey {
        case id, workspaceId, spaceKey, label, outcome, startAt, endAt, agendaItemId, local
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            workspaceId: try c.decode(String.self, forKey: .workspaceId),
            spaceKey: try c.decode(String.self, forKey: .spaceKey),
            label: try c.decode(String.self, forKey: .label),
            outcome: try c.decode(SpaceOutcome.self, forKey: .outcome),
            startAt: try c.decode(String.self, forKey: .startAt),
            endAt: try c.decode(String.self, forKey: .endAt),
            agendaItemId: try c.decodeIfPresent(String.self, forKey: .agendaItemId),
            // Whatever does not say that it is public counts as private.
            local: try c.decodeIfPresent(Bool.self, forKey: .local) ?? true
        )
    }
}

// MARK: - Requests

struct SettleSpaceRequest: Encodable, Sendable { let outcome: SpaceOutcome }
struct PinSpaceRequest: Encodable, Sendable { let pinned: Bool }

/// A refusal that says why, as Desk Server sends it.
protocol ServerAnswer: Decodable, Sendable {
    var ok: Bool { get }
    var error: String? { get }
    /// True when a refusal carries something to show, so it is an answer and not a transport error.
    var explainsRefusal: Bool { get }
}

public struct SpaceInboxResponse: ServerAnswer, Equatable {
    public let ok: Bool
    public let inbox: SpaceInboxSummary?
    public let entry: CalendarEntry?
    public let error: String?

    var explainsRefusal: Bool { error != nil }
}

public struct CalendarResponse: ServerAnswer, Equatable {
    public let ok: Bool
    public let revision: Double
    public let entries: [CalendarEntry]
    /// There were more entries than one answer holds. The oldest ones are missing.
    public let truncated: Bool
    public let error: String?

    var explainsRefusal: Bool { error != nil }

    private enum CodingKeys: String, CodingKey { case ok, revision, entries, truncated, error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        revision = try c.decodeIfPresent(Double.self, forKey: .revision) ?? 0
        entries = try c.decodeIfPresent(LenientList<CalendarEntry>.self, forKey: .entries)?.elements ?? []
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}
