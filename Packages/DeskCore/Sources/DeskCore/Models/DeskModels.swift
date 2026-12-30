import Foundation

// MARK: - Enums matching @desk-v2/schema/src/models.ts

public enum AgentKind: String, Codable, Sendable, Hashable {
    case agy
    case claude
    case codex
    case shell
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AgentKind(rawValue: raw) ?? .unknown
    }
}

public enum PaneStatus: String, Codable, Sendable, Hashable {
    case working
    case waiting
    case idle
    case done
    case blocked
    case stopped
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PaneStatus(rawValue: raw) ?? .unknown
    }
}

public enum ChecklistStatus: String, Codable, Sendable, Hashable {
    case done
    case inProgress = "in_progress"
    case pending
    case blocked

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ChecklistStatus(rawValue: raw) ?? .pending
    }
}

public enum ChecklistSource: String, Codable, Sendable, Hashable {
    case live
    case hydrogen

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ChecklistSource(rawValue: raw) ?? .live
    }
}

public enum PaneRole: String, Codable, Sendable, Hashable {
    case retired
    case coordinator
}

public enum FeedRole: String, Codable, Sendable, Hashable {
    case user
    case assistant
    case system
    case activity

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = FeedRole(rawValue: raw) ?? .system
    }
}

public enum ArtifactKind: String, Codable, Sendable, Hashable {
    case markdown
    case image
    case html

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ArtifactKind(rawValue: raw) ?? .markdown
    }
}

public enum DecisionStatus: String, Codable, Sendable, Hashable {
    case open
    case answered
    case withdrawn
}

public enum PermissionPromptKind: String, Codable, Sendable, Hashable {
    case approval
    case input
    case error

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PermissionPromptKind(rawValue: raw) ?? .input
    }
}

public enum VoiceEngineKind: String, Codable, Sendable, Hashable {
    case unconfigured
    case geminiLive = "gemini_live"
    case lanWorker = "lan_worker"
    case nativeCli = "native_cli"

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = VoiceEngineKind(rawValue: raw) ?? .unconfigured
    }

    /// The reply comes out of this device's speaker while its microphone is open, and the server guards the
    /// call against hearing it too.
    public var hasEchoGuard: Bool { self == .nativeCli || self == .geminiLive }
}

public enum VoiceAudioOutKind: String, Codable, Sendable, Hashable {
    case pcm16
    case browserTts = "browser_tts"

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = VoiceAudioOutKind(rawValue: raw) ?? .pcm16
    }
}

public enum VoiceConfirmKind: String, Codable, Sendable, Hashable {
    case decision
    case send
}

public enum VoiceLineRole: String, Codable, Sendable, Hashable {
    case user
    case assistant
    case desk
}

public enum VoiceStatus: String, Codable, Sendable, Hashable {
    case off
    case connecting
    case ready
    case listening
    case thinking
    case speaking
    case muted
    case idleReset = "idle_reset"
    case error

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = VoiceStatus(rawValue: raw) ?? .error
    }
}

public enum VoiceMode: String, Codable, Sendable, Hashable {
    case live
    case dictate
}

public enum MachineMode: String, Codable, Sendable, Hashable {
    case day
    case night
    case noWork = "no_work"
}

public enum MachineHealth: String, Codable, Sendable, Hashable {
    case ok
    case busy
    case warn
    case idle

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MachineHealth(rawValue: raw) ?? .idle
    }
}

public enum QuotaAccountKey: String, Codable, Sendable, Hashable {
    case g
    case c
    case cx
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = QuotaAccountKey(rawValue: raw) ?? .unknown
    }
}

public enum QuotaState: String, Codable, Sendable, Hashable {
    case ok
    case notSet = "not_set"
    case notKnown = "not_known"
    case unreadable

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = QuotaState(rawValue: raw) ?? .notKnown
    }
}

public enum LicenceRouteStatus: String, Codable, Sendable, Hashable {
    case own
    case swapped
    case active
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = LicenceRouteStatus(rawValue: raw) ?? .unknown
    }
}

public enum PortKind: String, Codable, Sendable, Hashable {
    case local
    case remote
}

public enum LocalLockMode: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case off
    case timeout15m = "timeout_15m"
    case background

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = LocalLockMode(rawValue: raw) ?? .off
    }
}

public struct SnapshotSecurityPolicy: Codable, Sendable, Hashable {
    public let localLockMode: LocalLockMode
    public let requireBiometricStepUp: Bool

    public static let defaultPolicy = SnapshotSecurityPolicy(
        localLockMode: .off,
        requireBiometricStepUp: false
    )

    public init(
        localLockMode: LocalLockMode = .off,
        requireBiometricStepUp: Bool = false
    ) {
        self.localLockMode = localLockMode
        self.requireBiometricStepUp = requireBiometricStepUp
    }

    private enum CodingKeys: String, CodingKey {
        case localLockMode, requireBiometricStepUp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.localLockMode = try c.decodeIfPresent(LocalLockMode.self, forKey: .localLockMode) ?? .off
        self.requireBiometricStepUp = try c.decodeIfPresent(Bool.self, forKey: .requireBiometricStepUp) ?? false
    }
}

// MARK: - Core Structs

public struct ChecklistItem: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let text: String
    public let status: ChecklistStatus
    public let source: ChecklistSource

    public init(id: String, text: String, status: ChecklistStatus, source: ChecklistSource) {
        self.id = id
        self.text = text
        self.status = status
        self.source = source
    }
}

public struct Pane: Codable, Sendable, Identifiable, Hashable {
    public var id: String { paneId }
    public let paneId: String
    public let workspaceId: String
    public let tabId: String
    public let title: String
    public let agent: AgentKind
    public let status: PaneStatus
    public let role: PaneRole?
    public let cwd: String?
    public let model: String?
    public let effort: String?
    public let ctxPct: Double?
    public let quota5h: Double?
    public let quotaWk: Double?
    public let local: Bool
    public let focused: Bool
    public let staleAgyBinary: Bool?
    public let updatedAt: Double

    public init(
        paneId: String,
        workspaceId: String,
        tabId: String,
        title: String,
        agent: AgentKind,
        status: PaneStatus,
        role: PaneRole? = nil,
        cwd: String? = nil,
        model: String? = nil,
        effort: String? = nil,
        ctxPct: Double? = nil,
        quota5h: Double? = nil,
        quotaWk: Double? = nil,
        local: Bool = false,
        focused: Bool = false,
        staleAgyBinary: Bool? = nil,
        updatedAt: Double = 0
    ) {
        self.paneId = paneId
        self.workspaceId = workspaceId
        self.tabId = tabId
        self.title = title
        self.agent = agent
        self.status = status
        self.role = role
        self.cwd = cwd
        self.model = model
        self.effort = effort
        self.ctxPct = ctxPct
        self.quota5h = quota5h
        self.quotaWk = quotaWk
        self.local = local
        self.focused = focused
        self.staleAgyBinary = staleAgyBinary
        self.updatedAt = updatedAt
    }
}

public struct TurnReceipt: Codable, Sendable, Hashable {
    public let durationMs: Double?
    public let toolCount: Int
    public let filesTouched: [String]
    public let linesAdded: Int?
    public let linesRemoved: Int?
    public let ctxBeforePct: Double?
    public let ctxAfterPct: Double?
    public let turnKey: String?

    public init(
        durationMs: Double? = nil,
        toolCount: Int = 0,
        filesTouched: [String] = [],
        linesAdded: Int? = nil,
        linesRemoved: Int? = nil,
        ctxBeforePct: Double? = nil,
        ctxAfterPct: Double? = nil,
        turnKey: String? = nil
    ) {
        self.durationMs = durationMs
        self.toolCount = toolCount
        self.filesTouched = filesTouched
        self.linesAdded = linesAdded
        self.linesRemoved = linesRemoved
        self.ctxBeforePct = ctxBeforePct
        self.ctxAfterPct = ctxAfterPct
        self.turnKey = turnKey
    }

