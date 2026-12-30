import Foundation
import Observation

/// Fine-grained `@Observable` per-Space feed slice maintained by `DeskStore`.
///
/// Views such as `MacFeedView` and `FeedTabView` observe `store.currentFeedSlice` (or
/// `store.feedSlice(for:)`) rather than `store.snapshot` directly so that:
/// - Idle 2.5 s snapshot heartbeats (advancing `generatedAt`, `space.updatedAt`, `techStats`) cause
///   **zero** stored-property mutations and **zero** SwiftUI view invalidations.
/// - Activity in other Spaces never invalidates the currently viewed Space's feed.
/// - `groupedEntries` and `tailSignature` are recomputed only when this Space's feed, optimistic
///   sends, working state, or `showTurnReceipts` preference actually change.
@MainActor
@Observable
public final class SpaceFeedSlice {
    public let spaceKey: String

    public private(set) var space: Space?
    public private(set) var label: String = ""
    public private(set) var status: PaneStatus = .unknown
    public private(set) var isActivelyWorking: Bool = false
    public private(set) var isBlocked: Bool = false
    public private(set) var isPrivateLocal: Bool = false
    public private(set) var activePaneId: String?
    public private(set) var summary: String = ""
    public private(set) var checklist: [ChecklistItem] = []
    public private(set) var artifacts: [ArtifactPreview] = []
    public private(set) var openDecisionCount: Int = 0
    public private(set) var queuedPrompts: [QueuedPromptItem] = []
    public private(set) var lastFinishedAt: String?

    public private(set) var items: [FeedItem] = []
    public private(set) var groupedEntries: [FeedDisplayEntry] = []
    public private(set) var optimisticSends: [OptimisticFeedSend] = []
    public private(set) var workingPhaseText: String = "Thinking..."
    public private(set) var tailSignature: FeedTailSignature
    public private(set) var paneTitlesById: [String: String] = [:]

    /// Monotonically incremented only when `items`, `groupedEntries`, or `optimisticSends` actually change.
    public private(set) var feedRevision: UInt64 = 0
    /// Monotonically incremented only when `items` or `groupedEntries` actually change (excludes optimistic sends).
    public private(set) var entriesRevision: UInt64 = 0
    /// Different for every slice. A Space that goes away and comes back gets a new slice whose revisions start
    /// over, so `entriesRevision` alone cannot tell the two apart.
    public let generation: UInt64
    /// Monotonically incremented only when non-feed Space metadata (`label`, `status`, `summary`, etc.) changes.
    public private(set) var metadataRevision: UInt64 = 0

    @ObservationIgnored private var lastShowTurnReceipts: Bool = true
    @ObservationIgnored private var lastCanAccessLocalSpaces: Bool = true

    private static var lastGeneration: UInt64 = 0

    public init(spaceKey: String) {
        self.spaceKey = spaceKey
        Self.lastGeneration &+= 1
        generation = Self.lastGeneration
        self.tailSignature = FeedTailSignature.make(
            spaceKey: spaceKey,
            items: [],
            optimisticSends: [],
            isWorking: false,
            feedRevision: 0
        )
    }

    /// True when the Space is actively working or waiting on a blocked permission prompt.
    public var isBusyTarget: Bool {
        isActivelyWorking || isBlocked
    }

