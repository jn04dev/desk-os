import Foundation

// MARK: - Deferred Approvals Queue (JND-167)
//
// Commands that waited too long for an answer, or that a Space queued ahead of time. Each one is approved
// or dismissed on its own, and the server decides what may run. Whatever is missing or unknown here reads
// as the stricter case: private and not runnable.

public enum DeferredApprovalStatus: String, Codable, Sendable, Hashable {
    case pending, running, succeeded, failed, stale, dismissed
    /// A status this version of the app does not know. Shown, but not actionable.
    case unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum DeferredApprovalCategory: String, Codable, Sendable, Hashable {
    /// `production`: it can change something live. A label only.
    case production, other

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
}

public struct DeferredApproval: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let status: DeferredApprovalStatus
    public let category: DeferredApprovalCategory
    /// One short line, for example `rm prototype/node_modules`.
    public let title: String
    public let plainSummary: String
    /// Why it was held.
    public let reason: String
    public let command: String
    public let cwd: String
    public let gitBranch: String?
    public let driftWarning: String?
    /// False when the server kept no exact copy of the command, so it cannot run it.
    public let replayable: Bool
    /// Approved, and waiting for another command in the same folder.
    public let queuedForRun: Bool
    public let spaceId: String
    public let spaceKey: String
    public let spaceLabel: String
    public let createdAt: Double
    public let updatedAt: Double
    public let finishedAt: Double?
    public let exitCode: Int?
    public let outputExcerpt: String?
    public let note: String?
    public let local: Bool

    public init(
        id: String,
        status: DeferredApprovalStatus,
        category: DeferredApprovalCategory = .other,
        title: String,
        plainSummary: String = "",
        reason: String = "",
        command: String,
        cwd: String = "",
        gitBranch: String? = nil,
        driftWarning: String? = nil,
        replayable: Bool = false,
        queuedForRun: Bool = false,
        spaceId: String = "",
        spaceKey: String = "",
        spaceLabel: String = "",
        createdAt: Double = 0,
        updatedAt: Double = 0,
        finishedAt: Double? = nil,
        exitCode: Int? = nil,
        outputExcerpt: String? = nil,
        note: String? = nil,
        local: Bool = true
    ) {
        self.id = id
        self.status = status
        self.category = category
        self.title = title
        self.plainSummary = plainSummary
        self.reason = reason
        self.command = command
        self.cwd = cwd
        self.gitBranch = gitBranch
        self.driftWarning = driftWarning
        self.replayable = replayable
        self.queuedForRun = queuedForRun
        self.spaceId = spaceId
        self.spaceKey = spaceKey
        self.spaceLabel = spaceLabel
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.finishedAt = finishedAt
        self.exitCode = exitCode
        self.outputExcerpt = outputExcerpt
        self.note = note
        self.local = local
    }

    private enum CodingKeys: String, CodingKey {
        case id, status, category, title, plainSummary, reason, command, cwd, gitBranch
        case driftWarning, replayable, queuedForRun, spaceId, spaceKey, spaceLabel, createdAt, updatedAt, finishedAt
        case exitCode, outputExcerpt, note, local
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let command = try c.decode(String.self, forKey: .command)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            status: try c.decode(DeferredApprovalStatus.self, forKey: .status),
            category: try c.decodeIfPresent(DeferredApprovalCategory.self, forKey: .category) ?? .other,
            title: try c.decodeIfPresent(String.self, forKey: .title) ?? command,
            plainSummary: try c.decodeIfPresent(String.self, forKey: .plainSummary) ?? "",
            reason: try c.decodeIfPresent(String.self, forKey: .reason) ?? "",
            command: command,
            cwd: try c.decodeIfPresent(String.self, forKey: .cwd) ?? "",
            gitBranch: try c.decodeIfPresent(String.self, forKey: .gitBranch),
            driftWarning: try c.decodeIfPresent(String.self, forKey: .driftWarning),
            replayable: try c.decodeIfPresent(Bool.self, forKey: .replayable) ?? false,
            queuedForRun: try c.decodeIfPresent(Bool.self, forKey: .queuedForRun) ?? false,
            spaceId: try c.decodeIfPresent(String.self, forKey: .spaceId) ?? "",
            spaceKey: try c.decodeIfPresent(String.self, forKey: .spaceKey) ?? "",
            spaceLabel: try c.decodeIfPresent(String.self, forKey: .spaceLabel) ?? "",
            createdAt: try c.decodeIfPresent(Double.self, forKey: .createdAt) ?? 0,
            updatedAt: try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0,
            finishedAt: try c.decodeIfPresent(Double.self, forKey: .finishedAt),
            exitCode: try c.decodeIfPresent(Int.self, forKey: .exitCode),
            outputExcerpt: try c.decodeIfPresent(String.self, forKey: .outputExcerpt),
            note: try c.decodeIfPresent(String.self, forKey: .note),
            local: try c.decodeIfPresent(Bool.self, forKey: .local) ?? true
        )
    }
}