    private enum CodingKeys: String, CodingKey {
        case durationMs, toolCount, filesTouched, linesAdded, linesRemoved, ctxBeforePct, ctxAfterPct, turnKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.durationMs = try c.decodeIfPresent(Double.self, forKey: .durationMs)
        self.toolCount = try c.decodeIfPresent(Int.self, forKey: .toolCount) ?? 0
        self.filesTouched = try c.decodeIfPresent([String].self, forKey: .filesTouched) ?? []
        self.linesAdded = try c.decodeIfPresent(Int.self, forKey: .linesAdded)
        self.linesRemoved = try c.decodeIfPresent(Int.self, forKey: .linesRemoved)
        self.ctxBeforePct = try c.decodeIfPresent(Double.self, forKey: .ctxBeforePct)
        self.ctxAfterPct = try c.decodeIfPresent(Double.self, forKey: .ctxAfterPct)
        self.turnKey = try c.decodeIfPresent(String.self, forKey: .turnKey)
    }
}

public struct FeedItem: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let paneId: String?
    public let role: FeedRole
    public let text: String
    public let at: String
    public let local: Bool
    public let turnReceipt: TurnReceipt?

    public var isTurnReceipt: Bool {
        turnReceipt != nil
    }

    public init(
        id: String,
        paneId: String?,
        role: FeedRole,
        text: String,
        at: String,
        local: Bool,
        turnReceipt: TurnReceipt? = nil
    ) {
        self.id = id
        self.paneId = paneId
        self.role = role
        self.text = text
        self.at = at
        self.local = local
        self.turnReceipt = turnReceipt
    }
}

public enum QueuedPromptMode: String, Codable, Sendable, Hashable {
    case queue
    case steer

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = QueuedPromptMode(rawValue: raw) ?? .queue
    }
}

public struct QueuedPromptItem: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceKey: String
    public let paneId: String?
    public let text: String
    public let mode: QueuedPromptMode
    public let createdAt: String
    public let updatedAt: String
    public let local: Bool

    public init(
        id: String,
        spaceKey: String,
        paneId: String?,
        text: String,
        mode: QueuedPromptMode,
        createdAt: String,
        updatedAt: String,
        local: Bool
    ) {
        self.id = id
        self.spaceKey = spaceKey
        self.paneId = paneId
        self.text = text
        self.mode = mode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.local = local
    }

    private enum CodingKeys: String, CodingKey {
        case id, spaceKey, paneId, text, mode, createdAt, updatedAt, local
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.spaceKey = try c.decodeIfPresent(String.self, forKey: .spaceKey) ?? ""
        self.paneId = try c.decodeIfPresent(String.self, forKey: .paneId)
        self.text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        self.mode = try c.decodeIfPresent(QueuedPromptMode.self, forKey: .mode) ?? .queue
        self.createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        self.updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        // Fail closed on missing privacy flag.
        self.local = try c.decodeIfPresent(Bool.self, forKey: .local) ?? true
    }
}

public struct ArtifactPreview: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceKey: String
    public let kind: ArtifactKind
    public let title: String
    public let relativePath: String
    public let sizeBytes: Int
    public let updatedAt: Double
    public let local: Bool

    public init(
        id: String,
        spaceKey: String,
        kind: ArtifactKind,
        title: String,
        relativePath: String,
        sizeBytes: Int,
        updatedAt: Double,
        local: Bool
    ) {
        self.id = id
        self.spaceKey = spaceKey
        self.kind = kind
        self.title = title
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.updatedAt = updatedAt
        self.local = local
    }
}

public struct Space: Codable, Sendable, Identifiable, Hashable {
    public var id: String { spaceKey }
    public let spaceKey: String
    public let workspaceId: String
    public let number: Int
    public let label: String
    public let isAthena: Bool
    public let focused: Bool
    public let status: PaneStatus
    public let summary: String
    public let checklist: [ChecklistItem]
    public let checklistSource: ChecklistSource
    public let ctxPct: Double?
    public let activeOffload: String?
    public let paneCount: Int
    public let tabCount: Int
    public let openDecisionCount: Int
    public let blockedCount: Int
    public let local: Bool
    public let primaryPaneId: String?
    public let panes: [Pane]
    public let feed: [FeedItem]
    public let artifacts: [ArtifactPreview]
    public let updatedAt: Double
    public let lastFinishedAt: String?
    public let blockedSince: String?
    public let lastLine: String?
    public let gitBranch: String?
    public let queuedPrompts: [QueuedPromptItem]?
    public let feedTotalCount: Int?
    public let feedTruncated: Bool?

    public var activeQueuedPrompts: [QueuedPromptItem] {
        queuedPrompts ?? []
    }

    public var isFeedTruncated: Bool {
        feedTruncated == true
    }

    public var isBlocked: Bool {
        status == .blocked || blockedCount > 0 || (status == .waiting && blockedSince != nil)
    }

    /// True if the Space holds anything private, also when that is only an old private message or a queued
    /// prompt. Decides what is hidden and what may be stored on this device.
    public var isPrivateLocal: Bool {
        isVoiceSealed || feed.contains(where: \.local) || activeQueuedPrompts.contains(where: \.local)
    }

    /// True if the Space or one of its panes is private, which keeps Live Voice out. Same rule as
    /// `isSpacePrivateForRemote` on the server. Old private messages do not count: the server leaves those
    /// out of a call one by one, so they must not lock the microphone of a public Space.
    public var isVoiceSealed: Bool {
        local || panes.contains(where: \.local)
    }

    public var primaryPane: Pane? {
        if let primaryPaneId, let match = panes.first(where: { $0.paneId == primaryPaneId }) {
            return match
        }
        return panes.first
    }

    public var isProtectedSystemSpace: Bool {
        isAthena || isDeskServerSpace
    }

    public var isDeskServerSpace: Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "DESK"
    }

    /// Best live lead pane eligible for one-tap rollover (matches desk-v2 `/api/rollover`).
    /// Permits `ATHENA` and all live non-private Spaces; excludes the protected `DESK` server Space.
    /// Prefers the Space's primary pane or coordinator-role lead pane, and never picks a non-lead worker when primary is ineligible.
    public var rolloverTargetPane: Pane? {
        resolvedRolloverTargetPane(isPrivateLocal: isPrivateLocal)
    }

    /// `rolloverTargetPane` with an already-known `isPrivateLocal`, so callers that computed it once
    /// per snapshot do not scan the feed again (JND-113, A-14).
    func resolvedRolloverTargetPane(isPrivateLocal: Bool) -> Pane? {
        guard !isDeskServerSpace, !isPrivateLocal else { return nil }
        if let primary = primaryPane {
            if Self.isEligibleRolloverPane(primary) {
                return primary
            }
            return panes.first(where: { $0.role == .coordinator && Self.isEligibleRolloverPane($0) })
        }
        if let coordinator = panes.first(where: { $0.role == .coordinator && Self.isEligibleRolloverPane($0) }) {
            return coordinator
        }
        return panes.first(where: Self.isEligibleRolloverPane)
    }

    public var canRollOver: Bool {
        rolloverTargetPane != nil
    }

    /// True when the Space or its active primary pane is actively working/thinking.
    public var isActivelyWorking: Bool {
        status == .working || primaryPane?.status == .working
    }

    private static func isEligibleRolloverPane(_ pane: Pane) -> Bool {
        !pane.local && pane.agent != .shell && pane.agent != .unknown && pane.role != .retired && pane.status != .stopped
    }

    public var supportsNativeCliVoice: Bool {
        guard !isVoiceSealed else { return false }
        return panes.contains {
            $0.agent == .agy && $0.role != .retired && $0.status != .stopped && !$0.local && $0.staleAgyBinary != true
        }
    }

    public init(
        spaceKey: String,
        workspaceId: String,
        number: Int,
        label: String,
        isAthena: Bool,
        focused: Bool,
        status: PaneStatus,
        summary: String,
        checklist: [ChecklistItem],
        checklistSource: ChecklistSource,
        ctxPct: Double?,
        activeOffload: String?,
        paneCount: Int,
        tabCount: Int,
        openDecisionCount: Int,
        blockedCount: Int,
        local: Bool,
        primaryPaneId: String?,
        panes: [Pane],
        feed: [FeedItem],
        artifacts: [ArtifactPreview],
        updatedAt: Double,
        lastFinishedAt: String? = nil,
        blockedSince: String? = nil,
        lastLine: String? = nil,
        gitBranch: String? = nil,
        queuedPrompts: [QueuedPromptItem]? = nil,
        feedTotalCount: Int? = nil,
        feedTruncated: Bool? = nil
    ) {
        self.spaceKey = spaceKey
        self.workspaceId = workspaceId
        self.number = number
        self.label = label
        self.isAthena = isAthena
        self.focused = focused
        self.status = status
        self.summary = summary
        self.checklist = checklist
        self.checklistSource = checklistSource
        self.ctxPct = ctxPct
        self.activeOffload = activeOffload
        self.paneCount = paneCount
        self.tabCount = tabCount
        self.openDecisionCount = openDecisionCount
        self.blockedCount = blockedCount
        self.local = local
        self.primaryPaneId = primaryPaneId
        self.panes = panes
        self.feed = feed
        self.artifacts = artifacts
        self.updatedAt = updatedAt
        self.lastFinishedAt = lastFinishedAt
        self.blockedSince = blockedSince
        self.lastLine = lastLine
        self.gitBranch = gitBranch
        self.queuedPrompts = queuedPrompts
        self.feedTotalCount = feedTotalCount
        self.feedTruncated = feedTruncated
    }
}