    /// Applies an incoming Space snapshot slice, mutating stored `@Observable` properties strictly
    /// when their semantic values changed.
    internal func update(
        space incomingSpace: Space?,
        optimisticSends incomingOptimistic: [OptimisticFeedSend],
        canAccessLocalSpaces: Bool,
        showTurnReceipts: Bool
    ) {
        guard let incomingSpace else {
            reset(showTurnReceipts: showTurnReceipts)
            return
        }

        let isSpaceLocked = incomingSpace.isPrivateLocal && !canAccessLocalSpaces
        let nextIsWorking = incomingSpace.isActivelyWorking
        let nextIsBlocked = incomingSpace.isBlocked
        let nextIsPrivateLocal = incomingSpace.isPrivateLocal
        let nextActivePaneId = incomingSpace.primaryPaneId ?? incomingSpace.primaryPane?.paneId
        let nextQueuedPrompts = incomingSpace.activeQueuedPrompts
        var nextPaneTitles: [String: String] = [:]
        nextPaneTitles.reserveCapacity(incomingSpace.panes.count)
        for pane in incomingSpace.panes {
            nextPaneTitles[pane.paneId] = pane.title
        }

        // Fast-path: avoid re-filtering and deep-comparing `items` when the incoming feed matches
        // the already-applied Space feed under the same privacy boundary.
        let existingSpace = space
        let needsFeedRecompute = existingSpace == nil
            || lastCanAccessLocalSpaces != canAccessLocalSpaces
            || existingSpace!.isPrivateLocal != incomingSpace.isPrivateLocal
            || existingSpace!.feed != incomingSpace.feed
        lastCanAccessLocalSpaces = canAccessLocalSpaces

        let nextVisibleItems: [FeedItem]
        let itemsChanged: Bool
        if needsFeedRecompute {
            let computed = FeedDisplayGrouper.visibleItems(
                from: incomingSpace.feed,
                isSpaceLocked: isSpaceLocked,
                canAccessLocalSpaces: canAccessLocalSpaces
            )
            itemsChanged = (items != computed)
            nextVisibleItems = computed
        } else {
            nextVisibleItems = items
            itemsChanged = false
        }

        let nextWorkingPhaseText = FeedDisplayGrouper.activeWorkingPhaseText(
            space: incomingSpace,
            visibleItems: nextVisibleItems
        )

        var metadataChanged = false
        var feedChanged = false
        var entriesChanged = false

        if label != incomingSpace.label {
            label = incomingSpace.label
            metadataChanged = true
        }
        if status != incomingSpace.status {
            status = incomingSpace.status
            metadataChanged = true
        }
        if isActivelyWorking != nextIsWorking {
            isActivelyWorking = nextIsWorking
            metadataChanged = true
        }
        if isBlocked != nextIsBlocked {
            isBlocked = nextIsBlocked
            metadataChanged = true
        }
        if isPrivateLocal != nextIsPrivateLocal {
            isPrivateLocal = nextIsPrivateLocal
            metadataChanged = true
        }
        if activePaneId != nextActivePaneId {
            activePaneId = nextActivePaneId
            metadataChanged = true
        }
        if paneTitlesById != nextPaneTitles {
            paneTitlesById = nextPaneTitles
            metadataChanged = true
        }
        if summary != incomingSpace.summary {
            summary = incomingSpace.summary
            metadataChanged = true
        }
        if checklist != incomingSpace.checklist {
            checklist = incomingSpace.checklist
            metadataChanged = true
        }
        if artifacts != incomingSpace.artifacts {
            artifacts = incomingSpace.artifacts
            metadataChanged = true
        }
        if openDecisionCount != incomingSpace.openDecisionCount {
            openDecisionCount = incomingSpace.openDecisionCount
            metadataChanged = true
        }
        if queuedPrompts != nextQueuedPrompts {
            queuedPrompts = nextQueuedPrompts
            metadataChanged = true
        }
        if lastFinishedAt != incomingSpace.lastFinishedAt {
            lastFinishedAt = incomingSpace.lastFinishedAt
            metadataChanged = true
        }
        if workingPhaseText != nextWorkingPhaseText {
            workingPhaseText = nextWorkingPhaseText
            metadataChanged = true
        }

        let turnReceiptsFlagChanged = (lastShowTurnReceipts != showTurnReceipts)
        if itemsChanged {
            items = nextVisibleItems
            feedChanged = true
            entriesChanged = true
        }
        if itemsChanged || turnReceiptsFlagChanged {
            lastShowTurnReceipts = showTurnReceipts
            let nextEntries = FeedDisplayGrouper.group(nextVisibleItems, showTurnReceipts: showTurnReceipts)
            if groupedEntries != nextEntries {
                groupedEntries = nextEntries
                entriesChanged = true
            }
            feedChanged = true
        }

        let optimisticChanged = (optimisticSends != incomingOptimistic)
        if optimisticChanged {
            optimisticSends = incomingOptimistic
            feedChanged = true
        }

        if entriesChanged {
            entriesRevision &+= 1
        }

        // O(1) tail signature update when feed items, optimistic sends, or working state changed.
        if itemsChanged || optimisticChanged || tailSignature.isWorking != nextIsWorking {
            let nextSignature = FeedTailSignature.make(
                spaceKey: spaceKey,
                items: items,
                optimisticSends: optimisticSends,
                isWorking: nextIsWorking,
                feedRevision: entriesRevision
            )
            if tailSignature != nextSignature {
                tailSignature = nextSignature
            }
        }

        // Update cached `space` reference without re-comparing the entire `feed` array a second time.
        let spaceSemanticallyChanged: Bool
        if let existing = existingSpace {
            spaceSemanticallyChanged = needsFeedRecompute
                || !existing.isMetadataSemanticallyEqualIgnoringFeedAndTimestamps(to: incomingSpace)
        } else {
            spaceSemanticallyChanged = true
        }
        if spaceSemanticallyChanged {
            space = incomingSpace
        }

        if metadataChanged {
            metadataRevision &+= 1
        }
        if feedChanged {
            feedRevision &+= 1
        }
    }

