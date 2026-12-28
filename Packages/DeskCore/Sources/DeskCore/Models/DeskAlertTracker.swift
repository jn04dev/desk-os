import Foundation

/// Privacy-checked payload emitted by `DeskAlertTracker` when a Space newly blocks or is active on connect/reconnect.
public struct DeskBlockedAlertPayload: Sendable, Equatable {
    public let alertKey: String
    public let space: Space
    /// Always `nil` for any private `local: true` Space or `local: true` prompt so zero private text reaches OS notifications.
    public let prompt: PermissionPrompt?

    public init(alertKey: String, space: Space, prompt: PermissionPrompt?) {
        self.alertKey = alertKey
        self.space = space
        self.prompt = prompt
    }
}

/// Newly actionable alerts detected from a live `DeskSnapshot`.
public struct DeskAlertBatch: Sendable, Equatable {
    public let newDecisions: [DecisionCard]
    public let newBlockers: [DeskBlockedAlertPayload]

    public static let empty = DeskAlertBatch(newDecisions: [], newBlockers: [])

    public init(newDecisions: [DecisionCard], newBlockers: [DeskBlockedAlertPayload]) {
        self.newDecisions = newDecisions
        self.newBlockers = newBlockers
    }

    public var isEmpty: Bool {
        newDecisions.isEmpty && newBlockers.isEmpty
    }
}

/// Pure stateful tracker for local OS alert deduplication across snapshots, reconnects, and lock/unlock transitions.
///
/// Key guarantees:
/// - Fires alerts ONCE on the first live snapshot after launch/connect/reconnect for any currently active blocked
///   permission prompt, blocked Space, or open decision (never silently swallows blockers that happened while closed).
/// - Suppresses duplicate alerts on subsequent identical snapshots.
/// - Clears resolved keys when a blocker or decision finishes so a future block re-alerts cleanly.
/// - Ignores transient offline empty snapshots (`herdrOnline == false` and empty lists) so brief Herdr blips do not
///   wipe dedupe state and spam duplicate notifications.
/// - Collapses private `local: true` Spaces onto a space-scoped key (`space:<spaceKey>`) with `prompt == nil` and
///   redacted privacy-safe decision/space metadata so Face ID unlock never replays alerts or leaks private text.
public struct DeskAlertTracker: Sendable {
    public private(set) var activeDecisionIds: Set<String> = []
    public private(set) var activeBlockerKeys: Set<String> = []
    /// For each blocked Space, the names of all alerts that are true about it. The general one is always
    /// among them: it may have been shown before the prompt could be read.
    private(set) var activeBlockerNames: [String: Set<String>] = [:]

    public init() {}

    public mutating func reset() {
        activeDecisionIds.removeAll()
        activeBlockerKeys.removeAll()
        activeBlockerNames.removeAll()
    }

    /// Takes these alerts as not seen yet, so the next snapshot brings them again.
    mutating func forget(_ batch: DeskAlertBatch) {
        activeDecisionIds.subtract(batch.newDecisions.map(\.id))
        activeBlockerKeys.subtract(batch.newBlockers.map(\.alertKey))
    }

    /// A server without Herdr sends empty lists. That does not mean that everything is answered.
    static func saysNothing(_ snap: DeskSnapshot) -> Bool {
        !snap.herdrOnline && snap.spaces.isEmpty && snap.decisions.isEmpty && snap.permissions.isEmpty
    }