public struct DecisionCard: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let space: String
    public let spaceKey: String
    public let boundary: String?
    public let paneId: String?
    public let question: String
    public let text: String
    public let ifYes: String?
    public let ifNo: String?
    public let recommendation: String?
    public let reason: String?
    public let yesDefault: String?
    public let group: Int
    public let groupLabel: String
    public let status: DecisionStatus
    public let local: Bool
    public let since: String?
    public let answeredBy: String?
    public let answer: String?
    public let answeredAt: String?

    public init(
        id: String,
        space: String,
        spaceKey: String,
        boundary: String?,
        paneId: String?,
        question: String,
        text: String,
        ifYes: String?,
        ifNo: String?,
        recommendation: String?,
        reason: String?,
        yesDefault: String?,
        group: Int,
        groupLabel: String,
        status: DecisionStatus,
        local: Bool,
        since: String?,
        answeredBy: String?,
        answer: String?,
        answeredAt: String?
    ) {
        self.id = id
        self.space = space
        self.spaceKey = spaceKey
        self.boundary = boundary
        self.paneId = paneId
        self.question = question
        self.text = text
        self.ifYes = ifYes
        self.ifNo = ifNo
        self.recommendation = recommendation
        self.reason = reason
        self.yesDefault = yesDefault
        self.group = group
        self.groupLabel = groupLabel
        self.status = status
        self.local = local
        self.since = since
        self.answeredBy = answeredBy
        self.answer = answer
        self.answeredAt = answeredAt
    }
}

public struct PromptOption: Codable, Sendable, Identifiable, Hashable {
    public var id: String { "\(key):\(label)" }
    public let key: String
    public let label: String
    public let description: String?
    public let selected: Bool?

    public init(key: String, label: String, description: String? = nil, selected: Bool? = nil) {
        self.key = key
        self.label = label
        self.description = description
        self.selected = selected
    }
}

public struct PermissionPrompt: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceKey: String
    public let spaceLabel: String
    public let paneId: String
    public let agent: AgentKind
    public let promptText: String
    public let kind: PermissionPromptKind
    public let detectedAt: Double
    public let local: Bool
    public let options: [PromptOption]?
    public let allowOther: Bool?

    public var resolvedOptions: [PromptOption] {
        options ?? []
    }

    public var supportsOtherReply: Bool {
        allowOther ?? true
    }

    /// Whether the agenda may offer Allow and Deny. Only a real approval takes them: on an open question
    /// or a menu, Deny can press Escape and cancel the agent, so those get a written reply instead.
    public var offersAllowDeny: Bool {
        kind == .approval
    }

    public init(
        id: String,
        spaceKey: String,
        spaceLabel: String,
        paneId: String,
        agent: AgentKind,
        promptText: String,
        kind: PermissionPromptKind,
        detectedAt: Double,
        local: Bool,
        options: [PromptOption]? = nil,
        allowOther: Bool? = nil
    ) {
        self.id = id
        self.spaceKey = spaceKey
        self.spaceLabel = spaceLabel
        self.paneId = paneId
        self.agent = agent
        self.promptText = promptText
        self.kind = kind
        self.detectedAt = detectedAt
        self.local = local
        self.options = options
        self.allowOther = allowOther
    }
}

public struct RolloverCandidate: Codable, Sendable, Identifiable, Hashable {
    public var id: String { "\(workspaceId):\(paneId)" }
    public let spaceKey: String
    public let workspaceId: String
    public let label: String
    public let paneId: String
    public let ctxPct: Double?
    public let staleMinutes: Double
    public let reason: String
    public let handoverPath: String
    public let hasHandoverFile: Bool
    public let suggestedLabel: String

    public init(
        spaceKey: String,
        workspaceId: String,
        label: String,
        paneId: String,
        ctxPct: Double?,
        staleMinutes: Double,
        reason: String,
        handoverPath: String,
        hasHandoverFile: Bool,
        suggestedLabel: String
    ) {
        self.spaceKey = spaceKey
        self.workspaceId = workspaceId
        self.label = label
        self.paneId = paneId
        self.ctxPct = ctxPct
        self.staleMinutes = staleMinutes
        self.reason = reason
        self.handoverPath = handoverPath
        self.hasHandoverFile = hasHandoverFile
        self.suggestedLabel = suggestedLabel
    }
}

public struct VoiceEngineStatus: Codable, Sendable, Hashable {
    public let engine: VoiceEngineKind
    public let label: String
    public let ready: Bool
    public let isCloud: Bool
    public let audioOut: VoiceAudioOutKind
    public let hint: String
    /// The voice the server uses unless a call asks for another of `voices`. Gemini Live only.
    public let voiceName: String?
    /// The voices a call may ask for; `nil` when the engine offers no choice.
    public let voices: [String]?
    /// How fast the voice talks unless a call asks for another of `speakingRates`. Gemini Live only.
    public let speakingRate: String?
    public let speakingRates: [String]?

    public static let standby = VoiceEngineStatus(
        engine: .unconfigured,
        label: "Voice standby",
        ready: false,
        isCloud: false,
        audioOut: .pcm16,
        hint: "Waiting for Desk v2 snapshot"
    )

    public init(
        engine: VoiceEngineKind,
        label: String,
        ready: Bool,
        isCloud: Bool,
        audioOut: VoiceAudioOutKind,
        hint: String,
        voiceName: String? = nil,
        voices: [String]? = nil,
        speakingRate: String? = nil,
        speakingRates: [String]? = nil
    ) {
        self.engine = engine
        self.label = label
        self.ready = ready
        self.isCloud = isCloud
        self.audioOut = audioOut
        self.hint = hint
        self.voiceName = voiceName
        self.voices = voices
        self.speakingRate = speakingRate
        self.speakingRates = speakingRates
    }
}

public struct VoicePendingConfirm: Codable, Sendable, Identifiable, Hashable {
    public var id: String { confirmId }
    public let confirmId: String
    public let kind: VoiceConfirmKind
    public let space: String
    public let paneId: String?
    public let decisionId: String?
    public let question: String?
    public let text: String
    public let yes: Bool
    public let boundary: String?
    public let expiresAt: Double

    public init(
        confirmId: String,
        kind: VoiceConfirmKind,
        space: String,
        paneId: String?,
        decisionId: String?,
        question: String?,
        text: String,
        yes: Bool,
        boundary: String?,
        expiresAt: Double
    ) {
        self.confirmId = confirmId
        self.kind = kind
        self.space = space
        self.paneId = paneId
        self.decisionId = decisionId
        self.question = question
        self.text = text
        self.yes = yes
        self.boundary = boundary
        self.expiresAt = expiresAt
    }

    /// What the card asks for. A `send` with the `voice_dispatch` boundary starts work on a Space's agent.
    public var cardTitle: String {
        if kind == .decision { return "CONFIRM DECISION" }
        return boundary == "voice_dispatch" ? "CONFIRM TASK" : "CONFIRM VOICE SEND"
    }
}

public struct VoiceLine: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let role: VoiceLineRole
    public let text: String
    public let at: Double

    public init(id: String, role: VoiceLineRole, text: String, at: Double) {
        self.id = id
        self.role = role
        self.text = text
        self.at = at
    }
}

// MARK: - Telemetry

public struct MachineAgentByKind: Codable, Sendable, Hashable {
    public let agy: Int
    public let claude: Int
    public let codex: Int
    public let other: Int

