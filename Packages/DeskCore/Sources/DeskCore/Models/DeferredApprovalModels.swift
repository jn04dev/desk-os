import Foundation

// MARK: - Deferred Approvals Queue (JND-167)
//
// Commands that waited too long for an answer, or that a Space queued ahead of time. The server decides
// what may run and what may be approved in bulk. Whatever is missing or unknown here reads as the
// stricter case: private, not runnable, not for bulk approval.

public enum DeferredApprovalStatus: String, Codable, Sendable, Hashable {
    case pending, running, succeeded, failed, stale, dismissed
    /// A status this version of the app does not know. Shown, but not actionable.
    case unknown

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}

public enum DeferredApprovalCategory: String, Codable, Sendable, Hashable {
    case cleanup, git, install, local, production, other

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
}

public struct DeferredApproval: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let status: DeferredApprovalStatus
    public let category: DeferredApprovalCategory
    /// False for live production work and for anything the server cannot fully read.
    public let bulkEligible: Bool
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
    public private(set) var queuedForRun: Bool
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
        bulkEligible: Bool = false,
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
        self.bulkEligible = bulkEligible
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

    fileprivate func approvedAndWaiting() -> DeferredApproval {
        var copy = self
        copy.queuedForRun = true
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case id, status, category, bulkEligible, title, plainSummary, reason, command, cwd, gitBranch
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
            bulkEligible: try c.decodeIfPresent(Bool.self, forKey: .bulkEligible) ?? false,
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
        /// Live production work: its own button, never part of a bulk approval.
        case approveLive
        /// The folder changed and a person has seen that. Always on its own.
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

    /// Whether Select mode offers a checkbox. The server checks the same again and has the last word.
    var isBulkSelectable: Bool {
        guard status == .pending, bulkEligible, replayable, !queuedForRun, driftWarning == nil else { return false }
        switch category {
        case .cleanup, .git, .install, .local: return true
        // `.other` also stands for a category this version does not know.
        case .production, .other: return false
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

    /// Shows commands of an accepted bulk approval as approved. One that the server has already updated stays.
    func markingApproved(_ sent: [DeferredApproval]) -> ApprovalsSummary {
        let next = items.map { sent.contains($0) ? $0.approvedAndWaiting() : $0 }
        return ApprovalsSummary(items: next, openCount: openCount, truncated: truncated)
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

/// Which rows are ticked in Select mode. Ticks on rows that are no longer selectable do not count.
public struct ApprovalSelection: Equatable, Sendable {
    public private(set) var isSelecting = false
    private var ticked: Set<String> = []

    public init() {}

    public mutating func begin() { isSelecting = true }

    public mutating func end() {
        isSelecting = false
        ticked = []
    }

    public mutating func toggle(_ item: DeferredApproval) {
        guard isSelecting, item.isBulkSelectable else { return }
        if ticked.remove(item.id) == nil { ticked.insert(item.id) }
    }

    /// Ticks every row that allows it. Live and unclear rows stay out, and those already on their way.
    public mutating func selectAll(in summary: ApprovalsSummary, except inFlight: Set<String> = []) {
        guard isSelecting else { return }
        ticked = Set(summary.items.filter(\.isBulkSelectable).map(\.id)).subtracting(inFlight)
    }

    public func contains(_ item: DeferredApproval) -> Bool { item.isBulkSelectable && ticked.contains(item.id) }

    /// The ids to send, in the order of the list.
    public func ids(in summary: ApprovalsSummary) -> [String] { summary.items.filter(contains).map(\.id) }
}

extension DeskSnapshot {
    /// Spaces whose approvals may be shown while private content is locked.
    var publicWorkspaceIds: Set<String> {
        Set(spaces.lazy.filter { !$0.isPrivateLocal }.map(\.workspaceId))
    }

    func replacingApprovals(_ next: ApprovalsSummary) -> DeskSnapshot {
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
            approvals: next,
            security: security
        )
    }
}

// MARK: - Requests

struct ApproveDeferredRequest: Encodable, Sendable {
    let allowStale: Bool
    /// `updatedAt` of the stale item on the screen. The server refuses when it has moved on since.
    let reviewedAt: Double?
}
struct ApproveBatchRequest: Encodable, Sendable { let ids: [String] }

public struct ApprovalMutationResponse: Decodable, Sendable, Equatable {
    public let ok: Bool
    public let item: DeferredApproval?
    public let accepted: [String]?
    public let rejected: [String]?
    public let reason: String?
    public let locked: Bool?
    public let error: String?
}