    /// Fast-path update when only optimistic sends changed for this Space.
    internal func updateOptimisticSends(_ incomingOptimistic: [OptimisticFeedSend]) {
        guard optimisticSends != incomingOptimistic else { return }
        optimisticSends = incomingOptimistic
        let nextSignature = FeedTailSignature.make(
            spaceKey: spaceKey,
            items: items,
            optimisticSends: optimisticSends,
            isWorking: isActivelyWorking,
            feedRevision: entriesRevision
        )
        if tailSignature != nextSignature {
            tailSignature = nextSignature
        }
        feedRevision &+= 1
    }

    /// Fast-path update when only `showTurnReceipts` preference changed.
    internal func updateShowTurnReceipts(_ showTurnReceipts: Bool) {
        guard lastShowTurnReceipts != showTurnReceipts else { return }
        lastShowTurnReceipts = showTurnReceipts
        let nextEntries = FeedDisplayGrouper.group(items, showTurnReceipts: showTurnReceipts)
        if groupedEntries != nextEntries {
            groupedEntries = nextEntries
            entriesRevision &+= 1
            feedRevision &+= 1
        }
    }

    internal func reset(showTurnReceipts: Bool = true) {
        var metadataChanged = false
        var feedChanged = false
        var entriesChanged = false

        if space != nil { space = nil; metadataChanged = true }
        if !label.isEmpty { label = ""; metadataChanged = true }
        if status != .unknown { status = .unknown; metadataChanged = true }
        if isActivelyWorking { isActivelyWorking = false; metadataChanged = true }
        if isBlocked { isBlocked = false; metadataChanged = true }
        if isPrivateLocal { isPrivateLocal = false; metadataChanged = true }
        if activePaneId != nil { activePaneId = nil; metadataChanged = true }
        if !paneTitlesById.isEmpty { paneTitlesById = [:]; metadataChanged = true }
        if !summary.isEmpty { summary = ""; metadataChanged = true }
        if !checklist.isEmpty { checklist = []; metadataChanged = true }
        if !artifacts.isEmpty { artifacts = []; metadataChanged = true }
        if openDecisionCount != 0 { openDecisionCount = 0; metadataChanged = true }
        if !queuedPrompts.isEmpty { queuedPrompts = []; metadataChanged = true }
        if lastFinishedAt != nil { lastFinishedAt = nil; metadataChanged = true }
        if workingPhaseText != "Thinking..." { workingPhaseText = "Thinking..."; metadataChanged = true }

        lastShowTurnReceipts = showTurnReceipts
        lastCanAccessLocalSpaces = true
        if !items.isEmpty { items = []; feedChanged = true; entriesChanged = true }
        if !groupedEntries.isEmpty { groupedEntries = []; feedChanged = true; entriesChanged = true }
        if !optimisticSends.isEmpty { optimisticSends = []; feedChanged = true }

        if entriesChanged { entriesRevision &+= 1 }

        let emptySig = FeedTailSignature.make(
            spaceKey: spaceKey,
            items: [],
            optimisticSends: [],
            isWorking: false,
            feedRevision: entriesRevision
        )
        if tailSignature != emptySig {
            tailSignature = emptySig
        }

        if metadataChanged { metadataRevision &+= 1 }
        if feedChanged { feedRevision &+= 1 }
    }
}