    public init(agy: Int, claude: Int, codex: Int, other: Int) {
        self.agy = agy
        self.claude = claude
        self.codex = codex
        self.other = other
    }
}

public struct MachineAgentCounts: Codable, Sendable, Hashable {
    public let total: Int
    public let working: Int
    public let waiting: Int
    public let blocked: Int
    public let idle: Int
    public let byKind: MachineAgentByKind

    public init(total: Int, working: Int, waiting: Int, blocked: Int, idle: Int, byKind: MachineAgentByKind) {
        self.total = total
        self.working = working
        self.waiting = waiting
        self.blocked = blocked
        self.idle = idle
        self.byKind = byKind
    }
}

public struct MachineTelemetry: Codable, Sendable, Identifiable, Hashable {
    public var id: String { label }
    public let label: String
    public let isLocal: Bool
    public let reachable: Bool
    public let health: MachineHealth
    public let mode: MachineMode?
    public let memFreeGb: Double?
    public let diskFreeGb: Double?
    public let floorGb: Double?
    public let load1m: Double?
    public let cpus: Int?
    public let jobs: Int?
    public let suites: Int?
    public let containers: Int?
    public let agents: MachineAgentCounts?
    public let runningWork: [String]
    public let error: String?
    public let ageS: Double?

    public init(
        label: String,
        isLocal: Bool,
        reachable: Bool,
        health: MachineHealth,
        mode: MachineMode?,
        memFreeGb: Double?,
        diskFreeGb: Double?,
        floorGb: Double?,
        load1m: Double?,
        cpus: Int?,
        jobs: Int?,
        suites: Int?,
        containers: Int?,
        agents: MachineAgentCounts?,
        runningWork: [String],
        error: String?,
        ageS: Double?
    ) {
        self.label = label
        self.isLocal = isLocal
        self.reachable = reachable
        self.health = health
        self.mode = mode
        self.memFreeGb = memFreeGb
        self.diskFreeGb = diskFreeGb
        self.floorGb = floorGb
        self.load1m = load1m
        self.cpus = cpus
        self.jobs = jobs
        self.suites = suites
        self.containers = containers
        self.agents = agents
        self.runningWork = runningWork
        self.error = error
        self.ageS = ageS
    }
}

public struct GcpBurstTelemetry: Codable, Sendable, Hashable {
    public let configured: Bool
    public let running: Int
    public let stopped: Int
    public let hourlyUsd: Double
    public let mtdUsd: Double
    public let capUsd: Double
    public let error: String?
    public let ageS: Double?

    public static let empty = GcpBurstTelemetry(
        configured: false,
        running: 0,
        stopped: 0,
        hourlyUsd: 0,
        mtdUsd: 0,
        capUsd: 0,
        error: nil,
        ageS: nil
    )

    public init(
        configured: Bool,
        running: Int,
        stopped: Int,
        hourlyUsd: Double,
        mtdUsd: Double,
        capUsd: Double,
        error: String?,
        ageS: Double?
    ) {
        self.configured = configured
        self.running = running
        self.stopped = stopped
        self.hourlyUsd = hourlyUsd
        self.mtdUsd = mtdUsd
        self.capUsd = capUsd
        self.error = error
        self.ageS = ageS
    }
}

public struct QuotaAccountTelemetry: Codable, Sendable, Identifiable, Hashable {
    public var id: String { account.rawValue }
    public let account: QuotaAccountKey
    public let label: String
    public let state: QuotaState
    public let sessionPct: Double?
    public let sessionResetAt: String?
    public let weekPct: Double?
    public let weekResetAt: String?
    public let ageS: Double?
    public let stale: Bool
    public let reason: String?

    public init(
        account: QuotaAccountKey,
        label: String,
        state: QuotaState,
        sessionPct: Double?,
        sessionResetAt: String?,
        weekPct: Double?,
        weekResetAt: String?,
        ageS: Double?,
        stale: Bool,
        reason: String?
    ) {
        self.account = account
        self.label = label
        self.state = state
        self.sessionPct = sessionPct
        self.sessionResetAt = sessionResetAt
        self.weekPct = weekPct
        self.weekResetAt = weekResetAt
        self.ageS = ageS
        self.stale = stale
        self.reason = reason
    }
}

public struct LicenceRouteTelemetry: Codable, Sendable, Identifiable, Hashable {
    public var id: String { route.rawValue }
    public let route: QuotaAccountKey
    public let label: String
    public let status: LicenceRouteStatus
    public let goesTo: String
    public let account: String
    public let weekPct: Double?
    public let weekResetAt: String?
    public let ageS: Double?

    public init(
        route: QuotaAccountKey,
        label: String,
        status: LicenceRouteStatus,
        goesTo: String,
        account: String,
        weekPct: Double?,
        weekResetAt: String?,
        ageS: Double?
    ) {
        self.route = route
        self.label = label
        self.status = status
        self.goesTo = goesTo
        self.account = account
        self.weekPct = weekPct
        self.weekResetAt = weekResetAt
        self.ageS = ageS
    }
}

public struct TokenDayTelemetry: Codable, Sendable, Identifiable, Hashable {
    public var id: String { day }
    public let day: String
    public let claudeTokens: Double?
    public let codexTokens: Double?
    public let agyTokens: Double?
    public let totalTokens: Double?
    public let partial: Bool

    public init(
        day: String,
        claudeTokens: Double?,
        codexTokens: Double?,
        agyTokens: Double?,
        totalTokens: Double?,
        partial: Bool
    ) {
        self.day = day
        self.claudeTokens = claudeTokens
        self.codexTokens = codexTokens
        self.agyTokens = agyTokens
        self.totalTokens = totalTokens
        self.partial = partial
    }
}

public struct MacAudioRoute: Codable, Sendable, Hashable {
    public let input: String?
    public let output: String?
    public let blackholeActive: Bool
    public let updatedAt: Double

    public init(input: String?, output: String?, blackholeActive: Bool, updatedAt: Double) {
        self.input = input
        self.output = output
        self.blackholeActive = blackholeActive
        self.updatedAt = updatedAt
    }
}

public struct SpaceBurnTelemetry: Codable, Sendable, Identifiable, Hashable {
    public var id: String { spaceKey }
    public let spaceKey: String
    public let label: String
    public let agent: AgentKind
    public let tokens5h: Double
    public let tokens30m: Double
    public let sharePct: Double
    public let local: Bool

    public init(
        spaceKey: String,
        label: String,
        agent: AgentKind,
        tokens5h: Double,
        tokens30m: Double,
        sharePct: Double,
        local: Bool
    ) {
        self.spaceKey = spaceKey
        self.label = label
        self.agent = agent
        self.tokens5h = tokens5h
        self.tokens30m = tokens30m
        self.sharePct = sharePct
        self.local = local
    }

    private enum CodingKeys: String, CodingKey {
        case spaceKey, label, agent, tokens5h, tokens30m, sharePct, local
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.spaceKey = try c.decodeIfPresent(String.self, forKey: .spaceKey) ?? ""
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? "Space"
        self.agent = try c.decodeIfPresent(AgentKind.self, forKey: .agent) ?? .unknown
        self.tokens5h = try c.decodeIfPresent(Double.self, forKey: .tokens5h) ?? 0
        self.tokens30m = try c.decodeIfPresent(Double.self, forKey: .tokens30m) ?? 0
        self.sharePct = try c.decodeIfPresent(Double.self, forKey: .sharePct) ?? 0
        // Fail closed on missing privacy flag.
        self.local = try c.decodeIfPresent(Bool.self, forKey: .local) ?? true
    }
}

public struct QuotaBurnWindow: Codable, Sendable, Identifiable, Hashable {
    public var id: String { "\(account.rawValue):\(label)" }
    public let account: QuotaAccountKey
    public let label: String
    public let currentPct: Double?
    public let burnPctPerHour: Double?
    public let projectedRunOutAt: String?
    public let minutesToRunOut: Double?
    public let resetAt: String?

    public init(
        account: QuotaAccountKey,
        label: String,
        currentPct: Double? = nil,
        burnPctPerHour: Double? = nil,
        projectedRunOutAt: String? = nil,
        minutesToRunOut: Double? = nil,
        resetAt: String? = nil
    ) {
        self.account = account
        self.label = label
        self.currentPct = currentPct
        self.burnPctPerHour = burnPctPerHour
        self.projectedRunOutAt = projectedRunOutAt
        self.minutesToRunOut = minutesToRunOut
        self.resetAt = resetAt
    }

