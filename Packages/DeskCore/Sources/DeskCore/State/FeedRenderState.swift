import Foundation

/// What the iPhone Feed draws from one `SpaceFeedSlice`, copied into values once per body run. The composer
/// and the queued-prompt strip read the store themselves, so typing and Space metadata never rebuild this.
public struct FeedRenderState: Sendable {
    /// False only before the first snapshot, while the Feed shows "Loading Spaces...".
    public let hasSlice: Bool
    public let spaceKey: String
    public let label: String
    public let isPrivateLocal: Bool
    public let openDecisionCount: Int
    public let summary: String
    public let checklist: [ChecklistItem]
    public let artifacts: [ArtifactPreview]
    public let entries: [FeedDisplayEntry]
    public let entriesRevision: UInt64
    public let sliceGeneration: UInt64
    public let optimisticSends: [OptimisticFeedSend]
    public let isActivelyWorking: Bool
    public let workingPhaseText: String
    public let lastFinishedAt: String?
    public let tailSignature: FeedTailSignature
    /// The row that is still being written (`FeedStreamingTail`).
    public let streamingEntryID: String?

    @MainActor
    public init(slice: SpaceFeedSlice?) {
        let isWorking = slice?.isActivelyWorking ?? false
        let entries = slice?.groupedEntries ?? []
        hasSlice = slice != nil
        spaceKey = slice?.spaceKey ?? FeedDraftStore.fallbackSpaceKey
        label = slice?.label ?? ""
        isPrivateLocal = slice?.isPrivateLocal ?? false
        openDecisionCount = slice?.openDecisionCount ?? 0
        summary = slice?.summary ?? ""
        checklist = slice?.checklist ?? []
        artifacts = slice?.artifacts ?? []
        self.entries = entries
        entriesRevision = slice?.entriesRevision ?? 0
        sliceGeneration = slice?.generation ?? 0
        optimisticSends = slice?.optimisticSends ?? []
        isActivelyWorking = isWorking
        workingPhaseText = slice?.workingPhaseText ?? ""
        lastFinishedAt = slice?.lastFinishedAt
        tailSignature = slice?.tailSignature ?? FeedTailSignature.make(
            spaceKey: FeedDraftStore.fallbackSpaceKey,
            items: [],
            optimisticSends: [],
            isWorking: false
        )
        streamingEntryID = FeedStreamingTail.liveEntryID(in: entries, isWorking: isWorking)
    }

    /// Nothing to show yet and nothing on its way: the list shows its "No recent messages" placeholder.
    public var showsEmptyPlaceholder: Bool {
        entries.isEmpty && optimisticSends.isEmpty && !isActivelyWorking
    }

    /// True when the list (summary cards and conversation rows) has anything to draw.
    public var hasListContent: Bool {
        openDecisionCount > 0
            || !summary.isEmpty
            || !checklist.isEmpty
            || !artifacts.isEmpty
            || !entries.isEmpty
            || showsEmptyPlaceholder
    }

    /// True when the list would draw the same as for `other`, without walking its rows: `entriesRevision`
    /// changes with every change to a slice's `entries`, and `sliceGeneration` tells slices apart. Only what the list shows counts, so an optimistic send, a new
    /// phase text or a status flip leaves up to 150 rows alone.
    public func hasSameList(as other: FeedRenderState) -> Bool {
        hasSlice == other.hasSlice
            && spaceKey == other.spaceKey
            && sliceGeneration == other.sliceGeneration
            && entriesRevision == other.entriesRevision
            && streamingEntryID == other.streamingEntryID
            && showsEmptyPlaceholder == other.showsEmptyPlaceholder
            && label == other.label
            && isPrivateLocal == other.isPrivateLocal
            && openDecisionCount == other.openDecisionCount
            && summary == other.summary
            && checklist == other.checklist
            && artifacts == other.artifacts
    }
}

/// What the iPhone composer shows, apart from its focus and sending state. Only the composer reads it, so a
/// keystroke (`draft`) or a voice change does not reach the conversation above.
public struct FeedComposerInputs: Equatable, Sendable {
    public let spaceKey: String?
    public let spaceLabel: String?
    public let isVoiceSealed: Bool
    public let isBusyTarget: Bool
    public let canRollOver: Bool
    public let isRollingOver: Bool
    public let voiceEligibility: VoiceEligibility?
    public let staleAgySpaceKey: String?
    public let staleAgySpaceLabel: String?
    public let draft: String
    public let isVoiceOpen: Bool
    public let voiceTargetSpaceKey: String?

    @MainActor
    public init(store: DeskStore) {
        let slice = store.currentFeedSlice
        spaceKey = slice?.spaceKey
        spaceLabel = slice?.label
        isVoiceSealed = slice.map { $0.space?.isVoiceSealed ?? $0.isPrivateLocal } ?? false
        isBusyTarget = slice?.isBusyTarget ?? false
        canRollOver = slice?.space?.canRollOver ?? false
        isRollingOver = store.isRollingOver(space: slice?.space)
        voiceEligibility = slice?.space?.voiceEligibility
        staleAgySpaceKey = store.voice.staleAgySpaceKey
        staleAgySpaceLabel = store.voice.staleAgySpaceLabel
        draft = store.composerDraft(for: slice?.spaceKey)
        isVoiceOpen = store.voice.isOpen
        voiceTargetSpaceKey = store.voice.targetSpaceKey
    }
}