// MARK: - Semantic Snapshot Equality (Ignoring Volatile Heartbeat Timestamps / Uptime Ticks)

public extension Pane {
    /// Compares two `Pane` snapshots while ignoring the volatile `updatedAt` poll timestamp.
    func isSemanticallyEqualIgnoringUpdatedAt(to other: Pane) -> Bool {
        paneId == other.paneId
            && workspaceId == other.workspaceId
            && tabId == other.tabId
            && title == other.title
            && agent == other.agent
            && status == other.status
            && role == other.role
            && cwd == other.cwd
            && model == other.model
            && effort == other.effort
            && ctxPct == other.ctxPct
            && quota5h == other.quota5h
            && quotaWk == other.quotaWk
            && local == other.local
            && focused == other.focused
            && staleAgyBinary == other.staleAgyBinary
    }
}

public extension Space {
    /// Compares all non-feed metadata + panes on two `Space` snapshots while ignoring volatile
    /// `updatedAt` timestamps so callers that already compared `feed` do not compare 150 items twice.
    func isMetadataSemanticallyEqualIgnoringFeedAndTimestamps(to other: Space) -> Bool {
        guard spaceKey == other.spaceKey,
              workspaceId == other.workspaceId,
              number == other.number,
              label == other.label,
              isAthena == other.isAthena,
              focused == other.focused,
              status == other.status,
              summary == other.summary,
              checklist == other.checklist,
              checklistSource == other.checklistSource,
              ctxPct == other.ctxPct,
              activeOffload == other.activeOffload,
              paneCount == other.paneCount,
              tabCount == other.tabCount,
              openDecisionCount == other.openDecisionCount,
              blockedCount == other.blockedCount,
              local == other.local,
              primaryPaneId == other.primaryPaneId,
              lastFinishedAt == other.lastFinishedAt,
              blockedSince == other.blockedSince,
              lastLine == other.lastLine,
              gitBranch == other.gitBranch,
              queuedPrompts == other.queuedPrompts,
              artifacts == other.artifacts,
              feedTotalCount == other.feedTotalCount,
              feedTruncated == other.feedTruncated,
              panes.count == other.panes.count
        else {
            return false
        }
        for idx in panes.indices {
            if !panes[idx].isSemanticallyEqualIgnoringUpdatedAt(to: other.panes[idx]) {
                return false
            }
        }
        return true
    }

    /// Compares two `Space` snapshots while ignoring volatile `updatedAt` poll timestamps on the
    /// Space and its panes (which `desk-server` refreshes with `Date.now()` every 2.5 s).
    func isSemanticallyEqualIgnoringTimestamps(to other: Space) -> Bool {
        isMetadataSemanticallyEqualIgnoringFeedAndTimestamps(to: other)
            && feed == other.feed
    }
}

// MARK: - Bounded Client-Side Hydrated Space Feed LRU Cache