    private enum CodingKeys: String, CodingKey {
        case account, label, currentPct, burnPctPerHour, projectedRunOutAt, minutesToRunOut, resetAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.account = try c.decodeIfPresent(QuotaAccountKey.self, forKey: .account) ?? .unknown
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        self.currentPct = try c.decodeIfPresent(Double.self, forKey: .currentPct)
        self.burnPctPerHour = try c.decodeIfPresent(Double.self, forKey: .burnPctPerHour)
        self.projectedRunOutAt = try c.decodeIfPresent(String.self, forKey: .projectedRunOutAt)
        self.minutesToRunOut = try c.decodeIfPresent(Double.self, forKey: .minutesToRunOut)
        self.resetAt = try c.decodeIfPresent(String.self, forKey: .resetAt)
    }
}

public struct QuotaBurnTelemetry: Codable, Sendable, Hashable {
    public let updatedAt: Double
    public let windowHours: Double
    public let paceMinutes: Double
    public let totalTokens5h: Double
    public let spaces: [SpaceBurnTelemetry]
    public let windows: [QuotaBurnWindow]
    public let partial: Bool

    public init(
        updatedAt: Double,
        windowHours: Double,
        paceMinutes: Double,
        totalTokens5h: Double,
        spaces: [SpaceBurnTelemetry],
        windows: [QuotaBurnWindow],
        partial: Bool
    ) {
        self.updatedAt = updatedAt
        self.windowHours = windowHours
        self.paceMinutes = paceMinutes
        self.totalTokens5h = totalTokens5h
        self.spaces = spaces
        self.windows = windows
        self.partial = partial
    }

    private enum CodingKeys: String, CodingKey {
        case updatedAt, windowHours, paceMinutes, totalTokens5h, spaces, windows, partial
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
        self.windowHours = try c.decodeIfPresent(Double.self, forKey: .windowHours) ?? 5
        self.paceMinutes = try c.decodeIfPresent(Double.self, forKey: .paceMinutes) ?? 30
        self.totalTokens5h = try c.decodeIfPresent(Double.self, forKey: .totalTokens5h) ?? 0
        self.spaces = try c.decodeIfPresent([SpaceBurnTelemetry].self, forKey: .spaces) ?? []
        self.windows = try c.decodeIfPresent([QuotaBurnWindow].self, forKey: .windows) ?? []
        self.partial = try c.decodeIfPresent(Bool.self, forKey: .partial) ?? false
    }
}

public struct TokenPeakDayTelemetry: Codable, Sendable, Hashable {
    public let day: String
    public let totalTokens: Double

    public init(day: String, totalTokens: Double) {
        self.day = day
        self.totalTokens = totalTokens
    }

    private enum CodingKeys: String, CodingKey {
        case day, totalTokens, tokens
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let dayString = try? single.decode(String.self) {
            self.day = dayString
            self.totalTokens = 0
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
        if let total = try c.decodeIfPresent(Double.self, forKey: .totalTokens) {
            self.totalTokens = total
        } else {
            self.totalTokens = try c.decodeIfPresent(Double.self, forKey: .tokens) ?? 0
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(day, forKey: .day)
        try c.encode(totalTokens, forKey: .totalTokens)
    }
}

public struct TokenSummary30dTelemetry: Codable, Sendable, Hashable {
    public let windowDays: Int
    public let totalTokens: Double
    public let claudeTokens: Double
    public let codexTokens: Double
    public let agyTokens: Double
    public let activeDays: Int
    public let avgDailyTokens: Double
    public let peakDay: TokenPeakDayTelemetry?
    public let days: [TokenDayTelemetry]
    public let reason: String?

    public init(
        windowDays: Int = 30,
        totalTokens: Double = 0,
        claudeTokens: Double = 0,
        codexTokens: Double = 0,
        agyTokens: Double = 0,
        activeDays: Int = 0,
        avgDailyTokens: Double = 0,
        peakDay: TokenPeakDayTelemetry? = nil,
        days: [TokenDayTelemetry] = [],
        reason: String? = nil
    ) {
        self.windowDays = windowDays
        self.totalTokens = totalTokens
        self.claudeTokens = claudeTokens
        self.codexTokens = codexTokens
        self.agyTokens = agyTokens
        self.activeDays = activeDays
        self.avgDailyTokens = avgDailyTokens
        self.peakDay = peakDay
        self.days = days
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case windowDays, totalTokens, claudeTokens, codexTokens, agyTokens
        case activeDays, avgDailyTokens, peakDay, days, reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.windowDays = try c.decodeIfPresent(Int.self, forKey: .windowDays) ?? 30
        self.totalTokens = try c.decodeIfPresent(Double.self, forKey: .totalTokens) ?? 0
        self.claudeTokens = try c.decodeIfPresent(Double.self, forKey: .claudeTokens) ?? 0
        self.codexTokens = try c.decodeIfPresent(Double.self, forKey: .codexTokens) ?? 0
        self.agyTokens = try c.decodeIfPresent(Double.self, forKey: .agyTokens) ?? 0
        self.activeDays = try c.decodeIfPresent(Int.self, forKey: .activeDays) ?? 0
        self.avgDailyTokens = try c.decodeIfPresent(Double.self, forKey: .avgDailyTokens) ?? 0
        self.peakDay = try c.decodeIfPresent(TokenPeakDayTelemetry.self, forKey: .peakDay)
        self.days = try c.decodeIfPresent([TokenDayTelemetry].self, forKey: .days) ?? []
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason)
    }
}

public struct LicensePoolAccountTelemetry: Codable, Sendable, Identifiable, Hashable {
    public var id: String { accountId ?? label }
    public let accountId: String?
    public let label: String
    public let planLabel: String?
    public let ready: Bool
    public let reason: String?
    public let subscriptionState: String?
    public let subscriptionExpiresAt: String?
    public let fiveHourPct: Double?
    public let fiveHourResetsAt: String?
    public let weeklyPct: Double?
    public let weeklyResetsAt: String?
    public let modelPct: Double?
    public let modelResetsAt: String?
    public let bankedResetCount: Int?
    public let cappedModels: [String]
    public let observedAt: String?
    public let stale: Bool

    public init(
        accountId: String? = nil,
        label: String,
        planLabel: String? = nil,
        ready: Bool,
        reason: String? = nil,
        subscriptionState: String? = nil,
        subscriptionExpiresAt: String? = nil,
        fiveHourPct: Double? = nil,
        fiveHourResetsAt: String? = nil,
        weeklyPct: Double? = nil,
        weeklyResetsAt: String? = nil,
        modelPct: Double? = nil,
        modelResetsAt: String? = nil,
        bankedResetCount: Int? = nil,
        cappedModels: [String] = [],
        observedAt: String? = nil,
        stale: Bool = false
    ) {
        self.accountId = accountId
        self.label = label
        self.planLabel = planLabel
        self.ready = ready
        self.reason = reason
        self.subscriptionState = subscriptionState
        self.subscriptionExpiresAt = subscriptionExpiresAt
        self.fiveHourPct = fiveHourPct
        self.fiveHourResetsAt = fiveHourResetsAt
        self.weeklyPct = weeklyPct
        self.weeklyResetsAt = weeklyResetsAt
        self.modelPct = modelPct
        self.modelResetsAt = modelResetsAt
        self.bankedResetCount = bankedResetCount
        self.cappedModels = cappedModels
        self.observedAt = observedAt
        self.stale = stale
    }

