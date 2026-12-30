import Foundation
import Observation

// MARK: - Chrome-facing stored facts (JND-113, A-01 / A-02 / B-05..B-09 / D-02 / D-11 / D-12 / C2-12)
//
// `DeskStore.snapshot` is replaced whenever any agent in any Space writes a line. The app chrome
// (sidebar, top bars, blocker banner, menu commands, voice bar, iOS shell and shelf) needs a few
// small facts per Space and a few fleet-level counts, none of which depend on feed text. They live
// here as stored properties, recomputed once per applied snapshot and assigned only when the value
// changed, so a feed update re-runs no chrome body. Views read `store.chrome`, never `snapshot`.

/// Queue and attention counts the shell badges read. Same numbers as the store's computed
/// `unifiedQueueNeedsApprovalCount` / `unifiedQueueBadgeCount`, without the per-read filtering and sorting.
public struct DeskQueueBadgeCounts: Equatable, Sendable {
    /// Open decision cards safe to show (`DeskStore.openDecisions.count`, less local or private-Space
    /// cards while local Spaces are locked).
    public let openDecisionCount: Int
    /// Permission prompts visible under the current privacy state (`DeskStore.visiblePermissions.count`).
    public let visiblePermissionCount: Int
    /// Open Review Queue items after de-duplication against decisions and permissions
    /// (`DeskStore.deduplicatedOpenReviewQueueItems.count`).
    public let openReviewItemCount: Int
    /// Deferred approvals that wait for a yes (`ApprovalsSummary.openCount`).
    public let openApprovalCount: Int
    /// Any Space reports `blocked` status or a blocked pane.
    public let hasBlockedSpace: Bool

    public init(
        openDecisionCount: Int,
        visiblePermissionCount: Int,
        openReviewItemCount: Int,
        openApprovalCount: Int = 0,
        hasBlockedSpace: Bool
    ) {
        self.openDecisionCount = openDecisionCount
        self.visiblePermissionCount = visiblePermissionCount
        self.openReviewItemCount = openReviewItemCount
        self.openApprovalCount = openApprovalCount
        self.hasBlockedSpace = hasBlockedSpace
    }

    /// Counts from the stored slices, so the header badge and the rail never disagree.
    public init(agenda: DeskAgendaQueue, approvals: ApprovalsSummary, hasBlockedSpace: Bool) {
        self.init(
            openDecisionCount: agenda.decisions.count,
            visiblePermissionCount: agenda.permissions.count,
            openReviewItemCount: agenda.reviewItems.count,
            openApprovalCount: approvals.openCount,
            hasBlockedSpace: hasBlockedSpace
        )
    }

    public static let zero = DeskQueueBadgeCounts(
        openDecisionCount: 0,
        visiblePermissionCount: 0,
        openReviewItemCount: 0,
        hasBlockedSpace: false
    )

    /// Group 1 actionable count (decisions plus permissions), as `DeskStore.unifiedQueueNeedsApprovalCount`.
    public var needsApprovalCount: Int { openDecisionCount + visiblePermissionCount }
    /// Unified Queue badge, as `DeskStore.unifiedQueueBadgeCount`.
    public var badgeCount: Int { needsApprovalCount + openReviewItemCount }
    /// What waits for the person now: permissions, open decisions and approvals (JND-215). Never a task,
    /// whatever its priority. The Agenda's Needs You section, the Mac header and the iPhone button show it.
    public var needsYouCount: Int { needsApprovalCount + openApprovalCount }
    /// Permissions are waiting and no decision is.
    public var isPermissionOnly: Bool { visiblePermissionCount > 0 && openDecisionCount == 0 }
}

/// One entry of the ordered waiting list (blocked first by oldest wait, then done-unread), without the
/// `Space` value, so it compares cheaply and changes only when the list or a label changes.
public struct WaitingSpaceRef: Equatable, Sendable, Identifiable {
    public let spaceKey: String
    public let label: String
    public let kind: SpaceAttentionKind

    public var id: String { spaceKey }

    public init(spaceKey: String, label: String, kind: SpaceAttentionKind) {
        self.spaceKey = spaceKey
        self.label = label
        self.kind = kind
    }
}