/// Bounded LRU cache of already-hydrated Space feeds (default 8 recently viewed Spaces).
///
/// Under `lazy-feeds-v1`, switching away from a Space causes the server to send a 3-item tail
/// preview (`feedTruncated: true`) for background Spaces. Keeping hydrated feeds in this LRU
/// prevents a 3 -> 150 layout explosion when switching back, while `DeskStore` keeps the exact
/// wire-level `protocolSnapshot` untouched so `SnapshotDelta` and hydration checks stay exact.
public struct SpaceFeedLRUCache: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var feed: [FeedItem]
        public var totalCount: Int?
        public var updatedAt: Double
        public var isPrivateLocal: Bool

        public init(feed: [FeedItem], totalCount: Int?, updatedAt: Double, isPrivateLocal: Bool) {
            self.feed = feed
            self.totalCount = totalCount
            self.updatedAt = updatedAt
            self.isPrivateLocal = isPrivateLocal
        }
    }

    public static let defaultCapacity = 8
    public static let defaultWindowCap = 150

    public let capacity: Int
    private var entries: [String: Entry] = [:]
    /// Ordered from least-recently used (`first`) to most-recently used (`last`).
    private var recencyOrder: [String] = []

    public init(capacity: Int = SpaceFeedLRUCache.defaultCapacity) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }

    public var orderedKeys: [String] { recencyOrder }

    public func entry(for spaceKey: String) -> Entry? {
        entries[spaceKey]
    }

    /// Stores or replaces an authoritative hydrated feed and marks `spaceKey` most-recently used.
    public mutating func store(
        spaceKey: String,
        feed: [FeedItem],
        totalCount: Int?,
        updatedAt: Double,
        isPrivateLocal: Bool
    ) {
        entries[spaceKey] = Entry(
            feed: feed,
            totalCount: totalCount,
            updatedAt: updatedAt,
            isPrivateLocal: isPrivateLocal
        )
        promoteToMRU(spaceKey)
        evictIfNeeded()
    }

    public var hasRoom: Bool { entries.count < capacity }

    /// Stores the feed of a Space nobody has opened yet, as the least-recently used one: it never pushes
    /// out a viewed Space (nothing is stored without room) and is the first to go when one needs room.
    public mutating func storePrefetched(spaceKey: String, feed: [FeedItem], totalCount: Int?, updatedAt: Double) {
        guard hasRoom, entries[spaceKey] == nil else { return }
        entries[spaceKey] = Entry(feed: feed, totalCount: totalCount, updatedAt: updatedAt, isPrivateLocal: false)
        recencyOrder.insert(spaceKey, at: 0)
    }

    /// Marks an existing cached Space as most-recently used (e.g. when switching back to it).
    public mutating func touch(_ spaceKey: String) {
        guard entries[spaceKey] != nil else { return }
        promoteToMRU(spaceKey)
    }

    /// Merges a lazy background truncated tail preview onto an already-hydrated cached feed without
    /// altering LRU recency order (so noisy background Spaces never evict recently viewed Spaces).
    /// Returns the merged feed if a cached entry existed, or `nil` if `spaceKey` is not cached.
    @discardableResult
    public mutating func mergeBackgroundPreview(
        spaceKey: String,
        previewTail: [FeedItem],
        totalCount: Int?,
        updatedAt: Double,
        isPrivateLocal: Bool,
        windowCap: Int = SpaceFeedLRUCache.defaultWindowCap
    ) -> [FeedItem]? {
        guard var existing = entries[spaceKey] else { return nil }
        // If server indicates the conversation was cleared/shrunk below our cached size, accept the preview.
        if let totalCount, totalCount <= previewTail.count {
            existing.feed = previewTail
            existing.totalCount = totalCount
            existing.updatedAt = updatedAt
            existing.isPrivateLocal = isPrivateLocal
            entries[spaceKey] = existing
            return previewTail
        }
        let merged = Self.mergeTailPreview(
            cached: existing.feed,
            previewTail: previewTail,
            windowCap: windowCap
        )
        existing.feed = merged
        existing.totalCount = totalCount ?? max(existing.totalCount ?? merged.count, merged.count)
        existing.updatedAt = updatedAt
        existing.isPrivateLocal = isPrivateLocal
        entries[spaceKey] = existing
        return merged
    }

    /// Pure merge of a background truncated tail preview onto an already-hydrated feed.
    /// Aligns on the earliest shared item ID so both in-place tail edits and newly appended tail
    /// items merge seamlessly without duplicating or wiping earlier hydrated history.
    public static func mergeTailPreview(
        cached: [FeedItem],
        previewTail: [FeedItem],
        windowCap: Int = SpaceFeedLRUCache.defaultWindowCap
    ) -> [FeedItem] {
        guard !previewTail.isEmpty else { return cached }
        guard !cached.isEmpty else { return previewTail }

        // Look for the earliest item in `previewTail` that appears in `cached` (searching from tail).
        var anchorCacheIndex: Int?
        var anchorPreviewIndex: Int?
        for (pIdx, pItem) in previewTail.enumerated() {
            if let cIdx = cached.lastIndex(where: { $0.id == pItem.id }) {
                anchorCacheIndex = cIdx
                anchorPreviewIndex = pIdx
                break
            }
        }

        var merged: [FeedItem]
        if let cIdx = anchorCacheIndex, let pIdx = anchorPreviewIndex {
            // Keep everything strictly before `cIdx`, plus any preview items from `pIdx` onward
            // (preserving updates/appends and any preceding preview items if pIdx > 0).
            if pIdx == 0 {
                merged = Array(cached.prefix(cIdx)) + previewTail
            } else {
                let prefixEnd = max(0, cIdx - pIdx)
                merged = Array(cached.prefix(prefixEnd)) + previewTail
            }
        } else {
            // Disjoint tail (e.g. >3 brand new items arrived while Space was in background):
            // append preview tail to cached history until authoritative hydration reconciles.
            merged = cached + previewTail
        }

        if windowCap >= 0, merged.count > windowCap {
            merged = Array(merged.suffix(windowCap))
        }
        return merged
    }

    public mutating func remove(_ spaceKey: String) {
        entries.removeValue(forKey: spaceKey)
        recencyOrder.removeAll { $0 == spaceKey }
    }

    public mutating func prune(keeping liveSpaceKeys: Set<String>) {
        for key in Array(entries.keys) where !liveSpaceKeys.contains(key) {
            entries.removeValue(forKey: key)
        }
        recencyOrder.removeAll { !liveSpaceKeys.contains($0) }
    }

    public mutating func scrubPrivate(privateSpaceKeys: Set<String>) {
        for (key, entry) in entries where entry.isPrivateLocal || privateSpaceKeys.contains(key) {
            entries.removeValue(forKey: key)
        }
        recencyOrder.removeAll { entries[$0] == nil }
    }

    public mutating func removeAll() {
        entries.removeAll()
        recencyOrder.removeAll()
    }

    private mutating func promoteToMRU(_ spaceKey: String) {
        recencyOrder.removeAll { $0 == spaceKey }
        recencyOrder.append(spaceKey)
    }

    private mutating func evictIfNeeded() {
        while recencyOrder.count > capacity {
            let evicted = recencyOrder.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }
}