    private enum CodingKeys: String, CodingKey {
        case id, accountId, label, planLabel, ready, reason, subscriptionState, subscriptionExpiresAt
        case fiveHourPct, fiveHourResetsAt, weeklyPct, weeklyResetsAt
        case modelPct, modelResetsAt, bankedResetCount, cappedModels, observedAt, stale
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = try c.decodeIfPresent(String.self, forKey: .accountId)
            ?? c.decodeIfPresent(String.self, forKey: .id)
        self.accountId = decodedId
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? decodedId ?? "Account"
        self.planLabel = try c.decodeIfPresent(String.self, forKey: .planLabel)
        self.ready = try c.decodeIfPresent(Bool.self, forKey: .ready) ?? false
        self.reason = try c.decodeIfPresent(String.self, forKey: .reason)
        self.subscriptionState = try c.decodeIfPresent(String.self, forKey: .subscriptionState)
        self.subscriptionExpiresAt = try c.decodeIfPresent(String.self, forKey: .subscriptionExpiresAt)
        self.fiveHourPct = try c.decodeIfPresent(Double.self, forKey: .fiveHourPct)
        self.fiveHourResetsAt = try c.decodeIfPresent(String.self, forKey: .fiveHourResetsAt)
        self.weeklyPct = try c.decodeIfPresent(Double.self, forKey: .weeklyPct)
        self.weeklyResetsAt = try c.decodeIfPresent(String.self, forKey: .weeklyResetsAt)
        self.modelPct = try c.decodeIfPresent(Double.self, forKey: .modelPct)
        self.modelResetsAt = try c.decodeIfPresent(String.self, forKey: .modelResetsAt)
        self.bankedResetCount = try c.decodeIfPresent(Int.self, forKey: .bankedResetCount)
        self.cappedModels = try c.decodeIfPresent([String].self, forKey: .cappedModels) ?? []
        self.observedAt = try c.decodeIfPresent(String.self, forKey: .observedAt)
        self.stale = try c.decodeIfPresent(Bool.self, forKey: .stale) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(accountId, forKey: .accountId)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(planLabel, forKey: .planLabel)
        try c.encode(ready, forKey: .ready)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(subscriptionState, forKey: .subscriptionState)
        try c.encodeIfPresent(subscriptionExpiresAt, forKey: .subscriptionExpiresAt)
        try c.encodeIfPresent(fiveHourPct, forKey: .fiveHourPct)
        try c.encodeIfPresent(fiveHourResetsAt, forKey: .fiveHourResetsAt)
        try c.encodeIfPresent(weeklyPct, forKey: .weeklyPct)
        try c.encodeIfPresent(weeklyResetsAt, forKey: .weeklyResetsAt)
        try c.encodeIfPresent(modelPct, forKey: .modelPct)
        try c.encodeIfPresent(modelResetsAt, forKey: .modelResetsAt)
        try c.encodeIfPresent(bankedResetCount, forKey: .bankedResetCount)
        try c.encode(cappedModels, forKey: .cappedModels)
        try c.encodeIfPresent(observedAt, forKey: .observedAt)
        try c.encode(stale, forKey: .stale)
    }
}

public struct LicensePoolProviderTelemetry: Codable, Sendable, Identifiable, Hashable {
    public var id: String { provider.isEmpty ? displayName : provider }
    public let provider: String
    public let displayName: String
    public let mode: String?
    public let readyCount: Int
    public let totalCount: Int
    public let accounts: [LicensePoolAccountTelemetry]

    /// Convenience alias for callers expecting `label`.
    public var label: String { displayName }

    public init(
        provider: String,
        displayName: String,
        mode: String? = nil,
        readyCount: Int? = nil,
        totalCount: Int? = nil,
        accounts: [LicensePoolAccountTelemetry]
    ) {
        self.provider = provider
        self.displayName = displayName
        self.mode = mode
        self.accounts = accounts
        self.readyCount = readyCount ?? accounts.filter(\.ready).count
        self.totalCount = totalCount ?? accounts.count
    }

    private enum CodingKeys: String, CodingKey {
        case provider, id, key, displayName, label, mode, readyCount, totalCount, accounts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedProvider = try c.decodeIfPresent(String.self, forKey: .provider)
            ?? c.decodeIfPresent(String.self, forKey: .id)
            ?? c.decodeIfPresent(String.self, forKey: .key)
            ?? ""
        let decodedDisplayName = try c.decodeIfPresent(String.self, forKey: .displayName)
            ?? c.decodeIfPresent(String.self, forKey: .label)
            ?? (decodedProvider.isEmpty ? "Provider" : decodedProvider.capitalized)
        let decodedAccounts = try c.decodeIfPresent([LicensePoolAccountTelemetry].self, forKey: .accounts) ?? []
        self.provider = decodedProvider.isEmpty ? decodedDisplayName.lowercased() : decodedProvider
        self.displayName = decodedDisplayName
        self.mode = try c.decodeIfPresent(String.self, forKey: .mode)
        self.accounts = decodedAccounts
        self.readyCount = try c.decodeIfPresent(Int.self, forKey: .readyCount) ?? decodedAccounts.filter(\.ready).count
        self.totalCount = try c.decodeIfPresent(Int.self, forKey: .totalCount) ?? decodedAccounts.count
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(provider, forKey: .provider)
        try c.encode(displayName, forKey: .displayName)
        try c.encodeIfPresent(mode, forKey: .mode)
        try c.encode(readyCount, forKey: .readyCount)
        try c.encode(totalCount, forKey: .totalCount)
        try c.encode(accounts, forKey: .accounts)
    }
}

public struct LicensePoolTelemetry: Codable, Sendable, Hashable {
    public let updatedAt: Double
    public let error: String?
    public let providers: [LicensePoolProviderTelemetry]

    public var totalReadyCount: Int {
        providers.reduce(0) { $0 + $1.readyCount }
    }

    public var totalAccountCount: Int {
        providers.reduce(0) { $0 + $1.totalCount }
    }

    public init(
        updatedAt: Double = 0,
        error: String? = nil,
        providers: [LicensePoolProviderTelemetry] = []
    ) {
        self.updatedAt = updatedAt
        self.error = error
        self.providers = providers
    }

    private enum CodingKeys: String, CodingKey {
        case updatedAt, error, providers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.updatedAt = try c.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0
        self.error = try c.decodeIfPresent(String.self, forKey: .error)
        self.providers = try c.decodeIfPresent([LicensePoolProviderTelemetry].self, forKey: .providers) ?? []
    }
}

public struct TechStatsTelemetry: Codable, Sendable, Hashable {
    public let serverUptimeS: Double
    public let serverGitSha: String?
    public let nodeVersion: String?
    public let serverRssMb: Double?
    public let localWsClients: Int
    public let remoteWsClients: Int
    public let pairedDeviceCount: Int
    public let snapshotRefreshMs: Double?
    public let spacesTotal: Int
    public let panesByAgent: [String: Int]
    public let panesByStatus: [String: Int]
    public let herdrOnline: Bool
    public let voiceEngine: String?
    public let activeVoiceSessions: Int

    public var totalWsClients: Int {
        localWsClients + remoteWsClients
    }

    public var totalPanes: Int {
        let byAgentSum = panesByAgent.values.reduce(0, +)
        if byAgentSum > 0 { return byAgentSum }
        return panesByStatus.values.reduce(0, +)
    }

    public init(
        serverUptimeS: Double = 0,
        serverGitSha: String? = nil,
        nodeVersion: String? = nil,
        serverRssMb: Double? = nil,
        localWsClients: Int = 0,
        remoteWsClients: Int = 0,
        pairedDeviceCount: Int = 0,
        snapshotRefreshMs: Double? = nil,
        spacesTotal: Int = 0,
        panesByAgent: [String: Int] = [:],
        panesByStatus: [String: Int] = [:],
        herdrOnline: Bool = false,
        voiceEngine: String? = nil,
        activeVoiceSessions: Int = 0
    ) {
        self.serverUptimeS = serverUptimeS
        self.serverGitSha = serverGitSha
        self.nodeVersion = nodeVersion
        self.serverRssMb = serverRssMb
        self.localWsClients = localWsClients
        self.remoteWsClients = remoteWsClients
        self.pairedDeviceCount = pairedDeviceCount
        self.snapshotRefreshMs = snapshotRefreshMs
        self.spacesTotal = spacesTotal
        self.panesByAgent = panesByAgent
        self.panesByStatus = panesByStatus
        self.herdrOnline = herdrOnline
        self.voiceEngine = voiceEngine
        self.activeVoiceSessions = activeVoiceSessions
    }