/// Small per-Space facts for the chrome. One stable object per `spaceKey` for the life of the Space;
/// each property is assigned only when its value changed, so a row that reads `label` and `status`
/// re-runs only when those change, never on feed text.
///
/// Actions that need the full `Space` (select, rename, close, roll over, start voice) should resolve it
/// at tap time with `DeskStore.liveSpace(forKey:)`.
@MainActor
@Observable
public final class SpaceChromeSummary: Identifiable {
    public nonisolated let spaceKey: String
    public nonisolated var id: String { spaceKey }

    public private(set) var workspaceId: String = ""
    public private(set) var number: Int = 0
    public private(set) var label: String = ""
    public private(set) var status: PaneStatus = .unknown
    public private(set) var isAthena: Bool = false
    public private(set) var isProtectedSystemSpace: Bool = false
    public private(set) var isPrivateLocal: Bool = false
    /// `Space.isVoiceSealed`: the Space itself is private.
    public private(set) var isVoiceSealed: Bool = false
    public private(set) var isActivelyWorking: Bool = false
    public private(set) var isBlocked: Bool = false
    public private(set) var openDecisionCount: Int = 0
    public private(set) var canRollOver: Bool = false
    public private(set) var rolloverCandidate: RolloverCandidate?
    /// Every live Gemini pane still runs a CLI that an update replaced, the rule `voiceEligibility` uses.
    /// Stored, so the banner that reads it does not re-run when other pane fields change.
    public private(set) var isStaleAgyBlocked: Bool = false
    public private(set) var lastLine: String?
    public private(set) var gitBranch: String?
    public private(set) var ctxPct: Double?
    public private(set) var activeOffload: String?
    public private(set) var artifactCount: Int = 0
    /// Panes as of the last semantic change (pane `updatedAt` poll stamps are not tracked).
    public private(set) var panes: [Pane] = []
    /// Resolved primary pane id (`Space.primaryPane?.paneId`).
    public private(set) var primaryPaneId: String?
    /// `SessionMetadataFormatter.format(space:pane: space.primaryPane)` for sidebar rows.
    public private(set) var primaryPaneMetadata: SessionMetadataSummary = .empty
    /// `DeskStore.attentionKind(for:)` for this Space.
    public private(set) var attention: SpaceAttentionKind?

    /// How the person settled this Space, or nil while it is in the inbox (JND-145).
    public private(set) var settledOutcome: SpaceOutcome?
    public private(set) var isPinned: Bool = false
    /// The group this Space belongs to (JND-182).
    public private(set) var groupId: String?
    /// The name of that group while the Space stands in another section, for example because it is blocked.
    public private(set) var awayFromGroup: String?
    /// A person chose the group, or chose none. Then no agent changes it.
    public private(set) var isPlacedByPerson: Bool = false

    /// The parsed `lastFinishedAt` and `blockedSince`, for the order of the inbox.
    @ObservationIgnored private(set) var finishedAt: Date?
    @ObservationIgnored private(set) var blockedSince: Date?
    /// When this Space started waiting (blocked or done-unread); orders `DeskChromeState.waitingSpaces`.
    @ObservationIgnored private(set) var waitingSince: Date?

    public init(spaceKey: String) {
        self.spaceKey = spaceKey
    }

    /// The pane with `paneId` if this Space has it, else the primary pane (matches `DeskStore.currentPane`).
    public func resolvedPane(id paneId: String?) -> Pane? {
        if let paneId, let match = panes.first(where: { $0.paneId == paneId }) {
            return match
        }
        guard let primaryPaneId else { return nil }
        return panes.first(where: { $0.paneId == primaryPaneId })
    }

    /// Session metadata for `paneId` (or the primary pane), as `SessionMetadataFormatter.format(space:pane:)`.
    public func metadata(forPaneId paneId: String?) -> SessionMetadataSummary {
        let pane = resolvedPane(id: paneId)
        if pane?.paneId == primaryPaneId {
            return primaryPaneMetadata
        }
        return SessionMetadataFormatter.format(
            spaceCtxPct: ctxPct,
            gitBranch: gitBranch,
            activeOffload: activeOffload,
            pane: pane
        )
    }