public extension MachineTelemetry {
    func isSemanticallyEqualIgnoringAge(to other: MachineTelemetry) -> Bool {
        label == other.label
            && isLocal == other.isLocal
            && reachable == other.reachable
            && health == other.health
            && mode == other.mode
            && memFreeGb == other.memFreeGb
            && diskFreeGb == other.diskFreeGb
            && floorGb == other.floorGb
            && load1m == other.load1m
            && cpus == other.cpus
            && jobs == other.jobs
            && suites == other.suites
            && containers == other.containers
            && agents == other.agents
            && runningWork == other.runningWork
            && error == other.error
    }
}

public extension GcpBurstTelemetry {
    func isSemanticallyEqualIgnoringAge(to other: GcpBurstTelemetry) -> Bool {
        configured == other.configured
            && running == other.running
            && stopped == other.stopped
            && hourlyUsd == other.hourlyUsd
            && mtdUsd == other.mtdUsd
            && capUsd == other.capUsd
            && error == other.error
    }
}

public extension QuotaAccountTelemetry {
    func isSemanticallyEqualIgnoringAge(to other: QuotaAccountTelemetry) -> Bool {
        account == other.account
            && label == other.label
            && state == other.state
            && sessionPct == other.sessionPct
            && sessionResetAt == other.sessionResetAt
            && weekPct == other.weekPct
            && weekResetAt == other.weekResetAt
            && stale == other.stale
            && reason == other.reason
    }
}

public extension LicenceRouteTelemetry {
    func isSemanticallyEqualIgnoringAge(to other: LicenceRouteTelemetry) -> Bool {
        route == other.route
            && label == other.label
            && status == other.status
            && goesTo == other.goesTo
            && account == other.account
            && weekPct == other.weekPct
            && weekResetAt == other.weekResetAt
    }
}

public extension TechStatsTelemetry {
    /// Compares server health telemetry while ignoring per-tick volatile uptime/RSS/refresh timing.
    func isSemanticallyEqualIgnoringVolatileTicks(to other: TechStatsTelemetry) -> Bool {
        serverGitSha == other.serverGitSha
            && nodeVersion == other.nodeVersion
            && localWsClients == other.localWsClients
            && remoteWsClients == other.remoteWsClients
            && pairedDeviceCount == other.pairedDeviceCount
            && spacesTotal == other.spacesTotal
            && panesByAgent == other.panesByAgent
            && panesByStatus == other.panesByStatus
            && herdrOnline == other.herdrOnline
            && voiceEngine == other.voiceEngine
            && activeVoiceSessions == other.activeVoiceSessions
    }
}

