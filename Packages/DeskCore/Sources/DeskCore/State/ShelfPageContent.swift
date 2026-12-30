import Foundation

/// What the shelf's Agenda page lists, copied from the store once per body run, so the page can keep
/// showing it while the shelf is closed (`HiddenContentCache`).
public struct ShelfAgendaContent: Sendable {
    public let permissions: [PermissionPrompt]
    public let openDecisions: [DecisionCard]
    public let openReviewItems: [ReviewQueueItem]
    public let resolvedDecisions: [DecisionCard]
    public let completedReviewItems: [ReviewQueueItem]
    public let showAgentOptionButtons: Bool
    private let spaces: [Space]

    @MainActor
    public init(store: DeskStore) {
        permissions = store.visiblePermissions
        openDecisions = store.openDecisions
        openReviewItems = store.deduplicatedOpenReviewQueueItems
        resolvedDecisions = store.resolvedDecisions
        completedReviewItems = store.deduplicatedCompletedReviewQueueItems
        showAgentOptionButtons = store.showAgentOptionButtons
        spaces = store.snapshot.spaces
    }

    public var needsApprovalCount: Int { openDecisions.count + permissions.count }
    public var historyCount: Int { resolvedDecisions.count + completedReviewItems.count }
    public var isClear: Bool { permissions.isEmpty && openDecisions.isEmpty && openReviewItems.isEmpty }

    /// The Space a review item belongs to, by its `spaceId` or `spaceLabel`.
    public func space(for item: ReviewQueueItem) -> Space? {
        DeskStore.resolveReviewQueueSpace(for: item, in: spaces)
    }
}

/// What the shelf's Fleet page shows. See `ShelfAgendaContent`.
public struct ShelfFleetContent: Sendable {
    public let telemetry: FleetTelemetry
    public let healthStrip: FleetHealthStripSummary
    public let reviewGroups: [FleetSpaceReviewGroup]
    public let spaceCount: Int
    public let isRollingOver: Bool

    @MainActor
    public init(store: DeskStore) {
        let base = store.snapshot
        let live = DeskSnapshot(
            schemaVersion: base.schemaVersion,
            generatedAt: store.lastSnapshotGeneratedAt > 0 ? store.lastSnapshotGeneratedAt : base.generatedAt,
            port: base.port,
            portKind: base.portKind,
            herdrOnline: base.herdrOnline,
            herdrError: base.herdrError,
            spaces: base.spaces,
            decisions: base.decisions,
            permissions: base.permissions,
            rolloverCandidates: base.rolloverCandidates,
            voice: base.voice,
            telemetry: store.telemetrySnapshot,
            reviewQueue: base.reviewQueue,
            agenda: base.agenda,
            approvals: base.approvals,
            inbox: base.inbox,
            spaceGroups: base.spaceGroups,
            decisionThreads: base.decisionThreads,
            security: base.security,
            attendance: base.attendance
        )
        telemetry = store.telemetrySnapshot
        healthStrip = FleetDashboardFormatter.healthStrip(snapshot: live)
        reviewGroups = FleetDashboardFormatter.reviewGroups(snapshot: base)
        spaceCount = base.spaces.count
        isRollingOver = store.isRollingOver
    }
}