    /// Applies the latest Space value. Returns `true` when a field the Space ordering uses
    /// (`number`, `isAthena`, `label`) changed.
    @discardableResult
    func update(
        from space: Space,
        isPrivateLocal nextIsPrivate: Bool,
        rolloverCandidate nextCandidate: RolloverCandidate?,
        lastViewedAt: Date?,
        canAccessLocalSpaces: Bool,
        lastLockAt: Date?
    ) -> Bool {
        var orderChanged = false
        if workspaceId != space.workspaceId { workspaceId = space.workspaceId }
        if number != space.number { number = space.number; orderChanged = true }
        if label != space.label { label = space.label; orderChanged = true }
        if isAthena != space.isAthena { isAthena = space.isAthena; orderChanged = true }
        if status != space.status { status = space.status }
        let nextProtected = space.isProtectedSystemSpace
        if isProtectedSystemSpace != nextProtected { isProtectedSystemSpace = nextProtected }
        if isPrivateLocal != nextIsPrivate { isPrivateLocal = nextIsPrivate }
        let nextSealed = space.isVoiceSealed
        if isVoiceSealed != nextSealed { isVoiceSealed = nextSealed }
        let nextWorking = space.isActivelyWorking
        if isActivelyWorking != nextWorking { isActivelyWorking = nextWorking }
        let nextBlocked = space.isBlocked
        if isBlocked != nextBlocked { isBlocked = nextBlocked }
        if openDecisionCount != space.openDecisionCount { openDecisionCount = space.openDecisionCount }
        let nextCanRollOver = space.resolvedRolloverTargetPane(isPrivateLocal: nextIsPrivate) != nil
        if canRollOver != nextCanRollOver { canRollOver = nextCanRollOver }
        if rolloverCandidate != nextCandidate { rolloverCandidate = nextCandidate }
        let geminiPanes = VoiceEligibilityResolver.livePublicAgyPanes(space.panes)
        let nextStaleAgy = !geminiPanes.isEmpty && geminiPanes.allSatisfy { $0.staleAgyBinary == true }
        if isStaleAgyBlocked != nextStaleAgy { isStaleAgyBlocked = nextStaleAgy }
        if lastLine != space.lastLine { lastLine = space.lastLine }
        if gitBranch != space.gitBranch { gitBranch = space.gitBranch }
        if ctxPct != space.ctxPct { ctxPct = space.ctxPct }
        if activeOffload != space.activeOffload { activeOffload = space.activeOffload }
        if artifactCount != space.artifacts.count { artifactCount = space.artifacts.count }
        if !Self.panesSemanticallyEqual(panes, space.panes) { panes = space.panes }
        let primary = space.primaryPane
        if primaryPaneId != primary?.paneId { primaryPaneId = primary?.paneId }
        let nextMetadata = SessionMetadataFormatter.format(
            spaceCtxPct: space.ctxPct,
            gitBranch: space.gitBranch,
            activeOffload: space.activeOffload,
            pane: primary
        )
        if primaryPaneMetadata != nextMetadata { primaryPaneMetadata = nextMetadata }

        finishedAt = SpaceAttentionEvaluator.parseTimestamp(space.lastFinishedAt)
        blockedSince = SpaceAttentionEvaluator.parseTimestamp(space.blockedSince)

        // Same rules as `SpaceAttentionEvaluator.attentionKind(for:)` and `.waitingSpaces(...)`.
        let nextAttention: SpaceAttentionKind?
        if nextBlocked {
            nextAttention = .blocked
            waitingSince = SpaceAttentionEvaluator.parseTimestamp(space.blockedSince)
                ?? Date(timeIntervalSince1970: space.updatedAt / 1000.0)
        } else if let finishedAt = SpaceAttentionEvaluator.doneUnreadSince(
            space: space,
            isPrivateLocal: { nextIsPrivate },
            lastViewedAt: lastViewedAt,
            canAccessLocalSpaces: canAccessLocalSpaces,
            lastLockAt: lastLockAt
        ) {
            nextAttention = .doneUnread
            waitingSince = finishedAt
        } else {
            nextAttention = nil
            waitingSince = nil
        }
        if attention != nextAttention { attention = nextAttention }
        return orderChanged
    }

    func updateInbox(isPinned nextPinned: Bool, settledOutcome nextOutcome: SpaceOutcome?) {
        if isPinned != nextPinned { isPinned = nextPinned }
        if settledOutcome != nextOutcome { settledOutcome = nextOutcome }
    }

    func updateGroup(id nextId: String?, isPlacedByPerson nextIsPlaced: Bool, awayFrom nextName: String?) {
        if groupId != nextId { groupId = nextId }
        if isPlacedByPerson != nextIsPlaced { isPlacedByPerson = nextIsPlaced }
        if awayFromGroup != nextName { awayFromGroup = nextName }
    }