public extension DeferredApproval {
    /// Still needs a person.
    var isOpen: Bool { status == .pending || status == .stale }

    /// The one approval button of the expanded row.
    enum ApproveAction: Sendable, Equatable {
        case approve
        /// It can change something live, and the button says so.
        case approveLive
        /// The folder changed and a person has seen that.
        case forceApprove
    }

    var approveAction: ApproveAction? {
        guard replayable, !queuedForRun else { return nil }
        switch status {
        case .pending: return category == .production ? .approveLive : .approve
        case .stale: return .forceApprove
        default: return nil
        }
    }

    /// Finished rows can be cleared too, except what succeeded: that leaves the list by itself.
    var canDismiss: Bool { (isOpen && !queuedForRun) || status == .failed }

    /// `Garage · rm prototype/node_modules`
    var rowText: String { spaceLabel.isEmpty ? title : "\(spaceLabel) · \(title)" }

    /// The state in one or two words, for the row and for VoiceOver.
    var statusText: String {
        switch status {
        case .pending where queuedForRun: return "Next in line"
        case .pending where !replayable: return "Cannot run from Desk"
        case .pending where category == .production: return "Live change"
        case .pending: return driftWarning == nil ? "Waiting" : "Folder changed"
        case .running: return "Running"
        case .succeeded: return "Done"
        case .failed: return "Failed"
        case .stale: return "Needs review"
        case .dismissed: return "Dismissed"
        case .unknown: return "Unknown"
        }
    }

    /// `cwd` with the home folder shortened. The path belongs to the Mac that runs Desk Server.
    var shortFolder: String {
        let parts = cwd.split(separator: "/", maxSplits: 2)
        guard cwd.hasPrefix("/Users/"), parts.count > 1 else { return cwd }
        return parts.count > 2 ? "~/\(parts[2])" : "~"
    }
}

/// What both apps show the same way.
public extension DeferredApproval {
    var symbolName: String {
        switch status {
        case .pending: return category == .production ? "exclamationmark.shield.fill" : "clock"
        case .running: return "play.circle"
        case .succeeded: return "checkmark"
        case .failed: return "xmark"
        case .stale: return "arrow.triangle.branch"
        case .dismissed, .unknown: return "minus"
        }
    }

    enum Tone: Sendable, Equatable { case ok, warn, error, neutral }

    var tone: Tone {
        switch status {
        case .pending: return category == .production || driftWarning != nil ? .warn : .neutral
        case .running, .succeeded: return .ok
        case .failed: return .error
        case .stale: return .warn
        case .dismissed, .unknown: return .neutral
        }
    }

    /// `In ~/Code/garage, on branch feature`
    var placeText: String {
        let folder = cwd.isEmpty ? "Folder unknown" : "In \(shortFolder)"
        return gitBranch.map { "\(folder), on branch \($0)" } ?? folder
    }
}

public extension DeferredApproval.ApproveAction {
    var title: String {
        switch self {
        case .approve: return "Approve"
        case .approveLive: return "Approve live change"
        case .forceApprove: return "Force approve"
        }
    }

    var help: String {
        switch self {
        case .approve: return "Run this command once"
        case .approveLive: return "Run this once. It can change something live."
        case .forceApprove: return "Run this once, although the folder changed since it was queued"
        }
    }
}

public struct ApprovalsSummary: Codable, Sendable, Hashable {
    public let openCount: Int
    public let items: [DeferredApproval]
    /// The server left out older items to keep the snapshot small.
    public let truncated: Bool

    public static let empty = ApprovalsSummary(items: [])