    private enum CodingKeys: String, CodingKey {
        case serverUptimeS, serverGitSha, nodeVersion, serverRssMb
        case localWsClients, remoteWsClients, pairedDeviceCount, snapshotRefreshMs
        case spacesTotal, panesByAgent, panesByStatus, herdrOnline
        case voiceEngine, activeVoiceSessions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.serverUptimeS = try c.decodeIfPresent(Double.self, forKey: .serverUptimeS) ?? 0
        self.serverGitSha = try c.decodeIfPresent(String.self, forKey: .serverGitSha)
        self.nodeVersion = try c.decodeIfPresent(String.self, forKey: .nodeVersion)
        self.serverRssMb = try c.decodeIfPresent(Double.self, forKey: .serverRssMb)
        self.localWsClients = try c.decodeIfPresent(Int.self, forKey: .localWsClients) ?? 0
        self.remoteWsClients = try c.decodeIfPresent(Int.self, forKey: .remoteWsClients) ?? 0
        self.pairedDeviceCount = try c.decodeIfPresent(Int.self, forKey: .pairedDeviceCount) ?? 0
        self.snapshotRefreshMs = try c.decodeIfPresent(Double.self, forKey: .snapshotRefreshMs)
        self.spacesTotal = try c.decodeIfPresent(Int.self, forKey: .spacesTotal) ?? 0
        self.panesByAgent = try c.decodeIfPresent([String: Int].self, forKey: .panesByAgent) ?? [:]
        self.panesByStatus = try c.decodeIfPresent([String: Int].self, forKey: .panesByStatus) ?? [:]
        self.herdrOnline = try c.decodeIfPresent(Bool.self, forKey: .herdrOnline) ?? false
        self.voiceEngine = try c.decodeIfPresent(String.self, forKey: .voiceEngine)
        self.activeVoiceSessions = try c.decodeIfPresent(Int.self, forKey: .activeVoiceSessions) ?? 0
    }
}

public struct FleetTelemetry: Codable, Sendable, Hashable {
    public let updatedAt: Double
    public let machines: [MachineTelemetry]
    public let gcpBurst: GcpBurstTelemetry
    public let quotas: [QuotaAccountTelemetry]
    public let licences: [LicenceRouteTelemetry]
    public let tokenDays: [TokenDayTelemetry]
    public let weeklyTotalTokens: Double
    public let ledgerReason: String?
    public let audioRoute: MacAudioRoute?
    public let quotaBurn: QuotaBurnTelemetry?
    public let tokenSummary30d: TokenSummary30dTelemetry?
    public let licensePool: LicensePoolTelemetry?
    public let techStats: TechStatsTelemetry?

    public static let empty = FleetTelemetry(
        updatedAt: 0,
        machines: [],
        gcpBurst: .empty,
        quotas: [],
        licences: [],
        tokenDays: [],
        weeklyTotalTokens: 0,
        ledgerReason: nil,
        audioRoute: nil,
        quotaBurn: nil,
        tokenSummary30d: nil,
        licensePool: nil,
        techStats: nil
    )

    public init(
        updatedAt: Double,
        machines: [MachineTelemetry],
        gcpBurst: GcpBurstTelemetry,
        quotas: [QuotaAccountTelemetry],
        licences: [LicenceRouteTelemetry],
        tokenDays: [TokenDayTelemetry],
        weeklyTotalTokens: Double,
        ledgerReason: String?,
        audioRoute: MacAudioRoute? = nil,
        quotaBurn: QuotaBurnTelemetry? = nil,
        tokenSummary30d: TokenSummary30dTelemetry? = nil,
        licensePool: LicensePoolTelemetry? = nil,
        techStats: TechStatsTelemetry? = nil
    ) {
        self.updatedAt = updatedAt
        self.machines = machines
        self.gcpBurst = gcpBurst
        self.quotas = quotas
        self.licences = licences
        self.tokenDays = tokenDays
        self.weeklyTotalTokens = weeklyTotalTokens
        self.ledgerReason = ledgerReason
        self.audioRoute = audioRoute
        self.quotaBurn = quotaBurn
        self.tokenSummary30d = tokenSummary30d
        self.licensePool = licensePool
        self.techStats = techStats
    }

    private enum CodingKeys: String, CodingKey {
        case updatedAt, machines, gcpBurst, quotas, licences, tokenDays
        case weeklyTotalTokens, ledgerReason, audioRoute, quotaBurn
        case tokenSummary30d, licensePool, techStats
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.updatedAt = try c.decode(Double.self, forKey: .updatedAt)
        self.machines = try c.decode([MachineTelemetry].self, forKey: .machines)
        self.gcpBurst = try c.decode(GcpBurstTelemetry.self, forKey: .gcpBurst)
        self.quotas = try c.decode([QuotaAccountTelemetry].self, forKey: .quotas)
        self.licences = try c.decode([LicenceRouteTelemetry].self, forKey: .licences)
        self.tokenDays = try c.decode([TokenDayTelemetry].self, forKey: .tokenDays)
        self.weeklyTotalTokens = try c.decode(Double.self, forKey: .weeklyTotalTokens)
        self.ledgerReason = try c.decodeIfPresent(String.self, forKey: .ledgerReason)
        self.audioRoute = (try? c.decodeIfPresent(MacAudioRoute.self, forKey: .audioRoute)) ?? nil
        self.quotaBurn = (try? c.decodeIfPresent(QuotaBurnTelemetry.self, forKey: .quotaBurn)) ?? nil
        self.tokenSummary30d = (try? c.decodeIfPresent(TokenSummary30dTelemetry.self, forKey: .tokenSummary30d)) ?? nil
        self.licensePool = (try? c.decodeIfPresent(LicensePoolTelemetry.self, forKey: .licensePool)) ?? nil
        self.techStats = (try? c.decodeIfPresent(TechStatsTelemetry.self, forKey: .techStats)) ?? nil
    }
}

// MARK: - Daily Task & Review Queue

public enum ReviewQueueKind: String, Codable, Sendable, Hashable {
    case review
    case decision
    case blocker
    case task

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ReviewQueueKind(rawValue: raw.lowercased()) ?? .task
    }
}

public enum ReviewQueueStatus: String, Codable, Sendable, Hashable {
    case open
    case done
    case dismissed

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ReviewQueueStatus(rawValue: raw.lowercased()) ?? .dismissed
    }
}

public enum ReviewQueuePriority: String, Codable, Sendable, Hashable {
    case high
    case normal

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ReviewQueuePriority(rawValue: raw.lowercased()) ?? .normal
    }
}

public struct ReviewQueueItem: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let kind: ReviewQueueKind
    public let source: String?
    public let status: ReviewQueueStatus
    public let priority: ReviewQueuePriority
    public let spaceId: String?
    public let spaceLabel: String?
    public let linkPath: String?
    public let updatedAt: Double
    public let local: Bool

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        kind: ReviewQueueKind = .task,
        source: String? = nil,
        status: ReviewQueueStatus = .open,
        priority: ReviewQueuePriority = .normal,
        spaceId: String? = nil,
        spaceLabel: String? = nil,
        linkPath: String? = nil,
        updatedAt: Double = 0,
        local: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.source = source
        self.status = status
        self.priority = priority
        self.spaceId = spaceId
        self.spaceLabel = spaceLabel
        self.linkPath = linkPath
        self.updatedAt = updatedAt
        self.local = local
    }

    public func withStatus(_ newStatus: ReviewQueueStatus, updatedAt newUpdatedAt: Double? = nil) -> ReviewQueueItem {
        ReviewQueueItem(
            id: id,
            title: title,
            subtitle: subtitle,
            kind: kind,
            source: source,
            status: newStatus,
            priority: priority,
            spaceId: spaceId,
            spaceLabel: spaceLabel,
            linkPath: linkPath,
            updatedAt: newUpdatedAt ?? updatedAt,
            local: local
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, kind, source, status, priority
        case spaceId, spaceKey, spaceLabel, linkPath, updatedAt, local
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled"
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        self.kind = try c.decodeIfPresent(ReviewQueueKind.self, forKey: .kind) ?? .task
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
        self.status = try c.decodeIfPresent(ReviewQueueStatus.self, forKey: .status) ?? .open
        self.priority = try c.decodeIfPresent(ReviewQueuePriority.self, forKey: .priority) ?? .normal
        self.spaceId = try c.decodeIfPresent(String.self, forKey: .spaceId)
            ?? c.decodeIfPresent(String.self, forKey: .spaceKey)
        self.spaceLabel = try c.decodeIfPresent(String.self, forKey: .spaceLabel)
        self.linkPath = try c.decodeIfPresent(String.self, forKey: .linkPath)
        if let epoch = try? c.decodeIfPresent(Double.self, forKey: .updatedAt) {
            self.updatedAt = epoch
        } else if let iso = try? c.decodeIfPresent(String.self, forKey: .updatedAt),
                  let parsed = SpaceAttentionEvaluator.parseTimestamp(iso)
        {
            self.updatedAt = parsed.timeIntervalSince1970 * 1000.0
        } else {
            self.updatedAt = 0
        }
        // Fail closed on missing privacy flag.
        self.local = try c.decodeIfPresent(Bool.self, forKey: .local) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(subtitle, forKey: .subtitle)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encode(status, forKey: .status)
        try c.encode(priority, forKey: .priority)
        try c.encodeIfPresent(spaceId, forKey: .spaceId)
        try c.encodeIfPresent(spaceLabel, forKey: .spaceLabel)
        try c.encodeIfPresent(linkPath, forKey: .linkPath)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(local, forKey: .local)
    }
}