    private static func panesSemanticallyEqual(_ lhs: [Pane], _ rhs: [Pane]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for idx in lhs.indices where !lhs[idx].isSemanticallyEqualIgnoringUpdatedAt(to: rhs[idx]) {
            return false
        }
        return true
    }
}

/// Fleet-level chrome facts plus the per-Space summaries. Owned by `DeskStore` (`store.chrome`);
/// every property is recomputed once per applied snapshot (or selection / viewed / pairing change)
/// and assigned only when its value changed.
@MainActor
@Observable
public final class DeskChromeState {
    /// Spaces in sidebar order (`DeskSnapshot.sortedSpaces`). Reassigned only when membership or order changes.
    public private(set) var sortedSpaces: [SpaceChromeSummary] = []
    /// The Space `DeskStore.currentSpace` resolves to. Reassigned only when that Space changes.
    public private(set) var currentSpace: SpaceChromeSummary?
    public private(set) var queue: DeskQueueBadgeCounts = .zero
    /// The agenda rail's lists (visible permissions, open decisions, objectives, de-duplicated open review items).
    /// Reassigned only when one of them, or the privacy state that filters them, changes; never by
    /// feed text, telemetry ticks or Space status churn (JND-114).
    public private(set) var agenda: DeskAgendaQueue = .empty
    /// Deferred approvals safe to show now (JND-167). Kept apart from `agenda`, so a command that starts or
    /// finishes re-runs the Approvals stack only, never the rail around it.
    public private(set) var approvals: ApprovalsSummary = .empty
    /// The sections of the inbox rail (JND-145). Nil when the server has no Space inbox: then there is only
    /// the flat list. Reassigned only when a Space moves.
    public private(set) var inboxSections: SpaceInboxSections?
    /// Grows with every calendar change.
    public private(set) var calendarRevision: Double = 0
    /// Threads of the open decisions safe to show now. Nil when the server has none.
    public private(set) var decisionThreads: DecisionThreads?
    /// Live-derived work projection (active Spaces in motion and Spaces completed today).
    /// Reassigned only when active/completed Space states, cleaned summaries, branches, offloads or
    /// privacy access change; feed deltas that do not change a Space's derived summary leave it
    /// untouched (JND-114 / JND-144).
    public private(set) var liveWork: DeskLiveWorkSummary = .empty
    /// Ordered waiting Spaces (`DeskStore.waitingSpaces`, without the `Space` values).
    public private(set) var waitingSpaces: [WaitingSpaceRef] = []
    public private(set) var fleetRollup = FleetRollupSummary(blockedCount: 0, doneUnreadCount: 0, workingCount: 0)
    /// `FleetDashboardFormatter.healthStrip(snapshot:).overallTone`.
    public private(set) var fleetHealthTone: FleetHealthTone = .neutral
    /// `DeskStore.crossSpaceBlockers`.
    public private(set) var crossSpaceBlockers: CrossSpaceBlockerSummary = .empty

    @ObservationIgnored private var summariesByKey: [String: SpaceChromeSummary] = [:]
    @ObservationIgnored private var lastRolloverCandidates: [RolloverCandidate]?
    /// Privacy / viewed inputs every summary depends on; a change re-evaluates all of them.
    @ObservationIgnored private var lastAccessInputs: (canAccessLocalSpaces: Bool, lastLockAt: Date?)?
    @ObservationIgnored private var lastQueueInputs: QueueInputs?
    @ObservationIgnored private var lastBlockerInputs: BlockerInputs?
    @ObservationIgnored private var lastHealthInputs: HealthInputs?

    public init() {}

    /// The summary for `spaceKey`, if that Space is live. Does not subscribe the caller to anything
    /// beyond what it then reads on the returned object.
    public func summary(for spaceKey: String?) -> SpaceChromeSummary? {
        guard let spaceKey else { return nil }
        return summariesByKey[spaceKey]
    }

    /// The live Space an agenda item, link or review item names, by workspace id or Space key.
    public func summary(forSpaceId id: String?) -> SpaceChromeSummary? {
        guard let id, !id.isEmpty else { return nil }
        return sortedSpaces.first { $0.workspaceId == id } ?? summariesByKey[id]
    }