public extension FleetTelemetry {
    /// Compares fleet telemetry while ignoring volatile poll timestamps, `ageS`, and per-tick
    /// `techStats` uptime/RSS/refresh counters.
    func isSemanticallyEqualIgnoringVolatileTicks(to other: FleetTelemetry) -> Bool {
        guard gcpBurst.isSemanticallyEqualIgnoringAge(to: other.gcpBurst),
              machines.count == other.machines.count,
              quotas.count == other.quotas.count,
              licences.count == other.licences.count,
              tokenDays == other.tokenDays,
              weeklyTotalTokens == other.weeklyTotalTokens,
              ledgerReason == other.ledgerReason,
              tokenSummary30d == other.tokenSummary30d
        else {
            return false
        }

        for idx in machines.indices {
            if !machines[idx].isSemanticallyEqualIgnoringAge(to: other.machines[idx]) {
                return false
            }
        }
        for idx in quotas.indices {
            if !quotas[idx].isSemanticallyEqualIgnoringAge(to: other.quotas[idx]) {
                return false
            }
        }
        for idx in licences.indices {
            if !licences[idx].isSemanticallyEqualIgnoringAge(to: other.licences[idx]) {
                return false
            }
        }

        switch (audioRoute, other.audioRoute) {
        case (nil, nil):
            break
        case (let lhs?, let rhs?):
            guard lhs.input == rhs.input,
                  lhs.output == rhs.output,
                  lhs.blackholeActive == rhs.blackholeActive
            else { return false }
        default:
            return false
        }

        switch (quotaBurn, other.quotaBurn) {
        case (nil, nil):
            break
        case (let lhs?, let rhs?):
            guard lhs.windowHours == rhs.windowHours,
                  lhs.paceMinutes == rhs.paceMinutes,
                  lhs.totalTokens5h == rhs.totalTokens5h,
                  lhs.spaces == rhs.spaces,
                  lhs.windows == rhs.windows,
                  lhs.partial == rhs.partial
            else { return false }
        default:
            return false
        }

        switch (licensePool, other.licensePool) {
        case (nil, nil):
            break
        case (let lhs?, let rhs?):
            guard lhs.error == rhs.error,
                  lhs.providers == rhs.providers
            else { return false }
        default:
            return false
        }

        switch (techStats, other.techStats) {
        case (nil, nil):
            break
        case (let lhs?, let rhs?):
            guard lhs.isSemanticallyEqualIgnoringVolatileTicks(to: rhs) else { return false }
        default:
            return false
        }

        return true
    }
}

public extension DeskSnapshot {
    /// Compares top-level non-Space fields (ignoring `generatedAt`, volatile telemetry ticks, and `spaces`).
    func isTopLevelSemanticallyEqualIgnoringSpacesAndVolatileMetadata(to other: DeskSnapshot) -> Bool {
        schemaVersion == other.schemaVersion
            && port == other.port
            && portKind == other.portKind
            && herdrOnline == other.herdrOnline
            && herdrError == other.herdrError
            && decisions == other.decisions
            && permissions == other.permissions
            && rolloverCandidates == other.rolloverCandidates
            && voice == other.voice
            && reviewQueue == other.reviewQueue
            && agenda == other.agenda
            && approvals == other.approvals
            && inbox == other.inbox
            && spaceGroups == other.spaceGroups
            && decisionThreads == other.decisionThreads
            && security == other.security
            && telemetry.isSemanticallyEqualIgnoringVolatileTicks(to: other.telemetry)
    }

    /// True when two snapshots are semantically identical across Spaces, feeds, decisions,
    /// permissions, review queue, voice status, security policy, and non-volatile telemetry —
    /// ignoring `generatedAt`, Space/pane `updatedAt` timestamps, and volatile telemetry tick counters.
    func isSemanticallyEqualIgnoringVolatileMetadata(to other: DeskSnapshot) -> Bool {
        guard isTopLevelSemanticallyEqualIgnoringSpacesAndVolatileMetadata(to: other),
              spaces.count == other.spaces.count
        else {
            return false
        }
        for idx in spaces.indices {
            if !spaces[idx].isSemanticallyEqualIgnoringTimestamps(to: other.spaces[idx]) {
                return false
            }
        }
        return true
    }
}