public struct ReviewQueueSummary: Codable, Sendable, Hashable {
    public let openCount: Int
    public let highPriorityCount: Int
    public let items: [ReviewQueueItem]

    public static let empty = ReviewQueueSummary(openCount: 0, highPriorityCount: 0, items: [])

    public init(openCount: Int, highPriorityCount: Int, items: [ReviewQueueItem]) {
        self.openCount = openCount
        self.highPriorityCount = highPriorityCount
        self.items = items
    }

    public static func recomputed(items: [ReviewQueueItem]) -> ReviewQueueSummary {
        let openItems = items.filter { $0.status == .open }
        let highCount = openItems.filter { $0.priority == .high }.count
        return ReviewQueueSummary(openCount: openItems.count, highPriorityCount: highCount, items: items)
    }

    private enum CodingKeys: String, CodingKey {
        case openCount, highPriorityCount, items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedItems = try c.decodeIfPresent([ReviewQueueItem].self, forKey: .items) ?? []
        self.items = decodedItems
        let openItems = decodedItems.filter { $0.status == .open }
        self.openCount = try c.decodeIfPresent(Int.self, forKey: .openCount) ?? openItems.count
        self.highPriorityCount = try c.decodeIfPresent(Int.self, forKey: .highPriorityCount)
            ?? openItems.filter { $0.priority == .high }.count
    }
}

public struct DeskSnapshot: Codable, Sendable, Hashable {
    public let schemaVersion: String
    public let generatedAt: Double
    public let port: Int
    public let portKind: PortKind?
    public let herdrOnline: Bool
    public let herdrError: String?
    public let spaces: [Space]
    public let decisions: [DecisionCard]
    public let permissions: [PermissionPrompt]
    public let rolloverCandidates: [RolloverCandidate]
    public let voice: VoiceEngineStatus
    public let telemetry: FleetTelemetry
    public let reviewQueue: ReviewQueueSummary?
    /// Objectives and sub-tasks (JND-215). Nil from a server without Agenda v2; `reviewQueue` then holds the tasks.
    public let agenda: AgendaSummary?
    /// Commands waiting for a later approval (JND-167). Nil from a server that has no such queue.
    public let approvals: ApprovalsSummary?
    /// Pinned and settled Spaces (JND-145). Nil from a server that has no Space inbox.
    public let inbox: SpaceInboxSummary?
    /// Groups in the left rail (JND-182). Nil from a server that has none.
    public let spaceGroups: SpaceGroupsSummary?
    /// Facts, talk and draft of the open decisions (JND-145). Nil from a server that has none.
    public let decisionThreads: DecisionThreads?
    public let security: SnapshotSecurityPolicy?
    /// Nil from a server that does not know whether somebody is at the Mac (JND-146).
    public let attendance: AttendanceSummary?

    public var resolvedSecurity: SnapshotSecurityPolicy {
        security ?? .defaultPolicy
    }

    public static let empty = DeskSnapshot(
        schemaVersion: "desk-v2-1",
        generatedAt: 0,
        port: 8766,
        portKind: .remote,
        herdrOnline: false,
        herdrError: nil,
        spaces: [],
        decisions: [],
        permissions: [],
        rolloverCandidates: [],
        voice: .standby,
        telemetry: .empty,
        reviewQueue: nil,
        security: nil
    )

    public var sortedSpaces: [Space] {
        spaces.sorted { lhs, rhs in
            if lhs.number != rhs.number { return lhs.number < rhs.number }
            if lhs.isAthena != rhs.isAthena { return lhs.isAthena }
            return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
        }
    }

    public var openDecisions: [DecisionCard] {
        decisions.filter { $0.status == .open }
    }

    public init(
        schemaVersion: String,
        generatedAt: Double,
        port: Int,
        portKind: PortKind?,
        herdrOnline: Bool,
        herdrError: String?,
        spaces: [Space],
        decisions: [DecisionCard],
        permissions: [PermissionPrompt],
        rolloverCandidates: [RolloverCandidate],
        voice: VoiceEngineStatus,
        telemetry: FleetTelemetry,
        reviewQueue: ReviewQueueSummary? = nil,
        agenda: AgendaSummary? = nil,
        approvals: ApprovalsSummary? = nil,
        inbox: SpaceInboxSummary? = nil,
        spaceGroups: SpaceGroupsSummary? = nil,
        decisionThreads: DecisionThreads? = nil,
        security: SnapshotSecurityPolicy? = nil,
        attendance: AttendanceSummary? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.port = port
        self.portKind = portKind
        self.herdrOnline = herdrOnline
        self.herdrError = herdrError
        self.spaces = spaces
        self.decisions = decisions
        self.permissions = permissions
        self.rolloverCandidates = rolloverCandidates
        self.voice = voice
        self.telemetry = telemetry
        self.reviewQueue = reviewQueue
        self.agenda = agenda
        self.approvals = approvals
        self.inbox = inbox
        self.spaceGroups = spaceGroups
        self.decisionThreads = decisionThreads
        self.security = security
        self.attendance = attendance
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, generatedAt, port, portKind, herdrOnline, herdrError
        case spaces, decisions, permissions, rolloverCandidates, voice, telemetry, reviewQueue, agenda, approvals
        case inbox, spaceGroups, decisionThreads, security, attendance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(String.self, forKey: .schemaVersion)
        self.generatedAt = try c.decode(Double.self, forKey: .generatedAt)
        self.port = try c.decode(Int.self, forKey: .port)
        self.portKind = try c.decodeIfPresent(PortKind.self, forKey: .portKind)
        self.herdrOnline = try c.decode(Bool.self, forKey: .herdrOnline)
        self.herdrError = try c.decodeIfPresent(String.self, forKey: .herdrError)
        self.spaces = try c.decode([Space].self, forKey: .spaces)
        self.decisions = try c.decode([DecisionCard].self, forKey: .decisions)
        self.permissions = try c.decode([PermissionPrompt].self, forKey: .permissions)
        self.rolloverCandidates = try c.decode([RolloverCandidate].self, forKey: .rolloverCandidates)
        self.voice = try c.decode(VoiceEngineStatus.self, forKey: .voice)
        self.telemetry = try c.decode(FleetTelemetry.self, forKey: .telemetry)
        // Fault-tolerant decode so older servers or malformed reviewQueue payloads never abort snapshot sync.
        self.reviewQueue = (try? c.decodeIfPresent(ReviewQueueSummary.self, forKey: .reviewQueue)) ?? nil
        self.agenda = (try? c.decodeIfPresent(AgendaSummary.self, forKey: .agenda)) ?? nil
        self.approvals = (try? c.decodeIfPresent(ApprovalsSummary.self, forKey: .approvals)) ?? nil
        self.inbox = (try? c.decodeIfPresent(SpaceInboxSummary.self, forKey: .inbox)) ?? nil
        self.spaceGroups = (try? c.decodeIfPresent(SpaceGroupsSummary.self, forKey: .spaceGroups)) ?? nil
        self.decisionThreads = (try? c.decodeIfPresent(DecisionThreads.self, forKey: .decisionThreads)) ?? nil
        // Fault-tolerant decode: missing or malformed security policy defaults cleanly to `.off`.
        self.security = (try? c.decodeIfPresent(SnapshotSecurityPolicy.self, forKey: .security)) ?? nil
        self.attendance = (try? c.decodeIfPresent(AttendanceSummary.self, forKey: .attendance)) ?? nil
    }
}