    /// `SpaceAttentionEvaluator.nextWaitingSpace(from:excluding:)` over `waitingSpaces`.
    public func nextWaitingSpace(excluding currentSpaceKey: String?) -> WaitingSpaceRef? {
        guard !waitingSpaces.isEmpty else { return nil }
        if let currentSpaceKey, let other = waitingSpaces.first(where: { $0.spaceKey != currentSpaceKey }) {
            return other
        }
        return waitingSpaces.first
    }

    // MARK: Refresh (driven by DeskStore)

    struct Inputs {
        let snapshot: DeskSnapshot
        let canAccessLocalSpaces: Bool
        let selectedSpaceKey: String?
        let viewedTracker: SpaceViewedTracker
        /// Private Space keys for `snapshot` when the caller already computed them (saves a feed scan per Space).
        let privateSpaceKeys: Set<String>?
    }

    /// Recomputes summaries for `changedSpaceKeys` (`nil`: every Space) and every fleet fact, assigning
    /// only what changed.
    func refresh(_ inputs: Inputs, changedSpaceKeys: Set<String>?) {
        let snapshot = inputs.snapshot
        let spaces = snapshot.spaces

        let rolloverChanged = lastRolloverCandidates != snapshot.rolloverCandidates
        if rolloverChanged { lastRolloverCandidates = snapshot.rolloverCandidates }
        let accessChanged = lastAccessInputs.map {
            $0.canAccessLocalSpaces != inputs.canAccessLocalSpaces || $0.lastLockAt != inputs.viewedTracker.lastLockAt
        } ?? true
        if accessChanged {
            lastAccessInputs = (inputs.canAccessLocalSpaces, inputs.viewedTracker.lastLockAt)
        }
        let updateAll = changedSpaceKeys == nil || rolloverChanged || accessChanged
        var rolloverByKey: [String: RolloverCandidate] = [:]
        if !snapshot.rolloverCandidates.isEmpty {
            for candidate in snapshot.rolloverCandidates where rolloverByKey[candidate.spaceKey] == nil {
                rolloverByKey[candidate.spaceKey] = candidate
            }
        }

        // 1. Per-Space summaries (stable objects, field-level guarded writes).
        var liveKeys = Set<String>(minimumCapacity: spaces.count)
        var orderedSummaries: [SpaceChromeSummary] = []
        orderedSummaries.reserveCapacity(spaces.count)
        var membershipChanged = false
        var orderInputsChanged = false
        for space in spaces {
            let key = space.spaceKey
            guard liveKeys.insert(key).inserted else { continue }
            let summary: SpaceChromeSummary
            let isNew: Bool
            if let existing = summariesByKey[key] {
                summary = existing
                isNew = false
            } else {
                summary = SpaceChromeSummary(spaceKey: key)
                summariesByKey[key] = summary
                membershipChanged = true
                isNew = true
            }
            orderedSummaries.append(summary)
            guard isNew || updateAll || changedSpaceKeys?.contains(key) == true else { continue }
            let isPrivate = inputs.privateSpaceKeys?.contains(key) ?? space.isPrivateLocal
            let orderChanged = summary.update(
                from: space,
                isPrivateLocal: isPrivate,
                rolloverCandidate: rolloverByKey[key],
                lastViewedAt: inputs.viewedTracker.lastViewedAt(spaceKey: key, isPrivateLocal: isPrivate),
                canAccessLocalSpaces: inputs.canAccessLocalSpaces,
                lastLockAt: inputs.viewedTracker.lastLockAt
            )
            if orderChanged { orderInputsChanged = true }
        }
        if summariesByKey.count != liveKeys.count {
            for key in Array(summariesByKey.keys) where !liveKeys.contains(key) {
                summariesByKey.removeValue(forKey: key)
            }
            membershipChanged = true
        }

        // 2. Sidebar order (same comparator as `DeskSnapshot.sortedSpaces`).
        let sorted: [SpaceChromeSummary]
        if membershipChanged || orderInputsChanged || sortedSpaces.count != orderedSummaries.count {
            sorted = orderedSummaries.sorted { lhs, rhs in
                if lhs.number != rhs.number { return lhs.number < rhs.number }
                if lhs.isAthena != rhs.isAthena { return lhs.isAthena }
                return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
            }
            if !Self.sameObjects(sortedSpaces, sorted) { sortedSpaces = sorted }
        } else {
            sorted = sortedSpaces
        }

        let privateKeys = Self.privateKeys(of: sorted)

        // 3. Current Space (same resolution as `DeskStore.currentSpace`).
        let nextCurrent = Self.resolveCurrent(
            selectedSpaceKey: inputs.selectedSpaceKey,
            spaces: spaces,
            summariesByKey: summariesByKey,
            sorted: sorted
        )
        if currentSpace !== nextCurrent { currentSpace = nextCurrent }

        // 4. Deferred approvals.
        let allApprovals = snapshot.approvals ?? .empty
        let nextApprovals = inputs.canAccessLocalSpaces
            ? allApprovals
            : allApprovals.redacted(publicWorkspaceIds: snapshot.publicWorkspaceIds)
        if approvals != nextApprovals { approvals = nextApprovals }

        // 4b. Agenda queue, and the badge counts of both.
        let hasBlockedSpace = spaces.contains { $0.status == .blocked || $0.blockedCount > 0 }
        let queueInputs = QueueInputs(
            decisions: snapshot.decisions,
            permissions: snapshot.permissions,
            reviewQueue: snapshot.reviewQueue,
            agenda: snapshot.agenda,
            openApprovalCount: nextApprovals.openCount,
            privateKeys: privateKeys,
            canAccessLocalSpaces: inputs.canAccessLocalSpaces
        )
        // Locked review-item visibility also depends on Space labels, so recompute every time while locked.
        // Both assignments are equality-guarded, so a recompute that finds nothing new notifies nobody.
        if lastQueueInputs != queueInputs || !inputs.canAccessLocalSpaces || queue.hasBlockedSpace != hasBlockedSpace {
            lastQueueInputs = queueInputs
            let nextAgenda = DeskAgendaQueue.make(
                snapshot: snapshot,
                privateSpaceKeys: privateKeys,
                canAccessLocalSpaces: inputs.canAccessLocalSpaces
            )
            if agenda != nextAgenda { agenda = nextAgenda }
            let nextQueue = DeskQueueBadgeCounts(agenda: nextAgenda, approvals: nextApprovals, hasBlockedSpace: hasBlockedSpace)
            if queue != nextQueue { queue = nextQueue }
        }

        // 4c. Decision threads.
        let nextThreads = inputs.canAccessLocalSpaces
            ? snapshot.decisionThreads
            : snapshot.decisionThreads?.redacted(publicDecisionIds: snapshot.publicDecisionIds)
        if decisionThreads != nextThreads { decisionThreads = nextThreads }

        // 4d. Inbox sections, before the waiting list, which leaves settled Spaces out.
        let inbox = inputs.canAccessLocalSpaces
            ? snapshot.inbox
            : snapshot.inbox?.redacted(publicWorkspaceIds: snapshot.publicWorkspaceIds)
        let pinnedIds = Set(inbox?.pinnedWorkspaceIds ?? [])
        let outcomes = Dictionary(inbox?.settled.map { ($0.workspaceId, $0.outcome) } ?? [], uniquingKeysWith: { first, _ in first })
        for summary in sorted {
            summary.updateInbox(isPinned: pinnedIds.contains(summary.workspaceId), settledOutcome: outcomes[summary.workspaceId])
        }
        let groups = inputs.canAccessLocalSpaces
            ? snapshot.spaceGroups
            : snapshot.spaceGroups?.redacted(publicWorkspaceIds: snapshot.publicWorkspaceIds)
        let groupIds = Set(groups?.groups.map(\.id) ?? [])
        let places = Dictionary(groups?.assignments.map { ($0.workspaceId, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        func groupId(of summary: SpaceChromeSummary) -> String? {
            places[summary.workspaceId]?.groupId.flatMap { groupIds.contains($0) ? $0 : nil }
        }
        let nextSections = inbox.map { inbox in
            SpaceInboxSections.make(
                sorted.map { summary in
                    SpaceInboxSections.Candidate(
                        spaceKey: summary.spaceKey,
                        workspaceId: summary.workspaceId,
                        isBlocked: summary.isBlocked,
                        isWorking: summary.isActivelyWorking,
                        isUnread: summary.attention == .doneUnread,
                        groupId: groupId(of: summary),
                        openDecisionCount: summary.openDecisionCount,
                        blockedSince: summary.blockedSince,
                        finishedAt: summary.finishedAt
                    )
                },
                inbox: inbox,
                groups: groups?.groups
            )
        }
        let inGroup = Set(nextSections?.groups?.flatMap(\.spaceKeys) ?? [])
        let groupNames = Dictionary(groups?.groups.map { ($0.id, $0.name) } ?? [], uniquingKeysWith: { first, _ in first })
        for summary in sorted {
            let id = groupId(of: summary)
            summary.updateGroup(
                id: id,
                isPlacedByPerson: places[summary.workspaceId]?.assignedBy == .user,
                awayFrom: inGroup.contains(summary.spaceKey) ? nil : id.flatMap { groupNames[$0] }
            )
        }
        if inboxSections != nextSections { inboxSections = nextSections }
        let nextRevision = inbox?.calendarRevision ?? 0
        if calendarRevision != nextRevision { calendarRevision = nextRevision }

        // 5. Waiting list and fleet rollup (from the summaries; no timestamp parsing here).
        let (nextWaiting, nextRollup) = Self.waitingAndRollup(sorted: sorted)
        if waitingSpaces != nextWaiting { waitingSpaces = nextWaiting }
        if fleetRollup != nextRollup { fleetRollup = nextRollup }

        // 5b. Live-derived work projection for the Agenda rail and sheet (JND-144).
        // Uses parsed `lastFinishedAt` Dates rather than formatted relative strings so `Equatable`
        // stays stable across ticks and only notifies readers on genuine work changes.
        var doneUnreadKeys = Set<String>()
        for summary in sorted where summary.attention == .doneUnread {
            doneUnreadKeys.insert(summary.spaceKey)
        }
        let nextLiveWork = DeskLiveWorkSummary.make(
            spaces: spaces,
            privateSpaceKeys: privateKeys,
            canAccessLocalSpaces: inputs.canAccessLocalSpaces,
            doneUnreadSpaceKeys: doneUnreadKeys
        )
        if liveWork != nextLiveWork { liveWork = nextLiveWork }

        // 6. Fleet health dot.
        let healthInputs = HealthInputs(telemetry: snapshot.telemetry, voice: snapshot.voice, herdrOnline: snapshot.herdrOnline)
        if lastHealthInputs.map({ !$0.isSemanticallyEqual(to: healthInputs) }) ?? true {
            lastHealthInputs = healthInputs
            let tone = FleetDashboardFormatter.healthStrip(snapshot: snapshot).overallTone
            if fleetHealthTone != tone { fleetHealthTone = tone }
        }

        // 7. Cross-Space blockers.
        refreshBlockers(
            snapshot: snapshot,
            currentSpaceKey: nextCurrent?.spaceKey,
            canAccessLocalSpaces: inputs.canAccessLocalSpaces,
            privateKeys: privateKeys,
            changedSpaceKeys: updateAll || membershipChanged ? nil : changedSpaceKeys
        )
    }

    /// Selection-only refresh: the current Space and the blockers' current-Space ordering.
    func refreshSelection(_ inputs: Inputs) {
        let nextCurrent = Self.resolveCurrent(
            selectedSpaceKey: inputs.selectedSpaceKey,
            spaces: inputs.snapshot.spaces,
            summariesByKey: summariesByKey,
            sorted: sortedSpaces
        )
        if currentSpace !== nextCurrent { currentSpace = nextCurrent }
        refreshBlockers(
            snapshot: inputs.snapshot,
            currentSpaceKey: nextCurrent?.spaceKey,
            canAccessLocalSpaces: inputs.canAccessLocalSpaces,
            privateKeys: Self.privateKeys(of: sortedSpaces),
            changedSpaceKeys: []
        )
    }

    private func refreshBlockers(
        snapshot: DeskSnapshot,
        currentSpaceKey: String?,
        canAccessLocalSpaces: Bool,
        privateKeys: Set<String>,
        changedSpaceKeys: Set<String>?
    ) {
        let next: CrossSpaceBlockerSummary
        if snapshot.permissions.isEmpty && canAccessLocalSpaces {
            lastBlockerInputs = nil
            next = .empty
        } else {
            let blockerInputs = BlockerInputs(
                permissions: snapshot.permissions,
                currentSpaceKey: currentSpaceKey,
                canAccessLocalSpaces: canAccessLocalSpaces,
                privateKeys: privateKeys
            )
            // A Space change matters only for Spaces that hold a prompt (label, blockedSince, number),
            // or for any Space while locked (locked private blockers come from the Space list).
            let spacesMatter: Bool
            if let changedSpaceKeys {
                spacesMatter = !canAccessLocalSpaces
                    || snapshot.permissions.contains { changedSpaceKeys.contains($0.spaceKey) }
            } else {
                spacesMatter = true
            }
            guard spacesMatter || lastBlockerInputs != blockerInputs else { return }
            lastBlockerInputs = blockerInputs
            next = CrossSpaceBlockerEvaluator.summarize(
                snapshot: snapshot,
                currentSpaceKey: currentSpaceKey,
                canAccessLocalSpaces: canAccessLocalSpaces
            )
        }
        if crossSpaceBlockers != next { crossSpaceBlockers = next }
    }

    // MARK: Pure helpers

    private static func privateKeys(of summaries: [SpaceChromeSummary]) -> Set<String> {
        var keys = Set<String>()
        for summary in summaries where summary.isPrivateLocal {
            keys.insert(summary.spaceKey)
        }
        return keys
    }

    private static func sameObjects(_ lhs: [SpaceChromeSummary], _ rhs: [SpaceChromeSummary]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for idx in lhs.indices where lhs[idx] !== rhs[idx] {
            return false
        }
        return true
    }

    private static func resolveCurrent(
        selectedSpaceKey: String?,
        spaces: [Space],
        summariesByKey: [String: SpaceChromeSummary],
        sorted: [SpaceChromeSummary]
    ) -> SpaceChromeSummary? {
        if let key = selectedSpaceKey, let match = summariesByKey[key] {
            return match
        }
        if let athena = spaces.first(where: { $0.isAthena }) {
            return summariesByKey[athena.spaceKey]
        }
        return sorted.first
    }

    /// Same ordering and counting rules as `SpaceAttentionEvaluator.waitingSpaces` and `.fleetRollup`.
    private static func waitingAndRollup(sorted: [SpaceChromeSummary]) -> ([WaitingSpaceRef], FleetRollupSummary) {
        typealias Entry = (summary: SpaceChromeSummary, since: Date)
        var blocked: [Entry] = []
        var done: [Entry] = []
        var working = 0
        for summary in sorted where summary.settledOutcome == nil {
            switch summary.attention {
            case .blocked:
                blocked.append((summary, summary.waitingSince ?? .distantPast))
            case .doneUnread:
                done.append((summary, summary.waitingSince ?? .distantPast))
            case nil:
                if summary.isActivelyWorking { working += 1 }
            }
        }
        let comparator: (Entry, Entry) -> Bool = { lhs, rhs in
            if lhs.since != rhs.since { return lhs.since < rhs.since }
            if lhs.summary.number != rhs.summary.number { return lhs.summary.number < rhs.summary.number }
            return lhs.summary.spaceKey.localizedCaseInsensitiveCompare(rhs.summary.spaceKey) == .orderedAscending
        }
        blocked.sort(by: comparator)
        done.sort(by: comparator)
        let refs = (blocked + done).map { entry in
            WaitingSpaceRef(spaceKey: entry.summary.spaceKey, label: entry.summary.label, kind: entry.summary.attention ?? .blocked)
        }
        let rollup = FleetRollupSummary(blockedCount: blocked.count, doneUnreadCount: done.count, workingCount: working)
        return (refs, rollup)
    }

    private struct QueueInputs: Equatable {
        let decisions: [DecisionCard]
        let permissions: [PermissionPrompt]
        let reviewQueue: ReviewQueueSummary?
        let agenda: AgendaSummary?
        let openApprovalCount: Int
        let privateKeys: Set<String>
        let canAccessLocalSpaces: Bool
    }

    private struct BlockerInputs: Equatable {
        let permissions: [PermissionPrompt]
        let currentSpaceKey: String?
        let canAccessLocalSpaces: Bool
        let privateKeys: Set<String>
    }

    private struct HealthInputs {
        let telemetry: FleetTelemetry
        let voice: VoiceEngineStatus
        let herdrOnline: Bool

        func isSemanticallyEqual(to other: HealthInputs) -> Bool {
            herdrOnline == other.herdrOnline
                && voice == other.voice
                && telemetry.isSemanticallyEqualIgnoringVolatileTicks(to: other.telemetry)
        }
    }
}