    public mutating func ingest(_ snap: DeskSnapshot) -> DeskAlertBatch {
        if Self.saysNothing(snap) {
            return .empty
        }

        let privateSpaceKeys = Set(snap.spaces.filter(\.isPrivateLocal).map(\.spaceKey))
        let spacesByKey = Dictionary(snap.spaces.map { ($0.spaceKey, $0) }, uniquingKeysWith: { first, _ in first })

        // 1. Open Decisions
        let openDecisions = snap.openDecisions
        let currentOpenIds = Set(openDecisions.map(\.id))
        let newlyOpenedIds = currentOpenIds.subtracting(activeDecisionIds)
        var decisionsToNotify: [DecisionCard] = []
        var emittedDecisionIds: Set<String> = []
        for card in openDecisions where newlyOpenedIds.contains(card.id) {
            guard emittedDecisionIds.insert(card.id).inserted else { continue }
            let isPrivate = snap.isPrivateCard(card, privateSpaceKeys: privateSpaceKeys)
            decisionsToNotify.append(isPrivate ? Self.privacySafeDecision(card) : card)
        }
        activeDecisionIds = currentOpenIds

        // 2. Blocked Spaces & Waiting Permissions
        var currentEntries: [DeskBlockedAlertPayload] = []
        var seenKeysInSnap: Set<String> = []
        var spacesCoveredByPrompt: Set<String> = []

        for perm in snap.permissions {
            guard let space = spacesByKey[perm.spaceKey] else { continue }
            let isPrivate = perm.local || space.isPrivateLocal || privateSpaceKeys.contains(perm.spaceKey)
            let key = isPrivate ? "space:\(space.spaceKey)" : "perm:\(space.spaceKey):\(perm.id)"
            spacesCoveredByPrompt.insert(space.spaceKey)
            guard seenKeysInSnap.insert(key).inserted else { continue }
            let safeSpace = isPrivate ? Self.privacyMarkedSpace(space) : space
            currentEntries.append(
                DeskBlockedAlertPayload(
                    alertKey: key,
                    space: safeSpace,
                    prompt: isPrivate ? nil : perm
                )
            )
        }

        for space in snap.sortedSpaces where space.isBlocked {
            if spacesCoveredByPrompt.contains(space.spaceKey) {
                continue
            }
            let key = "space:\(space.spaceKey)"
            guard seenKeysInSnap.insert(key).inserted else { continue }
            let safeSpace = space.isPrivateLocal ? Self.privacyMarkedSpace(space) : space
            currentEntries.append(
                DeskBlockedAlertPayload(
                    alertKey: key,
                    space: safeSpace,
                    prompt: nil
                )
            )
        }

        let newlyBlocked = currentEntries.filter { entry in
            if activeBlockerKeys.contains(entry.alertKey) {
                return false
            }
            // Avoid a duplicate alert when a Space transitions from generic blocked (`space:<key>`)
            // to a parsed permission prompt (`perm:<key>:<id>`) on the next poll tick.
            if entry.alertKey.hasPrefix("perm:") && activeBlockerKeys.contains("space:\(entry.space.spaceKey)") {
                return false
            }
            return true
        }
        activeBlockerKeys = seenKeysInSnap
        activeBlockerNames = currentEntries.reduce(into: [:]) { names, entry in
            let key = entry.space.spaceKey
            names[key, default: []].formUnion([entry.name, DeskAlertName.blocked(spaceKey: key)])
        }

        return DeskAlertBatch(newDecisions: decisionsToNotify, newBlockers: newlyBlocked)
    }

    private static func privacyMarkedSpace(_ space: Space) -> Space {
        Space(
            spaceKey: space.spaceKey,
            workspaceId: space.workspaceId,
            number: space.number,
            label: "Private Space",
            isAthena: false,
            focused: space.focused,
            status: space.status,
            summary: "",
            checklist: [],
            checklistSource: space.checklistSource,
            ctxPct: nil,
            activeOffload: nil,
            paneCount: space.paneCount,
            tabCount: space.tabCount,
            openDecisionCount: space.openDecisionCount,
            blockedCount: space.blockedCount,
            local: true,
            primaryPaneId: nil,
            panes: [],
            feed: [],
            artifacts: [],
            updatedAt: space.updatedAt,
            lastFinishedAt: nil,
            blockedSince: space.blockedSince,
            lastLine: nil,
            gitBranch: nil,
            queuedPrompts: []
        )
    }

    private static func privacySafeDecision(_ card: DecisionCard) -> DecisionCard {
        let hidden = CrossSpaceBlockerEvaluator.privateNotificationBody
        return DecisionCard(
            id: card.id,
            space: "Private Space",
            spaceKey: card.spaceKey,
            boundary: nil,
            paneId: nil,
            question: hidden,
            text: hidden,
            ifYes: nil,
            ifNo: nil,
            recommendation: nil,
            reason: nil,
            yesDefault: nil,
            group: card.group,
            groupLabel: "",
            status: card.status,
            local: true,
            since: card.since,
            answeredBy: nil,
            answer: nil,
            answeredAt: nil
        )
    }
}
