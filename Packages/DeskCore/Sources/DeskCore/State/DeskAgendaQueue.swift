import Foundation

// MARK: - Agenda rail queue (Desk 1.5.0, JND-114; three sections since JND-215)
//
// The Mac Agenda rail stays mounted beside the live Space Feed (and behind Roadmap). Reading
// `store.visiblePermissions` / `store.openDecisions` / `store.deduplicatedOpenReviewQueueItems`
// from its body subscribed it to `store.snapshot`, so every streamed feed line re-ran the rail.
// `DeskChromeState.agenda` holds the same lists and the Agenda v2 tree as a stored value, assigned only
// when one of them (or the privacy state that filters them) actually changes.

/// What the Agenda's Needs You and Today sections show, already filtered for the current privacy state (fail
/// closed while `!canAccessLocalSpaces`). Deferred approvals stand in Needs You too, but have their own slice
/// (`DeskChromeState.approvals`); the count of all three is `DeskQueueBadgeCounts.needsYouCount`.
public struct DeskAgendaQueue: Equatable, Sendable {
    /// Permission prompts safe to show (`DeskStore.visiblePermissions`), in snapshot order.
    public let permissions: [PermissionPrompt]
    /// Open decision cards (`DeskStore.openDecisions`) safe to show, in snapshot order: while local
    /// Spaces are locked, cards marked `local` or belonging to a private-local Space are left out.
    public let decisions: [DecisionCard]
    /// Open Review Queue items de-duplicated against decisions and permissions, sorted like
    /// `DeskStore.openReviewQueueItems` (high priority first). Same as `DeskStore.deduplicatedOpenReviewQueueItems`.
    public let reviewItems: [ReviewQueueItem]
    /// The Agenda v2 objectives still to do, in the server's order. Nil from a server without Agenda v2.
    public let objectives: [AgendaObjective]?
    /// The server left out lower-ranked objectives.
    public let isTruncated: Bool

    public init(
        permissions: [PermissionPrompt],
        decisions: [DecisionCard],
        reviewItems: [ReviewQueueItem],
        objectives: [AgendaObjective]? = nil,
        isTruncated: Bool = false
    ) {
        self.permissions = permissions
        self.decisions = decisions
        self.reviewItems = reviewItems
        self.objectives = objectives
        self.isTruncated = isTruncated
    }

    public static let empty = DeskAgendaQueue(permissions: [], decisions: [], reviewItems: [])

    /// Nothing but approvals can be waiting.
    public var hasNoInterrupts: Bool { permissions.isEmpty && decisions.isEmpty }

    /// The objectives of today.
    public var todayObjectives: [AgendaObjective] {
        objectives?.filter { $0.item.horizon == .today } ?? []
    }

    /// The objectives of this week, then the later ones.
    public var upcomingObjectives: [AgendaObjective] {
        let objectives = objectives ?? []
        return [AgendaHorizon.thisWeek, .later].flatMap { horizon in objectives.filter { $0.item.horizon == horizon } }
    }

    /// Review items that stand in Today as plain rows: all of them from an older server. With Agenda v2 the
    /// manual ones are copies of its objectives, so only what the server found by itself is left.
    public var todayReviewItems: [ReviewQueueItem] {
        guard objectives != nil else { return reviewItems }
        return reviewItems.filter { $0.source?.lowercased() != "manual" }
    }

    /// The objective or sub-task with this id, while the Agenda still lists it.
    public func agendaItem(id: String) -> AgendaItem? {
        for objective in objectives ?? [] {
            if objective.id == id { return objective.item }
            if let subtask = objective.subtasks.first(where: { $0.id == id }) { return subtask }
        }
        return nil
    }

    /// Builds the queue from a snapshot under the given privacy state. `privateSpaceKeys` are the
    /// Spaces whose content is private-local (`Space.isPrivateLocal`).
    @MainActor
    static func make(
        snapshot: DeskSnapshot,
        privateSpaceKeys: Set<String>,
        canAccessLocalSpaces: Bool
    ) -> DeskAgendaQueue {
        let permissions = snapshot.permissions.filter { perm in
            let isLocal = perm.local || privateSpaceKeys.contains(perm.spaceKey)
            return !(isLocal && !canAccessLocalSpaces)
        }
        let decisions = snapshot.openDecisions.filter { card in
            canAccessLocalSpaces || !snapshot.isPrivateCard(card, privateSpaceKeys: privateSpaceKeys)
        }
        var reviewItems: [ReviewQueueItem] = []
        if let reviewQueue = snapshot.reviewQueue {
            reviewItems = reviewQueue.items.filter { item in
                guard item.status == .open else { return false }
                if !canAccessLocalSpaces && !DeskStore.isReviewItemVisibleWhileLocked(item, spaces: snapshot.spaces) {
                    return false
                }
                return !DeskStore.isDuplicateAutoReviewItem(item)
            }
            reviewItems = DeskStore.sortedOpenReviewItems(reviewItems)
        }
        let agenda = canAccessLocalSpaces
            ? snapshot.agenda
            : snapshot.agenda?.redacted(publicWorkspaceIds: snapshot.publicWorkspaceIds)
        return DeskAgendaQueue(
            permissions: permissions,
            decisions: decisions,
            reviewItems: reviewItems,
            objectives: agenda.map(AgendaObjective.tree(of:)),
            isTruncated: agenda?.truncated ?? false
        )
    }
}