    public init(items: [DeferredApproval], openCount: Int? = nil, truncated: Bool = false) {
        self.items = items
        self.openCount = openCount ?? items.count(where: \.isOpen)
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey { case openCount, items, truncated }

    /// One item this version cannot read must not hide the others, or cost the whole snapshot.
    private struct Lenient: Decodable {
        let value: DeferredApproval?
        init(from decoder: Decoder) throws { value = try? DeferredApproval(from: decoder) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            items: (try c.decodeIfPresent([Lenient].self, forKey: .items) ?? []).compactMap(\.value),
            openCount: try c.decodeIfPresent(Int.self, forKey: .openCount),
            truncated: try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        )
    }

    /// What may be shown while private content is locked: public items of Spaces known to be public.
    public func redacted(publicWorkspaceIds: Set<String>) -> ApprovalsSummary {
        let shown = items.filter { !$0.local && publicWorkspaceIds.contains($0.spaceId) }
        // Whether more was left out would hint at hidden items.
        return ApprovalsSummary(items: shown, truncated: truncated && shown.count == items.count)
    }

    /// `item` in place of an older one with the same id. A dismissed item leaves the list. An answer that
    /// arrives after a newer snapshot changes nothing, so a finished command never shows as running again.
    func replacing(_ item: DeferredApproval) -> ApprovalsSummary {
        guard let index = items.firstIndex(where: { $0.id == item.id }), item.updatedAt > items[index].updatedAt else {
            return self
        }
        var next = items
        if item.status == .dismissed { next.remove(at: index) } else { next[index] = item }
        let openChange = next.count(where: \.isOpen) - items.count(where: \.isOpen)
        return ApprovalsSummary(items: next, openCount: max(0, openCount + openChange), truncated: truncated)
    }
}

extension DeskSnapshot {
    /// Spaces whose approvals may be shown while private content is locked.
    var publicWorkspaceIds: Set<String> {
        Set(spaces.lazy.filter { !$0.isPrivateLocal }.map(\.workspaceId))
    }

    /// Whether a decision card is hidden while private content is locked: by its own mark, by the Space it
    /// names, or by the Space of the agent that asked. The card of a closed Space stays visible (Jake,
    /// 2026-12-27). Same rule as `isDecisionCardPrivateForRemote` on the server.
    func isPrivateCard(_ card: DecisionCard, privateSpaceKeys: Set<String>) -> Bool {
        card.local || spaces(of: card).contains { privateSpaceKeys.contains($0.spaceKey) }
    }

    /// Decisions whose thread may be shown while private content is locked. Stricter than the card: one that
    /// no live Space has counts as private, as nobody can tell any more.
    var publicDecisionIds: Set<String> {
        let privateSpaceKeys = Set(spaces.lazy.filter(\.isPrivateLocal).map(\.spaceKey))
        return Set(decisions.lazy.filter { card in
            !isPrivateCard(card, privateSpaceKeys: privateSpaceKeys) && !spaces(of: card).isEmpty
        }.map(\.id))
    }

    /// The live Spaces of a decision: the one it names, and the one of the agent that asked.
    private func spaces(of card: DecisionCard) -> [Space] {
        spaces.filter { space in
            space.spaceKey == card.spaceKey || space.panes.contains { $0.paneId == card.paneId }
        }
    }

    /// The snapshot with other queues. Whatever is not given stays.
    func replacing(
        agenda nextAgenda: AgendaSummary? = nil,
        approvals nextApprovals: ApprovalsSummary? = nil,
        inbox nextInbox: SpaceInboxSummary? = nil,
        spaceGroups nextGroups: SpaceGroupsSummary? = nil,
        decisionThreads nextThreads: DecisionThreads? = nil,
        attendance nextAttendance: AttendanceSummary? = nil
    ) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: schemaVersion,
            generatedAt: generatedAt,
            port: port,
            portKind: portKind,
            herdrOnline: herdrOnline,
            herdrError: herdrError,
            spaces: spaces,
            decisions: decisions,
            permissions: permissions,
            rolloverCandidates: rolloverCandidates,
            voice: voice,
            telemetry: telemetry,
            reviewQueue: reviewQueue,
            agenda: nextAgenda ?? agenda,
            approvals: nextApprovals ?? approvals,
            inbox: nextInbox ?? inbox,
            spaceGroups: nextGroups ?? spaceGroups,
            decisionThreads: nextThreads ?? decisionThreads,
            security: security,
            attendance: nextAttendance ?? attendance
        )
    }
}

// MARK: - Requests

struct ApproveDeferredRequest: Encodable, Sendable {
    let allowStale: Bool
    /// `updatedAt` of the stale item on the screen. The server refuses when it has moved on since.
    let reviewedAt: Double?
}

public struct ApprovalMutationResponse: ServerAnswer, Equatable {
    public let ok: Bool
    public let item: DeferredApproval?
    public let reason: String?
    public let locked: Bool?
    public let error: String?

    var explainsRefusal: Bool { error != nil || item != nil }
}
