import AppKit
import DeskCore
import SwiftUI
import UniformTypeIdentifiers

private struct MacFeedComposerContext {
    let draft: String
    let isVoiceOpen: Bool
    let voiceTargetSpaceKey: String?
    let staleAgySpaceKey: String?
    let staleAgySpaceLabel: String?
    let isRollingOver: Bool

    static let empty = MacFeedComposerContext(
        draft: "",
        isVoiceOpen: false,
        voiceTargetSpaceKey: nil,
        staleAgySpaceKey: nil,
        staleAgySpaceLabel: nil,
        isRollingOver: false
    )
}

/// Non-`@Observable` cache preserving the last active feed render snapshot so hidden `MacFeedView`
/// instances (e.g. while viewing Terminal, Files, Queue, Roadmap, or Fleet) read zero `@Observable`
/// properties from `DeskStore` / `SpaceFeedSlice` while keeping `ScrollView` layout height & offset intact.
@MainActor
private final class MacFeedFreezeCache {
    /// What the Feed keeps showing while Terminal or another pane covers it. Dropped when private content locks.
    let renderState = HiddenContentCache<MacFeedRenderState>()
    let composer = HiddenContentCache<MacFeedComposerContext>()
    var hasBeenShown: Bool = false
    var isActive: Bool = false
    var actionBridge: MacFeedRowActionBridge?
}

private struct MacVoiceEligibilityWarningCard: View {
    let eligibility: VoiceEligibility
    let fallback: Space?
    let canRollOver: Bool
    let isRollingOver: Bool
    let onRollOver: (() -> Void)?
    let onSwitch: (Space) -> Void
    let onDismiss: () -> Void
    @Environment(\.deskPalette) private var palette

    private var staleSpaceLabel: String? {
        if case .staleAgyBinary(let label) = eligibility {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Space" : trimmed
        }
        return nil
    }

    private var isStale: Bool { staleSpaceLabel != nil }
    private var showsRefreshButton: Bool { staleSpaceLabel != nil && canRollOver && onRollOver != nil }
    private var accentColor: Color { isStale ? palette.waiting : palette.blocked }
    private var iconName: String { isStale ? "arrow.clockwise.circle.fill" : "mic.slash.fill" }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: iconName)
                .foregroundStyle(accentColor)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(eligibility.headline)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(palette.inkPrimary)
                    Text(eligibility.explanation)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showsRefreshButton || fallback != nil {
                    HStack(spacing: 8) {
                        if let staleLabel = staleSpaceLabel, canRollOver, let onRollOver {
                            Button(action: onRollOver) {
                                HStack(spacing: 5) {
                                    if isRollingOver {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(.black)
                                        Text("Refreshing...")
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                            .font(.system(size: 10.5, weight: .bold))
                                        Text("Refresh \(staleLabel)")
                                    }
                                }
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(palette.waiting, in: Capsule())
                            }
                            .buttonStyle(MacScalePressButtonStyle())
                            .disabled(isRollingOver)
                        }
                        if let fallback {
                            Button {
                                onSwitch(fallback)
                            } label: {
                                Label("Switch to \(fallback.label)", systemImage: "arrow.right.circle.fill")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(showsRefreshButton ? palette.inkPrimary : .white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        showsRefreshButton ? palette.surfaceElevated : palette.voiceActive,
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            showsRefreshButton ? palette.hairlineStrong : Color.clear,
                                            lineWidth: 1
                                        )
                                    )
                            }
                            .buttonStyle(MacScalePressButtonStyle())
                        }
                    }
                }
            }
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Live Voice warning")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(accentColor.opacity(0.10))
        .overlay(alignment: .top) { Rectangle().fill(accentColor.opacity(0.35)).frame(height: 1) }
    }
}

/// Value-type snapshot of the active Space's feed slice passed down to `Equatable` feed subviews.
private struct MacFeedRenderState {
    let spaceKey: String
    let space: Space?
    let label: String
    let isPrivateLocal: Bool
    let openDecisionCount: Int
    let summary: String
    let checklist: [ChecklistItem]
    let artifacts: [ArtifactPreview]
    let queuedPrompts: [QueuedPromptItem]
    let lastFinishedAt: String?
    let entries: [FeedDisplayEntry]
    let optimisticSends: [OptimisticFeedSend]
    let isActivelyWorking: Bool
    let isBusyTarget: Bool
    let workingPhaseText: String
    let tailSignature: FeedTailSignature
    let feedRevision: UInt64
    let sliceGeneration: UInt64
    let entriesRevision: UInt64
    let metadataRevision: UInt64

    static let empty = MacFeedRenderState(
        spaceKey: FeedDraftStore.fallbackSpaceKey,
        space: nil,
        label: "",
        isPrivateLocal: false,
        openDecisionCount: 0,
        summary: "",
        checklist: [],
        artifacts: [],
        queuedPrompts: [],
        lastFinishedAt: nil,
        entries: [],
        optimisticSends: [],
        isActivelyWorking: false,
        isBusyTarget: false,
        workingPhaseText: "Thinking...",
        tailSignature: FeedTailSignature.make(
            spaceKey: FeedDraftStore.fallbackSpaceKey,
            items: [],
            optimisticSends: [],
            isWorking: false,
            feedRevision: 0
        ),
        feedRevision: 0,
        sliceGeneration: 0,
        entriesRevision: 0,
        metadataRevision: 0
    )

    var liveStatusMode: MacFeedLiveStatusMode? {
        guard space != nil else { return nil }
        if isActivelyWorking {
            return .working(phaseText: workingPhaseText)
        }
        if let latestPending = optimisticSends.last {
            switch latestPending.phase {
            case .sending:
                return .sending(spaceLabel: label)
            case .delivered:
                return .waitingForReply(spaceLabel: label)
            }
        }
        return nil
    }

    @MainActor
    static func from(slice: SpaceFeedSlice?) -> MacFeedRenderState {
        guard let slice else { return .empty }
        return MacFeedRenderState(
            spaceKey: slice.spaceKey,
            space: slice.space,
            label: slice.label,
            isPrivateLocal: slice.isPrivateLocal,
            openDecisionCount: slice.openDecisionCount,
            summary: slice.summary,
            checklist: slice.checklist,
            artifacts: slice.artifacts,
            queuedPrompts: slice.queuedPrompts,
            lastFinishedAt: slice.lastFinishedAt,
            entries: slice.groupedEntries,
            optimisticSends: slice.optimisticSends,
            isActivelyWorking: slice.isActivelyWorking,
            isBusyTarget: slice.isBusyTarget,
            workingPhaseText: slice.workingPhaseText,
            tailSignature: slice.tailSignature,
            feedRevision: slice.feedRevision,
            sliceGeneration: slice.generation,
            entriesRevision: slice.entriesRevision,
            metadataRevision: slice.metadataRevision
        )
    }
}

/// Stable reference bridge for lazy row/context-menu actions so `Equatable` feed rows hold only
/// value-stable primitives and never capture closures or mutable `Space` structs.
@MainActor
private final class MacFeedRowActionBridge {
    let store: DeskStore
    let router: DeskMacRouter
    var onPresentSendToSpace: (MacSendToSpacePayload) -> Void
    var onReferenceCodeTapped: (String) -> Void

    init(
        store: DeskStore,
        router: DeskMacRouter,
        onPresentSendToSpace: @escaping (MacSendToSpacePayload) -> Void,
        onReferenceCodeTapped: @escaping (String) -> Void
    ) {
        self.store = store
        self.router = router
        self.onPresentSendToSpace = onPresentSendToSpace
        self.onReferenceCodeTapped = onReferenceCodeTapped
    }

    func handleReferenceCodeTap(_ code: String) {
        onReferenceCodeTapped(code)
    }

    func openArtifact(_ artifact: ArtifactPreview) {
        router.openArtifact(artifact, store: store)
    }

    func openDecisions() {
        router.revealAgendaNeedsYou()
    }

    func copyOutput(item: FeedItem, spaceIsPrivateLocal: Bool) {
        let outputText = FeedBlockActionFormatter.extractOutput(from: item)
        let isLocal = item.local || spaceIsPrivateLocal
        DeskMacClipboard.copy(outputText, isLocal: isLocal)
        store.showToast(isLocal ? "Copied privately (concealed)" : "Copied output")
    }

    func copyCommandAndOutput(item: FeedItem, spaceIsPrivateLocal: Bool) {
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: item)
        let isLocal = item.local || spaceIsPrivateLocal
        DeskMacClipboard.copy(cmdOutputText, isLocal: isLocal)
        store.showToast(isLocal ? "Copied privately (concealed)" : "Copied command & output")
    }

    func toggleBookmark(
        spaceKey: String,
        spaceLabel: String,
        spaceIsPrivateLocal: Bool,
        item: FeedItem,
        entryId: String
    ) {
        let outputText = FeedBlockActionFormatter.extractOutput(from: item)
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: item)
        let mark = FeedBookmark(
            spaceKey: spaceKey,
            spaceLabel: spaceLabel,
            entryId: entryId,
            role: item.role,
            title: FeedBlockActionFormatter.bookmarkTitle(from: cmdOutputText),
            text: outputText,
            commandAndOutput: cmdOutputText,
            local: item.local || spaceIsPrivateLocal
        )
        _ = store.toggleBookmark(mark)
    }

    func sendToSpace(
        spaceKey: String,
        spaceLabel: String,
        spaceIsPrivateLocal: Bool,
        item: FeedItem
    ) {
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: item)
        let snippet = FeedBlockActionFormatter.formatSendToSpaceSnippet(
            fromSpaceLabel: spaceLabel,
            role: item.role,
            text: cmdOutputText
        )
        onPresentSendToSpace(
            MacSendToSpacePayload(
                sourceSpaceKey: spaceKey,
                sourceSpaceLabel: spaceLabel,
                sourceIsLocal: item.local || spaceIsPrivateLocal,
                role: item.role,
                initialText: snippet
            )
        )
    }

    func shareMarkdown(spaceLabel: String, spaceIsPrivateLocal: Bool, item: FeedItem) {
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: item)
        MacFeedMarkdownSharer.share(
            spaceLabel: spaceLabel,
            role: item.role,
            text: cmdOutputText,
            at: item.at,
            isLocal: item.local || spaceIsPrivateLocal,
            store: store
        )
    }

    func saveMarkdown(spaceLabel: String, spaceIsPrivateLocal: Bool, item: FeedItem) {
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: item)
        MacFeedMarkdownSharer.saveAsMarkdown(
            spaceLabel: spaceLabel,
            role: item.role,
            text: cmdOutputText,
            at: item.at,
            isLocal: item.local || spaceIsPrivateLocal,
            store: store
        )
    }

    func copyOutput(group: FeedActivityGroup, spaceIsPrivateLocal: Bool) {
        let outputText = FeedBlockActionFormatter.extractOutput(from: group)
        let isLocal = group.isLocal || spaceIsPrivateLocal
        DeskMacClipboard.copy(outputText, isLocal: isLocal)
        store.showToast(isLocal ? "Copied privately (concealed)" : "Copied output")
    }

    func copyCommandAndOutput(group: FeedActivityGroup, spaceIsPrivateLocal: Bool) {
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: group)
        let isLocal = group.isLocal || spaceIsPrivateLocal
        DeskMacClipboard.copy(cmdOutputText, isLocal: isLocal)
        store.showToast(isLocal ? "Copied privately (concealed)" : "Copied command & output")
    }

    func toggleBookmark(
        spaceKey: String,
        spaceLabel: String,
        spaceIsPrivateLocal: Bool,
        group: FeedActivityGroup
    ) {
        let outputText = FeedBlockActionFormatter.extractOutput(from: group)
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: group)
        let mark = FeedBookmark(
            spaceKey: spaceKey,
            spaceLabel: spaceLabel,
            entryId: group.id,
            role: .activity,
            title: FeedBlockActionFormatter.bookmarkTitle(from: group.summaryText),
            text: outputText,
            commandAndOutput: cmdOutputText,
            local: group.isLocal || spaceIsPrivateLocal
        )
        _ = store.toggleBookmark(mark)
    }

    func sendToSpace(
        spaceKey: String,
        spaceLabel: String,
        spaceIsPrivateLocal: Bool,
        group: FeedActivityGroup
    ) {
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: group)
        let snippet = FeedBlockActionFormatter.formatSendToSpaceSnippet(
            fromSpaceLabel: spaceLabel,
            role: .activity,
            text: cmdOutputText
        )
        onPresentSendToSpace(
            MacSendToSpacePayload(
                sourceSpaceKey: spaceKey,
                sourceSpaceLabel: spaceLabel,
                sourceIsLocal: group.isLocal || spaceIsPrivateLocal,
                role: .activity,
                initialText: snippet
            )
        )
    }

    func shareMarkdown(spaceLabel: String, spaceIsPrivateLocal: Bool, group: FeedActivityGroup) {
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: group)
        MacFeedMarkdownSharer.share(
            spaceLabel: spaceLabel,
            role: .activity,
            text: cmdOutputText,
            at: group.latestItem?.at,
            isLocal: group.isLocal || spaceIsPrivateLocal,
            store: store
        )
    }

    func saveMarkdown(spaceLabel: String, spaceIsPrivateLocal: Bool, group: FeedActivityGroup) {
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: group)
        MacFeedMarkdownSharer.saveAsMarkdown(
            spaceLabel: spaceLabel,
            role: .activity,
            text: cmdOutputText,
            at: group.latestItem?.at,
            isLocal: group.isLocal || spaceIsPrivateLocal,
            store: store
        )
    }
}

/// Isolated single-view bookmark observer subscribed strictly to `store.bookmarksRevision`
/// (never `store.snapshot`). Only pushes updates when the active Space's bookmarked IDs change.
private struct MacSpaceBookmarksSyncView: View {
    let store: DeskStore
    let spaceKey: String
    @Binding var bookmarkedEntryIDs: Set<String>

    var body: some View {
        let ids = store.bookmarkedEntryIDs(for: spaceKey)
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                if bookmarkedEntryIDs != ids {
                    bookmarkedEntryIDs = ids
                }
            }
            .onChange(of: ids) { _, next in
                if bookmarkedEntryIDs != next {
                    bookmarkedEntryIDs = next
                }
            }
    }
}

/// Applies `FeedScrollController.readingRestore` (a scrolled-up reader's place after a width
/// rewrap or rows above changing height, JND-120) through a `ScrollPosition` owned here: SwiftUI's
/// write-backs to the position re-run only this modifier, never `MacFeedView.body`. Applied inside
/// the Feed `ScrollView`'s `.id(spaceKey)`, so a new Space starts from its default bottom anchor.
private struct MacFeedReadingRestoreModifier: ViewModifier {
    let scrollController: FeedScrollController
    @State private var position = ScrollPosition()

    func body(content: Content) -> some View {
        content
            .modifier(MacFeedSlideFollow(scrollController: scrollController))
            .scrollPosition($position)
            .onChange(of: scrollController.readingRestore) { _, restore in
                guard let restore else { return }
                var minY = restore.visibleMinY
                // A position that already holds this point would not scroll again.
                if let point = position.point, point.y == minY {
                    minY += 0.5
                }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    position.scrollTo(y: minY)
                }
            }
    }
}

/// Reports one of the oldest Feed rows' top edge to `FeedScrollController` (`FeedReadingAnchor`),
/// so rows dropped at the 150-row cap or a resized summary card never move a scrolled-up reader.
private struct MacFeedReadingProbe: ViewModifier {
    let rowID: String
    let scrollController: FeedScrollController

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Double.self) { proxy in
                // Whole points: sub-point float drift is not a move.
                Double(proxy.frame(in: .named(FeedReadingAnchor.coordinateSpaceName)).minY.rounded())
            } action: { minY in
                scrollController.recordReadingProbe(rowID: rowID, minY: minY)
            }
            .onDisappear {
                scrollController.removeReadingProbe(rowID: rowID)
            }
    }
}

/// Isolated "Jump to latest" pill observing only `scrollController.shouldShowJumpToLatestPill`
/// so scroll state transitions never invalidate `MacFeedView.body` or `MacFeedEntriesListView`.
private struct MacFeedJumpToLatestPill: View {
    let scrollController: FeedScrollController
    let onJump: () -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        Group {
            if scrollController.shouldShowJumpToLatestPill {
                Button(action: onJump) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("Jump to latest")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(scrollController.hasUnreadBelow ? palette.accent : palette.inkSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6.5)
                    .background(palette.surfaceElevated, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            scrollController.hasUnreadBelow ? palette.accent.opacity(0.55) : palette.hairlineStrong,
                            lineWidth: 1
                        )
                    )
                    .shadow(color: .black.opacity(palette.isDark ? 0.35 : 0.14), radius: 10, y: 4)
                }
                .buttonStyle(MacScalePressButtonStyle())
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: scrollController.shouldShowJumpToLatestPill)
    }
}

struct MacFeedView: View, Equatable {
    let store: DeskStore
    let router: DeskMacRouter
    let isActive: Bool

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isSending: Bool = false
    @State private var scrollController = FeedScrollController()
    @State private var lastObservedSpaceKey: String?
    @State private var sendToSpacePayload: MacSendToSpacePayload?
    @State private var editQueuedPayload: MacEditQueuedPromptPayload?
    @State private var composerFocused: Bool = false
    @State private var composerHeight: CGFloat = 36
    @State private var bookmarkedEntryIDs: Set<String> = []
    @State private var freezeCache = MacFeedFreezeCache()
    @State private var voiceEligibilityWarning: VoiceEligibility?
    @State private var isFileDropTargeted: Bool = false
    @State private var isComposerFileDropTargeted: Bool = false

    private static let bottomAnchorID = "mac-feed-bottom-anchor"
    private static let liveStatusCardID = "mac-feed-live-status-card"

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store
            && lhs.router === rhs.router
            && lhs.isActive == rhs.isActive
    }

    private func resolvedRenderState() -> MacFeedRenderState {
        freezeCache.isActive = isActive
        if isActive { freezeCache.hasBeenShown = true }
        return freezeCache.renderState.content(isShown: isActive, store: store) {
            // Until it is first shown, the Feed builds no rows.
            freezeCache.hasBeenShown ? .from(slice: store.currentFeedSlice) : .empty
        }
    }

    private func resolvedComposerContext(for renderState: MacFeedRenderState) -> MacFeedComposerContext {
        freezeCache.composer.content(isShown: isActive, store: store) {
            guard freezeCache.hasBeenShown else { return .empty }
            return MacFeedComposerContext(
                draft: store.composerDraft(for: renderState.space?.spaceKey),
                isVoiceOpen: store.voice.isOpen,
                voiceTargetSpaceKey: store.voice.targetSpaceKey,
                staleAgySpaceKey: store.voice.staleAgySpaceKey,
                staleAgySpaceLabel: store.voice.staleAgySpaceLabel,
                isRollingOver: store.isRollingOver(space: renderState.space)
            )
        }
    }

    private func resolvedActionBridge() -> MacFeedRowActionBridge {
        if let existing = freezeCache.actionBridge {
            return existing
        }
        let created = MacFeedRowActionBridge(
            store: store,
            router: router,
            // Only the binding: capturing the view would keep `freezeCache` and its Feed copy alive for good.
            onPresentSendToSpace: { [presented = $sendToSpacePayload] payload in
                presented.wrappedValue = payload
            },
            onReferenceCodeTapped: { [store, focused = $composerFocused] code in
                let targetSpaceKey = store.currentFeedSlice?.spaceKey ?? store.selectedSpaceKey
                let current = store.composerDraft(for: targetSpaceKey)
                let updated = FeedComposerDraftInsertion.appendReferenceCode(code, to: current)
                store.setComposerDraft(updated, for: targetSpaceKey)
                focused.wrappedValue = true
            }
        )
        freezeCache.actionBridge = created
        return created
    }

    var body: some View {
        let renderState = resolvedRenderState()
        let composerContext = resolvedComposerContext(for: renderState)
        let bridge = resolvedActionBridge()
        // Stable per-calendar-day reference so SwiftUI skips re-rendering unchanged bubbles on each poll tick.
        let renderNow = Calendar.current.startOfDay(for: Date())
        let liveStatusMode = renderState.liveStatusMode
        let showEmptyPlaceholder = renderState.entries.isEmpty
            && renderState.optimisticSends.isEmpty
            && liveStatusMode == nil
        let resolvedVoiceWarning: VoiceEligibility? = {
            if let explicit = voiceEligibilityWarning {
                return explicit
            }
            if let staleKey = composerContext.staleAgySpaceKey, staleKey == renderState.spaceKey {
                return .staleAgyBinary(spaceLabel: composerContext.staleAgySpaceLabel ?? renderState.label)
            }
            return nil
        }()

        GeometryReader { containerGeo in
            let isCompactWidth = containerGeo.size.width < 480
            let dynamicMaxComposerHeight = CGFloat(
                FeedComposerPolicy.macMaxComposerHeight(
                    containerHeight: Double(containerGeo.size.height),
                    isVoiceOpen: composerContext.isVoiceOpen
                )
            )
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ZStack(alignment: .bottom) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                VStack(alignment: .leading, spacing: 10) {
                                    MacFeedEntriesListView(
                                        spaceKey: renderState.spaceKey,
                                        hasSpace: renderState.space != nil,
                                        spaceLabel: renderState.label,
                                        spaceIsPrivateLocal: renderState.isPrivateLocal,
                                        openDecisionCount: renderState.openDecisionCount,
                                        summary: renderState.summary,
                                        checklist: renderState.checklist,
                                        artifacts: renderState.artifacts,
                                        entries: renderState.entries,
                                        streamingEntryId: FeedStreamingTail.liveEntryID(
                                            in: renderState.entries,
                                            isWorking: renderState.isActivelyWorking
                                        ),
                                        showEmptyPlaceholder: showEmptyPlaceholder,
                                        sliceGeneration: renderState.sliceGeneration,
                                        entriesRevision: renderState.entriesRevision,
                                        metadataRevision: renderState.metadataRevision,
                                        bookmarkedEntryIDs: bookmarkedEntryIDs,
                                        referenceDate: renderNow,
                                        isDark: palette.isDark,
                                        actions: bridge,
                                        scrollController: scrollController
                                    )
                                    .equatable()
                                    // Full width like the 1.4.4 list: an eager VStack sizes to its rows otherwise.
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    if renderState.space != nil {
                                        // Immediate optimistic sent bubbles outside MacFeedEntriesListView
                                        ForEach(renderState.optimisticSends) { pending in
                                            MacFeedOptimisticBubbleView(
                                                send: pending,
                                                spaceIsPrivateLocal: renderState.isPrivateLocal,
                                                referenceDate: renderNow,
                                                isAnimating: isActive
                                            )
                                        }

                                        // Unified live status card outside MacFeedEntriesListView
                                        if let liveStatusMode {
                                            MacFeedLiveStatusCard(mode: liveStatusMode, isAnimating: isActive)
                                                .id(Self.liveStatusCardID)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .modifier(MacFeedSlideColumn(
                                    columnWidth: containerGeo.size.width,
                                    sidePadding: isCompactWidth ? 14 : 24
                                ))
                                .padding(.vertical, 18)

                                if renderState.space != nil {
                                    // Placed outside vertical padding so scrollTo(.bottom) reaches true bottom (0pt gap).
                                    Color.clear
                                        .frame(height: 1)
                                        .id(Self.bottomAnchorID)
                                }
                            }
                            .coordinateSpace(.named(FeedReadingAnchor.coordinateSpaceName))
                        }
                        .modifier(MacFeedReadingRestoreModifier(scrollController: scrollController))
                        .defaultScrollAnchor(.bottom, for: .initialOffset)
                        .id(renderState.spaceKey)
                        .onScrollPhaseChange { oldPhase, newPhase in
                            guard freezeCache.isActive else { return }
                            let effect = scrollController.handleScrollPhaseChange(
                                from: Self.feedScrollPhase(from: oldPhase),
                                to: Self.feedScrollPhase(from: newPhase)
                            )
                            if effect == .repinToBottom {
                                scheduleScrollToBottom(
                                    proxy: proxy,
                                    animated: false,
                                    isExplicitUserAction: false
                                )
                            }
                        }
                        .onScrollGeometryChange(for: FeedScrollMetrics.self) { geo in
                            FeedScrollMetrics(
                                contentHeight: Double(geo.contentSize.height),
                                visibleHeight: Double(geo.visibleRect.height),
                                visibleMinY: Double(geo.visibleRect.minY),
                                visibleMaxY: Double(geo.visibleRect.maxY),
                                contentInsetBottom: Double(geo.contentInsets.bottom),
                                contentWidth: Double(geo.contentSize.width)
                            ).quantized()
                        } action: { oldMetrics, newMetrics in
                            guard freezeCache.isActive else { return }
                            let effect = scrollController.handleScrollMetrics(
                                from: oldMetrics,
                                to: newMetrics
                            )
                            if effect == .repinToBottom {
                                scheduleScrollToBottom(
                                    proxy: proxy,
                                    animated: false,
                                    isExplicitUserAction: false
                                )
                            }
                        }

                        // Isolated floating jump pill so scroll transitions never invalidate MacFeedView.body
                        MacFeedJumpToLatestPill(scrollController: scrollController) {
                            scrollController.jumpToLatest()
                            scheduleScrollToBottom(
                                proxy: proxy,
                                animated: true,
                                isExplicitUserAction: true
                            )
                        }
                    }
                    .onAppear {
                        freezeCache.isActive = isActive
                        scrollController.isFeedActive = isActive
                        lastObservedSpaceKey = renderState.spaceKey
                        if isActive {
                            store.markSpaceFeedViewed(renderState.space)
                        }
                    }
                    .onDisappear {
                        scrollController.cancelPendingScroll()
                    }
                    .onChange(of: isActive) { _, active in
                        freezeCache.isActive = active
                        scrollController.isFeedActive = active
                        if !active {
                            composerFocused = false
                            isFileDropTargeted = false
                            isComposerFileDropTargeted = false
                            scrollController.cancelPendingScroll()
                        } else {
                            store.markSpaceFeedViewed(renderState.space)
                            handleActivationRepin(proxy: proxy)
                        }
                    }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active && freezeCache.isActive {
                            handleActivationRepin(proxy: proxy)
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        if freezeCache.isActive {
                            handleActivationRepin(proxy: proxy)
                        }
                    }
                    .onChange(of: renderState.spaceKey) { _, newKey in
                        guard newKey != lastObservedSpaceKey else { return }
                        voiceEligibilityWarning = nil
                        lastObservedSpaceKey = newKey
                        scrollController.resetForContextChange()
                        if isActive {
                            store.markSpaceFeedViewed(renderState.space)
                        }
                    }
                    .onChange(of: renderState.lastFinishedAt) { _, _ in
                        if isActive {
                            store.markSpaceFeedViewed(renderState.space)
                        }
                    }
                    .onChange(of: renderState.tailSignature) { oldSig, newSig in
                        guard freezeCache.isActive, renderState.spaceKey == lastObservedSpaceKey else { return }
                        let effect = scrollController.handleTailChange(
                            from: oldSig,
                            to: newSig,
                            hasVisibleContent: !renderState.entries.isEmpty
                        )
                        switch effect {
                        case .none:
                            break
                        case .scrollToBottom(let isExplicitUserAction):
                            scheduleScrollToBottom(
                                proxy: proxy,
                                animated: isExplicitUserAction,
                                isExplicitUserAction: isExplicitUserAction
                            )
                        case .repinToBottomWithoutAnimation:
                            scheduleScrollToBottom(
                                proxy: proxy,
                                animated: false,
                                isExplicitUserAction: false
                            )
                        }
                    }
                }

                // Queued prompt chips above composer when prompts are queued
                if let space = renderState.space, !renderState.queuedPrompts.isEmpty {
                    MacQueuedPromptsStripView(
                        space: space,
                        prompts: renderState.queuedPrompts,
                        onEdit: { item in
                            editQueuedPayload = MacEditQueuedPromptPayload(space: space, item: item)
                        },
                        onCancel: { item in
                            Task { _ = await store.deleteQueuedPrompt(space: space, item: item) }
                        }
                    )
                }

                // Unified Minimalist Composer: auto-growing AppKit text view + Queue/Steer or Send/Voice.
                // Remains active and unobstructed during Live Voice for seamless Cmd+V paste and Cmd+Return send.
                if let warning = resolvedVoiceWarning {
                    MacVoiceEligibilityWarningCard(
                        eligibility: warning,
                        fallback: VoiceEligibilityResolver.bestFallbackSpace(
                            from: store.snapshot.spaces,
                            focusedSpaceKey: store.selectedSpaceKey,
                            excluding: renderState.spaceKey
                        ),
                        canRollOver: renderState.space?.canRollOver == true,
                        isRollingOver: composerContext.isRollingOver,
                        onRollOver: renderState.space.map { targetSpace in
                            {
                                Task {
                                    let ok = await store.triggerRollover(space: targetSpace)
                                    if ok {
                                        if store.selectedSpaceKey == targetSpace.spaceKey {
                                            voiceEligibilityWarning = nil
                                        }
                                        if store.voice.staleAgySpaceKey == targetSpace.spaceKey {
                                            store.voice.dismissStaleAgyPrompt()
                                        }
                                    }
                                }
                            }
                        },
                        onSwitch: { space in
                            voiceEligibilityWarning = nil
                            if store.voice.staleAgySpaceKey == renderState.spaceKey {
                                store.voice.dismissStaleAgyPrompt()
                            }
                            router.selectSpace(space, store: store)
                        },
                        onDismiss: {
                            voiceEligibilityWarning = nil
                            if store.voice.staleAgySpaceKey == renderState.spaceKey {
                                store.voice.dismissStaleAgyPrompt()
                            }
                        }
                    )
                }
                unifiedComposerBar(
                    renderState: renderState,
                    draftText: composerContext.draft,
                    isVoiceOpen: composerContext.isVoiceOpen,
                    voiceTargetSpaceKey: composerContext.voiceTargetSpaceKey,
                    maxHeight: dynamicMaxComposerHeight,
                    isCompactWidth: isCompactWidth
                )
                .disabled(!isActive)
            }
            .onChange(of: renderState.space?.voiceEligibility) { oldEligibility, nextEligibility in
                if oldEligibility?.isSupported == false && nextEligibility?.isSupported == true {
                    voiceEligibilityWarning = nil
                    if store.voice.staleAgySpaceKey == renderState.spaceKey {
                        store.voice.dismissStaleAgyPrompt()
                    }
                }
            }
            .overlay {
                if (isFileDropTargeted || isComposerFileDropTargeted) && isActive {
                    fileDropOverlay(spaceLabel: renderState.label)
                }
            }
            .animation(.easeOut(duration: 0.14), value: isFileDropTargeted || isComposerFileDropTargeted)
            .onDrop(of: [.fileURL], isTargeted: $isFileDropTargeted) { providers in
                handleDroppedFileProviders(providers, spaceKey: renderState.space?.spaceKey)
            }
        }
        .background {
            if isActive {
                MacSpaceBookmarksSyncView(
                    store: store,
                    spaceKey: renderState.spaceKey,
                    bookmarkedEntryIDs: $bookmarkedEntryIDs
                )
            }
        }
        .sheet(item: $sendToSpacePayload) { payload in
            MacSendToSpaceSheet(store: store, payload: payload)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .sheet(item: $editQueuedPayload) { payload in
            MacEditQueuedPromptSheet(store: store, payload: payload)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    private func fileDropOverlay(spaceLabel: String) -> some View {
        let trimmed = spaceLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetLabel = trimmed.isEmpty ? "Space" : trimmed
        return ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(palette.canvas.opacity(palette.isDark ? 0.55 : 0.65))

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    palette.accent,
                    style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                )
                .padding(14)

            VStack(spacing: 8) {
                Image(systemName: "doc.badge.plus")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("Drop to add file path to \(targetLabel)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text("Inserts the file path into your message")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkSecondary)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .background(palette.surfaceElevated.opacity(0.94), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.hairlineStrong, lineWidth: 1)
            )
            .shadow(color: .black.opacity(palette.isDark ? 0.35 : 0.14), radius: 14, y: 6)
        }
        .allowsHitTesting(false)
    }

    private func handleDroppedFileProviders(_ providers: [NSItemProvider], spaceKey: String?) -> Bool {
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard isActive, !fileProviders.isEmpty else { return false }

        @MainActor
        final class MainActorDropSink {
            private let handler: ([URL]) -> Void
            init(handler: @escaping ([URL]) -> Void) { self.handler = handler }
            func deliver(_ urls: [URL]) { handler(urls) }
        }

        final class DropCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var results: [URL?]
            private var remaining: Int
            private let sink: MainActorDropSink

            init(count: Int, sink: MainActorDropSink) {
                self.results = Array(repeating: nil, count: count)
                self.remaining = count
                self.sink = sink
            }

            func set(_ url: URL?, at index: Int) {
                let finished: [URL]?
                lock.lock()
                results[index] = url
                remaining -= 1
                finished = remaining == 0 ? results.compactMap { $0 } : nil
                lock.unlock()
                if let finished {
                    let targetSink = sink
                    Task { @MainActor in
                        targetSink.deliver(finished)
                    }
                }
            }
        }

        let sink = MainActorDropSink { [store, freezeCache, focused = $composerFocused] urls in
            guard freezeCache.isActive, !urls.isEmpty else { return }
            let targetSpaceKey = spaceKey ?? store.currentFeedSlice?.spaceKey ?? store.selectedSpaceKey
            let current = store.composerDraft(for: targetSpaceKey)
            let updated = FeedComposerDraftInsertion.appendFilePaths(urls, to: current)
            store.setComposerDraft(updated, for: targetSpaceKey)
            focused.wrappedValue = true
        }
        let collector = DropCollector(count: fileProviders.count, sink: sink)

        for (index, provider) in fileProviders.enumerated() {
            Self.loadDroppedFileURL(from: provider) { url in
                collector.set(url, at: index)
            }
        }
        return true
    }

    /// Runs `NSItemProvider.loadItem` outside `@MainActor` isolation so background-thread
    /// completion callbacks never hit Swift 6 main-actor executor assertions.
    private nonisolated static func loadDroppedFileURL(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (URL?) -> Void
    ) {
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let directURL = item as? URL {
                url = directURL
            } else if let nsURL = item as? NSURL {
                url = nsURL as URL
            } else if let string = item as? String {
                url = URL(string: string)
            } else {
                url = nil
            }
            completion(url?.isFileURL == true ? url : nil)
        }
    }

    private static func feedScrollPhase(from phase: ScrollPhase) -> FeedScrollPhase {
        switch phase {
        case .idle: return .idle
        case .tracking: return .tracking
        case .interacting: return .interacting
        case .decelerating: return .decelerating
        case .animating: return .animating
        }
    }

    private func handleActivationRepin(proxy: ScrollViewProxy) {
        let effect = scrollController.handleBecameActive()
        if effect == .repinToBottomWithoutAnimation {
            scheduleScrollToBottom(proxy: proxy, animated: false, isExplicitUserAction: false)
        }
    }

    private func scheduleScrollToBottom(
        proxy: ScrollViewProxy,
        animated: Bool,
        isExplicitUserAction: Bool
    ) {
        let cache = freezeCache
        scrollController.scheduleScrollToBottom(
            animated: animated,
            isExplicitUserAction: isExplicitUserAction,
            reduceMotion: reduceMotion,
            isActive: { cache.isActive },
            performScroll: { shouldAnimate in
                if shouldAnimate {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                    }
                } else {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                    }
                }
            }
        )
    }

    private func unifiedComposerBar(
        renderState: MacFeedRenderState,
        draftText: String,
        isVoiceOpen: Bool,
        voiceTargetSpaceKey: String?,
        maxHeight: CGFloat,
        isCompactWidth: Bool
    ) -> some View {
        let isPrivate = renderState.isPrivateLocal
        let isBusyTarget = renderState.isBusyTarget
        let spaceKeyForDraft = renderState.space?.spaceKey
        let hasDraftText = !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let draftBinding: Binding<String> = isActive
            ? Binding(
                get: { store.composerDraft(for: spaceKeyForDraft) },
                set: { store.setComposerDraft($0, for: spaceKeyForDraft) }
            )
            : .constant(draftText)
        let action = FeedComposerPolicy.primaryAction(
            draftText: draftText,
            isSending: isSending,
            isBusyTarget: isBusyTarget,
            isVoiceOpen: isVoiceOpen,
            isTargetPrivateLocal: isPrivate,
            voiceEligibility: renderState.space?.voiceEligibility
        )
        let placeholder = FeedComposerPolicy.placeholder(
            spaceLabel: renderState.space != nil ? renderState.label : nil,
            isBusyTarget: isBusyTarget,
            isVoiceOpen: isVoiceOpen,
            voiceTargetSpaceKey: voiceTargetSpaceKey,
            viewedSpaceKey: spaceKeyForDraft,
            compact: isCompactWidth,
            showDesktopHints: true
        )
        let draftEmpty = draftText.isEmpty
        let textNSColor = palette.isDark
            ? NSColor(red: 0.961, green: 0.953, blue: 0.933, alpha: 1.0)
            : NSColor(red: 0.110, green: 0.106, blue: 0.098, alpha: 1.0)

        return VStack(spacing: 0) {
            Rectangle().fill(palette.hairline).frame(height: 1)

            HStack(alignment: .bottom, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    MacComposerTextView(
                        text: draftBinding,
                        measuredHeight: $composerHeight,
                        isFocused: $composerFocused,
                        isEnabled: isActive,
                        isDark: palette.isDark,
                        textColor: textNSColor,
                        minHeight: 36,
                        maxHeight: maxHeight,
                        onSubmit: {
                            guard isActive, hasDraftText, !isSending else { return }
                            switch FeedComposerPolicy.submitRoute(isBusyTarget: isBusyTarget, steerRequested: false) {
                            case .sendPrompt:
                                Task { await sendDraft(space: renderState.space) }
                            case .queuePrompt:
                                Task { await submitBusyDraft(space: renderState.space, mode: .queue) }
                            case .steerPrompt:
                                Task { await submitBusyDraft(space: renderState.space, mode: .steer) }
                            }
                        },
                        onSteer: {
                            guard isActive, hasDraftText, !isSending else { return }
                            switch FeedComposerPolicy.submitRoute(isBusyTarget: isBusyTarget, steerRequested: true) {
                            case .sendPrompt:
                                Task { await sendDraft(space: renderState.space) }
                            case .queuePrompt:
                                Task { await submitBusyDraft(space: renderState.space, mode: .queue) }
                            case .steerPrompt:
                                Task { await submitBusyDraft(space: renderState.space, mode: .steer) }
                            }
                        },
                        onFileDropTargetedChanged: { targeted in
                            isComposerFileDropTargeted = targeted
                        },
                        onFileURLsDropped: { urls in
                            guard isActive, !urls.isEmpty else { return }
                            let targetSpaceKey = spaceKeyForDraft ?? store.currentFeedSlice?.spaceKey ?? store.selectedSpaceKey
                            let current = store.composerDraft(for: targetSpaceKey)
                            let updated = FeedComposerDraftInsertion.appendFilePaths(urls, to: current)
                            store.setComposerDraft(updated, for: targetSpaceKey)
                            composerFocused = true
                        }
                    )
                    .frame(height: max(36, min(maxHeight, composerHeight)))

                    if draftEmpty {
                        Text(placeholder)
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.inkTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.leading, 13)
                            .padding(.top, 9)
                            .allowsHitTesting(false)
                    }
                }
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            composerFocused
                                ? (isBusyTarget ? palette.accent.opacity(0.6) : palette.hairlineStrong)
                                : (isBusyTarget ? palette.accent.opacity(0.32) : palette.hairline),
                            lineWidth: 1
                        )
                )

                // Contextual action (driven by FeedComposerPolicy):
                // - Working/Blocked + draft -> Queue/Steer split button
                // - Idle + draft -> Send (arrow.up) without interrupting Live Voice
                // - Empty + Live Voice open -> disabled Send icon (zero accidental hang-ups; hang up lives in MacActiveVoiceBar)
                // - Empty + Live Voice idle -> Start Live Voice (mic) or disabled mic-slash on `local: true` Spaces
                if action == .queueOrSteer || (action == .sending && isBusyTarget) {
                    HStack(spacing: 2) {
                        Button {
                            Task { await submitBusyDraft(space: renderState.space, mode: .queue) }
                        } label: {
                            HStack(spacing: 5) {
                                if action == .sending {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "text.badge.plus")
                                        .font(.system(size: 12, weight: .bold))
                                    Text("Queue")
                                        .font(.system(size: 12, weight: .bold))
                                }
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 11)
                            .frame(height: 34)
                            .background(palette.accent, in: UnevenRoundedRectangle(
                                topLeadingRadius: 17,
                                bottomLeadingRadius: 17,
                                bottomTrailingRadius: 4,
                                topTrailingRadius: 4,
                                style: .continuous
                            ))
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .disabled(action.isDisabled)
                        .help("Queue for after current turn (↩)")

                        Menu {
                            Button {
                                Task { await submitBusyDraft(space: renderState.space, mode: .queue) }
                            } label: {
                                Label("Queue for after turn (↩)", systemImage: "text.badge.plus")
                            }
                            Button {
                                Task { await submitBusyDraft(space: renderState.space, mode: .steer) }
                            } label: {
                                Label("Steer now (⌘⇧↩)", systemImage: "bolt.fill")
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 24, height: 34)
                                .background(palette.accent.opacity(0.88), in: UnevenRoundedRectangle(
                                    topLeadingRadius: 4,
                                    bottomLeadingRadius: 4,
                                    bottomTrailingRadius: 17,
                                    topTrailingRadius: 17,
                                    style: .continuous
                                ))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .disabled(action.isDisabled)
                        .help("Queue or Steer options")
                    }
                } else if action == .send || action == .sending {
                    Button {
                        Task { await sendDraft(space: renderState.space) }
                    } label: {
                        Group {
                            if action == .sending {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.black)
                            }
                        }
                        .frame(width: 34, height: 34)
                        .background(palette.accent, in: Circle())
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                    .disabled(action.isDisabled)
                    .help("Send prompt (↩ or ⌘↩)")
                } else if action == .sendDisabledWhileVoiceActive {
                    Button {} label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(palette.inkTertiary)
                            .frame(width: 34, height: 34)
                            .background(palette.surfaceMuted, in: Circle())
                            .overlay(Circle().strokeBorder(palette.hairlineStrong, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(true)
                    .help("Type or paste a prompt to send (↩ or ⌘↩) — Live Voice stays active")
                } else {
                    let isStaleEligibility = renderState.space?.voiceEligibility.isStaleAgyBinary == true
                    Button {
                        if action == .voiceBlockedUnsupported {
                            voiceEligibilityWarning = renderState.space?.voiceEligibility
                        } else if action == .startVoice, !isPrivate, !store.voice.isOpen {
                            Task { await store.voice.start(space: renderState.space) }
                        }
                    } label: {
                        Image(systemName: action == .voiceBlockedLocal || action == .voiceBlockedUnsupported ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(action == .voiceBlockedLocal || action == .voiceBlockedUnsupported ? palette.inkTertiary : .white)
                            .frame(width: 34, height: 34)
                            .background(
                                action == .voiceBlockedLocal || action == .voiceBlockedUnsupported ? palette.surfaceMuted : palette.voiceActive,
                                in: Circle()
                            )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                    .disabled(action.isDisabled)
                    .help(
                        action == .voiceBlockedLocal
                            ? "Live Voice is disabled on private local Spaces"
                            : action == .voiceBlockedUnsupported
                                ? (isStaleEligibility
                                    ? "Refresh Space after Gemini update to use Live Voice"
                                    : "Live Voice requires a Gemini session")
                            : "Start Live Voice (⌘⇧V)"
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, isCompactWidth ? 12 : 24)
            .padding(.vertical, 10)
            .background(palette.surface)
        }
    }

    private func submitBusyDraft(space targetSpace: Space?, mode: QueuedPromptMode) async {
        guard isActive, !isSending else { return }
        guard let targetSpace else { return }
        guard let draft = store.takeComposerDraftForSend(spaceKey: targetSpace.spaceKey) else { return }

        isSending = true
        defer { isSending = false }
        let ok = await store.queueOrSteerPrompt(text: draft.text, mode: mode)
        if !ok {
            store.restoreFailedComposerDraft(draft)
        }
    }

    private func sendDraft(space targetSpace: Space?) async {
        guard isActive, !isSending else { return }
        guard let targetSpace else { return }
        guard let draft = store.takeComposerDraftForSend(spaceKey: targetSpace.spaceKey) else { return }

        // Draft already cleared optimistically as the bubble enters the feed; restore cleanly on failure.
        scrollController.userSubmittedPrompt()

        isSending = true
        defer { isSending = false }
        let ok = await store.sendPrompt(text: draft.text)
        if !ok {
            scrollController.clearPendingScrollIfUnused()
            store.restoreFailedComposerDraft(draft)
        }
    }
}

/// Equatable container for the scrollable Feed entries, keyed by O(1) `SpaceFeedSlice.entriesRevision`.
/// Excludes `optimisticSends`, `liveStatusMode`, and `isActive` so tab switches and live status flips
/// never walk all 150 rows; rows render eagerly in a plain `VStack` (see `body`).
private struct MacFeedEntriesListView: View, Equatable {
    let spaceKey: String
    let hasSpace: Bool
    let spaceLabel: String
    let spaceIsPrivateLocal: Bool
    let openDecisionCount: Int
    let summary: String
    let checklist: [ChecklistItem]
    let artifacts: [ArtifactPreview]
    let entries: [FeedDisplayEntry]
    /// The assistant reply being streamed right now (`FeedStreamingTail`), if any.
    let streamingEntryId: String?
    let showEmptyPlaceholder: Bool
    /// Tells apart two slices of one Space, whose revisions both start at zero.
    let sliceGeneration: UInt64
    let entriesRevision: UInt64
    let metadataRevision: UInt64
    let bookmarkedEntryIDs: Set<String>
    let referenceDate: Date
    let isDark: Bool
    let actions: MacFeedRowActionBridge
    /// Receives the oldest rows' positions (`MacFeedReadingProbe`). Same instance for the view's
    /// life, so it is not part of `==`.
    let scrollController: FeedScrollController

    @Environment(\.deskPalette) private var palette

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.spaceKey == rhs.spaceKey
            && lhs.hasSpace == rhs.hasSpace
            && lhs.spaceLabel == rhs.spaceLabel
            && lhs.spaceIsPrivateLocal == rhs.spaceIsPrivateLocal
            && lhs.openDecisionCount == rhs.openDecisionCount
            && lhs.showEmptyPlaceholder == rhs.showEmptyPlaceholder
            && lhs.streamingEntryId == rhs.streamingEntryId
            && lhs.sliceGeneration == rhs.sliceGeneration
            && lhs.entriesRevision == rhs.entriesRevision
            && lhs.metadataRevision == rhs.metadataRevision
            && lhs.bookmarkedEntryIDs == rhs.bookmarkedEntryIDs
            && lhs.referenceDate == rhs.referenceDate
            && lhs.isDark == rhs.isDark
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacFeedEntriesListView")
        let _ = DeskSignpost.event(DeskSignpost.feedBody)
        // Bounded feed (<= 150 items from desk-server): a plain VStack gives exact intrinsic row
        // heights. A lazy stack places rows from estimated heights; when the live status card is
        // inserted and `scrollTo(bottomAnchorID)` jumps while content height changes, it can leave
        // the viewport with no realized rows, and this `.equatable()` list is not rebuilt until the
        // next row arrives, so the Feed shows only the "AGENT WORKING" card. Unchanged rows still
        // skip work via per-row `.equatable()`. Guarded by `MacFeedRowStackGuardTests`.
        VStack(alignment: .leading, spacing: 10) {
            if hasSpace {
                // Open decisions banner for this Space (blocked-pane prompts are pinned above the feed)
                if openDecisionCount > 0 {
                    Button {
                        actions.openDecisions()
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: "bell.badge.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.accent)
                            Text("\(openDecisionCount) open decision\(openDecisionCount == 1 ? "" : "s") waiting in \(spaceLabel)")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                            Spacer()
                            Text("Open Agenda")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.accent)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.inkSecondary)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 10)
                        .background(palette.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(palette.accent.opacity(0.32), lineWidth: 1)
                        )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                }

                // Quiet collapsible summary + live checklist
                if !summary.isEmpty || !checklist.isEmpty {
                    MacSpaceSummaryCard(
                        summary: summary,
                        checklist: checklist,
                        isDark: isDark
                    )
                    .equatable()
                }

                // Subtle clickable artifact strip
                if !artifacts.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(artifacts.prefix(8)) { art in
                                Button {
                                    actions.openArtifact(art)
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: iconForArtifact(art.kind))
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(palette.accent)
                                        Text(art.title)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(palette.inkPrimary)
                                            .lineLimit(1)
                                        if art.local {
                                            Image(systemName: "lock.fill")
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(palette.inkTertiary)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(palette.hairline, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(MacScalePressButtonStyle())
                            }
                        }
                    }
                }

                // Conversation stream (consecutive `.activity` runs consolidated into quiet rows)
                if showEmptyPlaceholder {
                    VStack(spacing: 8) {
                        Image(systemName: "text.bubble")
                            .font(.system(size: 24))
                            .foregroundStyle(palette.inkTertiary)
                        Text("No recent messages in \(spaceLabel)")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                        Text(spaceIsPrivateLocal
                             ? "Send a prompt below (↩) or switch to Terminal."
                             : "Send a prompt below (↩), switch to Terminal, or click the mic to start Live Voice.")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.inkTertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                } else {
                    // The oldest rows report their position so a scrolled-up reader keeps their
                    // place when rows above change (JND-120). A row that becomes one of them is
                    // rebuilt once, at the top of the history.
                    ForEach(entries.prefix(FeedReadingAnchor.probeRowCount)) { entry in
                        row(for: entry)
                            .modifier(MacFeedReadingProbe(rowID: entry.id, scrollController: scrollController))
                    }
                    ForEach(entries.dropFirst(FeedReadingAnchor.probeRowCount)) { entry in
                        row(for: entry)
                    }
                }
            } else {
                ProgressView("Loading Spaces...")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 96)
            }
        }
    }

    @ViewBuilder
    private func row(for entry: FeedDisplayEntry) -> some View {
        switch entry {
        case .message(let item):
            MacFeedBubbleRow(
                spaceKey: spaceKey,
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                entryId: entry.id,
                item: item,
                isStreaming: entry.id == streamingEntryId,
                isBookmarked: bookmarkedEntryIDs.contains(entry.id),
                referenceDate: referenceDate,
                isDark: isDark,
                actions: actions
            )
            .equatable()
        case .activityGroup(let group):
            let stepBookmarks: Set<String> = bookmarkedEntryIDs.isEmpty
                ? []
                : Set(group.items.lazy.map { "step:\($0.id)" }.filter { bookmarkedEntryIDs.contains($0) })
            MacFeedActivityGroupRow(
                spaceKey: spaceKey,
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                group: group,
                isBookmarked: bookmarkedEntryIDs.contains(group.id),
                bookmarkedStepIDs: stepBookmarks,
                referenceDate: referenceDate,
                isDark: isDark,
                actions: actions
            )
            .equatable()
        case .turnReceipt(let item, let receipt):
            MacTurnReceiptRow(item: item, receipt: receipt, isDark: isDark)
                .equatable()
        }
    }

    private func iconForArtifact(_ kind: ArtifactKind) -> String {
        switch kind {
        case .markdown: return "doc.text"
        case .image: return "photo"
        case .html: return "globe"
        }
    }
}

/// Equatable wrapper around `MacFeedBubbleView` + lazy `.contextMenu` so unchanged rows skip
/// SwiftUI body evaluation and `AccessibilityContextMenuModifier` rebuilds.
private struct MacFeedBubbleRow: View, Equatable {
    let spaceKey: String
    let spaceLabel: String
    let spaceIsPrivateLocal: Bool
    let entryId: String
    let item: FeedItem
    let isStreaming: Bool
    let isBookmarked: Bool
    let referenceDate: Date
    let isDark: Bool
    let actions: MacFeedRowActionBridge

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.spaceKey == rhs.spaceKey
            && lhs.spaceLabel == rhs.spaceLabel
            && lhs.spaceIsPrivateLocal == rhs.spaceIsPrivateLocal
            && lhs.entryId == rhs.entryId
            && lhs.isStreaming == rhs.isStreaming
            && lhs.item == rhs.item
            && lhs.isBookmarked == rhs.isBookmarked
            && lhs.referenceDate == rhs.referenceDate
            && lhs.isDark == rhs.isDark
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacFeedBubbleRow")
        MacFeedBubbleView(
            item: item,
            spaceIsPrivateLocal: spaceIsPrivateLocal,
            isStreaming: isStreaming,
            isBookmarked: isBookmarked,
            referenceDate: referenceDate,
            onReferenceCodeTapped: actions.handleReferenceCodeTap
        )
        .contextMenu {
            MacFeedItemContextMenuContent(
                spaceKey: spaceKey,
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                entryId: entryId,
                item: item,
                isBookmarked: isBookmarked,
                actions: actions
            )
        }
    }
}

/// Equatable wrapper around `MacTurnReceiptCardView`.
private struct MacTurnReceiptRow: View, Equatable {
    let item: FeedItem
    let receipt: TurnReceipt
    let isDark: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item
            && lhs.receipt == rhs.receipt
            && lhs.isDark == rhs.isDark
    }

    var body: some View {
        MacTurnReceiptCardView(item: item, receipt: receipt)
    }
}

/// Right-click context menu for a single feed item. Computes `FeedBlockActionFormatter` outputs
/// strictly inside button action closures when clicked — never eagerly during view body passes.
private struct MacFeedItemContextMenuContent: View {
    let spaceKey: String
    let spaceLabel: String
    let spaceIsPrivateLocal: Bool
    let entryId: String
    let item: FeedItem
    let isBookmarked: Bool
    let actions: MacFeedRowActionBridge

    var body: some View {
        Button {
            actions.copyOutput(item: item, spaceIsPrivateLocal: spaceIsPrivateLocal)
        } label: {
            Label("Copy output", systemImage: "doc.on.doc")
        }

        Button {
            actions.copyCommandAndOutput(item: item, spaceIsPrivateLocal: spaceIsPrivateLocal)
        } label: {
            Label("Copy command & output", systemImage: "terminal")
        }

        Button {
            actions.toggleBookmark(
                spaceKey: spaceKey,
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                item: item,
                entryId: entryId
            )
        } label: {
            Label(isBookmarked ? "Remove bookmark" : "Bookmark", systemImage: isBookmarked ? "bookmark.slash" : "bookmark")
        }

        Divider()

        Button {
            actions.sendToSpace(
                spaceKey: spaceKey,
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                item: item
            )
        } label: {
            Label("Send to Space...", systemImage: "paperplane")
        }

        Button {
            actions.shareMarkdown(
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                item: item
            )
        } label: {
            Label("Share as Markdown", systemImage: "square.and.arrow.up")
        }

        Button {
            actions.saveMarkdown(
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                item: item
            )
        } label: {
            Label("Save as Markdown...", systemImage: "arrow.down.doc")
        }
    }
}

/// Right-click context menu for a consolidated `.activity` group. Computes formatter text lazily on click.
private struct MacActivityGroupContextMenuContent: View {
    let spaceKey: String
    let spaceLabel: String
    let spaceIsPrivateLocal: Bool
    let group: FeedActivityGroup
    let isBookmarked: Bool
    let actions: MacFeedRowActionBridge

    var body: some View {
        Button {
            actions.copyOutput(group: group, spaceIsPrivateLocal: spaceIsPrivateLocal)
        } label: {
            Label("Copy output", systemImage: "doc.on.doc")
        }

        Button {
            actions.copyCommandAndOutput(group: group, spaceIsPrivateLocal: spaceIsPrivateLocal)
        } label: {
            Label("Copy command & output", systemImage: "terminal")
        }

        Button {
            actions.toggleBookmark(
                spaceKey: spaceKey,
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                group: group
            )
        } label: {
            Label(isBookmarked ? "Remove bookmark" : "Bookmark", systemImage: isBookmarked ? "bookmark.slash" : "bookmark")
        }

        Divider()

        Button {
            actions.sendToSpace(
                spaceKey: spaceKey,
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                group: group
            )
        } label: {
            Label("Send to Space...", systemImage: "paperplane")
        }

        Button {
            actions.shareMarkdown(
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                group: group
            )
        } label: {
            Label("Share as Markdown", systemImage: "square.and.arrow.up")
        }

        Button {
            actions.saveMarkdown(
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                group: group
            )
        } label: {
            Label("Save as Markdown...", systemImage: "arrow.down.doc")
        }
    }
}

private struct MacSpaceSummaryCard: View, Equatable {
    let summary: String
    let checklist: [ChecklistItem]
    let isDark: Bool
    @Environment(\.deskPalette) private var palette
    @State private var expanded = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.summary == rhs.summary
            && lhs.checklist == rhs.checklist
            && lhs.isDark == rhs.isDark
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(summary.isEmpty ? "Live Checklist" : summary)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(expanded ? nil : 2)
                Spacer(minLength: 4)
                if !checklist.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(checklist.filter { $0.status == .done }.count)/\(checklist.count)")
                                .font(.system(size: 11, design: .monospaced).monospacedDigit())
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(palette.inkTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if expanded && !checklist.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(checklist) { item in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: icon(for: item.status))
                                .font(.system(size: 11.5))
                                .foregroundStyle(color(for: item.status))
                                .padding(.top, 2)
                            Text(item.text)
                                .font(.system(size: 12))
                                .foregroundStyle(item.status == .done ? palette.inkTertiary : palette.inkSecondary)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private func icon(for status: ChecklistStatus) -> String {
        switch status {
        case .done: return "checkmark.circle.fill"
        case .inProgress: return "circle.dotted.circle"
        case .blocked: return "exclamationmark.octagon.fill"
        case .pending: return "circle"
        }
    }

    private func color(for status: ChecklistStatus) -> Color {
        switch status {
        case .done: return palette.working
        case .inProgress: return palette.accent
        case .blocked: return palette.blocked
        case .pending: return palette.inkTertiary
        }
    }
}

struct MacPermissionAlertCard: View {
    let prompt: PermissionPrompt
    var showSpaceBadge: Bool = false
    var showAgentOptionButtons: Bool = true
    var replyFocusToken: UInt64 = 0
    var onSelectSpace: (() -> Void)? = nil
    let onRespond: (String) async -> Bool
    var onSelectOption: ((PromptOption) async -> Bool)? = nil
    let onOpenTerminal: () -> Void

    @Environment(\.deskPalette) private var palette
    @State private var customReply = ""
    @State private var showOtherInput = false
    @State private var isResponding = false
    @FocusState private var customReplyFocused: Bool

    private var usesStructuredOptions: Bool {
        showAgentOptionButtons && !prompt.resolvedOptions.isEmpty && onSelectOption != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if showSpaceBadge {
                    if let onSelectSpace {
                        Button(action: onSelectSpace) {
                            spaceBadgePill
                        }
                        .buttonStyle(.plain)
                    } else {
                        spaceBadgePill
                    }
                }
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(palette.blocked)
                Text(prompt.kind == .approval ? "Approval Waiting • \(prompt.paneId)" : "Input Waiting • \(prompt.paneId)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(palette.blocked)
                if prompt.local {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.inkTertiary)
                }
                Spacer()
                Text(prompt.agent.rawValue.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }

            Text(prompt.promptText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .textSelection(.enabled)
                .lineLimit(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(palette.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )

            if usesStructuredOptions {
                VStack(spacing: 7) {
                    ForEach(prompt.resolvedOptions) { option in
                        Button {
                            submitOption(option)
                        } label: {
                            HStack(alignment: .center, spacing: 10) {
                                Text(option.key)
                                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(option.selected == true ? .black : palette.accent)
                                    .frame(minWidth: 24, minHeight: 24)
                                    .background(
                                        option.selected == true ? palette.accent : palette.accent.opacity(0.16),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(palette.inkPrimary)
                                        .multilineTextAlignment(.leading)
                                    if let desc = option.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                                        Text(desc)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(palette.inkSecondary)
                                            .multilineTextAlignment(.leading)
                                    }
                                }

                                Spacer(minLength: 4)

                                if isResponding {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(palette.inkTertiary)
                                }
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(
                                        option.selected == true ? palette.accent.opacity(0.6) : palette.hairlineStrong,
                                        lineWidth: 1
                                    )
                            )
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .disabled(isResponding)
                    }

                    HStack(spacing: 8) {
                        if prompt.supportsOtherReply {
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    showOtherInput.toggle()
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "keyboard")
                                        .font(.system(size: 11))
                                    Text("Other")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(palette.inkPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(showOtherInput ? palette.accent.opacity(0.55) : palette.hairlineStrong, lineWidth: 1)
                                )
                            }
                            .buttonStyle(MacScalePressButtonStyle())
                            .disabled(isResponding)
                        }

                        Spacer(minLength: 4)

                        Button {
                            onOpenTerminal()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "terminal")
                                    .font(.system(size: 11))
                                Text("Open Terminal")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(palette.inkSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                    }
                }
                .opacity(isResponding ? 0.55 : 1.0)
            } else {
                HStack(spacing: 8) {
                    if prompt.kind == .approval {
                        Button {
                            submit("allow_once")
                        } label: {
                            Text(isResponding ? "Sending..." : "Allow Once")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(palette.working, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .disabled(isResponding)

                        Button {
                            submit("allow_always")
                        } label: {
                            Text("Always")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                                )
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .disabled(isResponding)

                        Button {
                            submit("deny")
                        } label: {
                            Text("Deny")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.blocked)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(palette.blocked.opacity(0.35), lineWidth: 1)
                                )
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .disabled(isResponding)
                    }

                    Spacer(minLength: 4)

                    Button {
                        onOpenTerminal()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "terminal")
                                .font(.system(size: 11))
                            Text("Open Terminal")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                }
                .opacity(isResponding ? 0.55 : 1.0)
            }

            if !usesStructuredOptions || showOtherInput {
                HStack(spacing: 8) {
                    TextField(usesStructuredOptions ? "Type custom reply..." : "Custom reply or choice (1, 2, 3)...", text: $customReply)
                        .textFieldStyle(.plain)
                        .focused($customReplyFocused)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(customReplyFocused ? palette.accent.opacity(0.6) : palette.hairline, lineWidth: 1)
                        )
                        .disabled(isResponding)
                        .onSubmit { submitCustom() }

                    Button("Send") {
                        submitCustom()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.inkTertiary : .black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.surfaceMuted : palette.accent,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                    )
                    .buttonStyle(MacScalePressButtonStyle())
                    .disabled(isResponding || customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .opacity(isResponding ? 0.55 : 1.0)
            }
        }
        .padding(13)
        .background(palette.blocked.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.blocked.opacity(0.36), lineWidth: 1)
        )
        .onChange(of: replyFocusToken) { _, _ in
            showOtherInput = true
            customReplyFocused = true
        }
    }

    private var spaceBadgePill: some View {
        Text(prompt.spaceLabel)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(palette.blocked, in: Capsule())
    }

    private func submitCustom() {
        guard !isResponding else { return }
        let text = customReply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        submit(text, clearDraftOnSuccess: true)
    }

    private func submit(_ text: String, clearDraftOnSuccess: Bool = false) {
        guard !isResponding else { return }
        isResponding = true
        Task {
            let ok = await onRespond(text)
            if ok && clearDraftOnSuccess {
                customReply = ""
                showOtherInput = false
            }
            isResponding = false
        }
    }

    private func submitOption(_ option: PromptOption) {
        guard !isResponding, let onSelectOption else { return }
        isResponding = true
        Task {
            _ = await onSelectOption(option)
            isResponding = false
        }
    }
}

private enum MacFeedLiveStatusMode: Equatable, Sendable {
    case sending(spaceLabel: String)
    case waitingForReply(spaceLabel: String)
    case working(phaseText: String)
}

/// Immediate right-aligned user bubble shown on Send before `desk-v2`'s transcript poll adds the real item.
private struct MacFeedOptimisticBubbleView: View {
    let send: OptimisticFeedSend
    let spaceIsPrivateLocal: Bool
    var referenceDate: Date = Date()
    var isAnimating: Bool = true
    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility
    @State private var appeared = false

    /// JND-120: the Sending pulse is a Core Animation decoration and runs only while the Feed is active,
    /// the window can be seen, Reduce Motion and Low Power Mode are off.
    private var shouldPulse: Bool {
        isAnimating
            && send.phase == .sending
            && surfaceVisibility.allowsRepeatingAnimation(reduceMotion: reduceMotion)
    }

    private var borderPulse: MacMotionPulse {
        MacMotionPulse(
            restOpacity: send.phase == .sending ? 0.24 : 0.32,
            fromOpacity: 0.24,
            toOpacity: 0.54,
            period: 0.9
        )
    }

    private static let dotPulse = MacMotionPulse(restOpacity: 0.35, fromOpacity: 0.35, toOpacity: 1.0, period: 0.9)

    private var timestampText: String {
        FeedTimestampFormatter.format(date: send.sentAt, now: referenceDate)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Spacer()
                Text("YOU")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(palette.accent)
                if send.isLocal {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(palette.accent)
                }
                Text(timestampText)
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
                    .help(FeedTimestampFormatter.formatDetailed(date: send.sentAt))
                deliveryStatusChip
            }

            VStack(alignment: .leading, spacing: 6) {
                MacRichMarkdownView(text: send.text, isLocal: send.isLocal || spaceIsPrivateLocal)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                palette.accent.opacity(send.phase == .sending ? 0.10 : 0.13),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                MacMotionDecorationView(
                    decoration: .pulsingBorder(cornerRadius: 12, lineWidth: 1, pulse: borderPulse),
                    color: palette.accent,
                    isAnimated: shouldPulse
                )
                .allowsHitTesting(false)
            )
            .opacity(send.phase == .sending ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.2), value: send.phase)
            .padding(.leading, 64)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .opacity(appeared ? 1 : 0)
        .offset(y: (appeared || reduceMotion) ? 0 : 8)
        .scaleEffect((appeared || reduceMotion) ? 1.0 : 0.97, anchor: .bottomTrailing)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    appeared = true
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            send.phase == .sending
                ? "Sending message: \(send.text)"
                : "Sent message, waiting for reply: \(send.text)"
        )
    }

    @ViewBuilder
    private var deliveryStatusChip: some View {
        HStack(spacing: 4) {
            if send.phase == .sending {
                MacMotionDecorationView(
                    decoration: .pulsingDisc(diameter: 5, pulse: Self.dotPulse),
                    color: palette.accent,
                    isAnimated: shouldPulse
                )
                .frame(width: 5, height: 5)
                .allowsHitTesting(false)
                Text("Sending")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
            } else {
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(palette.accent)
                Text("Delivered")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
            }
        }
        .transition(.opacity)
        .animation(.easeOut(duration: 0.18), value: send.phase)
    }
}

/// Unified animated live status card bridging Sending -> Waiting for reply -> Agent Working without layout jumps.
private struct MacFeedLiveStatusCard: View {
    let mode: MacFeedLiveStatusMode
    var isAnimating: Bool = true
    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility
    @State private var appeared = false
    @State private var isScrolledIntoView = true

    /// B-12 / JND-120: the dots, border pulse and shimmer run only while the Feed is active, the card is
    /// scrolled into view, the window can be seen, Reduce Motion and Low Power Mode are off. They are
    /// Core Animation decorations (`MacMotionDecorationView`), never SwiftUI `repeatForever`, so they
    /// do not re-render the window's DisplayList every frame. Otherwise the static card shows.
    private var shouldAnimate: Bool {
        isAnimating
            && isScrolledIntoView
            && surfaceVisibility.allowsRepeatingAnimation(reduceMotion: reduceMotion)
    }

    private var accentColor: Color {
        switch mode {
        case .sending, .waitingForReply:
            return palette.accent
        case .working:
            return palette.working
        }
    }

    private var eyebrowText: String {
        switch mode {
        case .sending:
            return "SENDING"
        case .waitingForReply:
            return "WAITING FOR REPLY"
        case .working:
            return "AGENT WORKING"
        }
    }

    private var detailText: String {
        switch mode {
        case .sending(let spaceLabel):
            return "Delivering message to \(spaceLabel)..."
        case .waitingForReply(let spaceLabel):
            return "Delivered • Waiting for \(spaceLabel) to respond..."
        case .working(let phaseText):
            return phaseText
        }
    }

    /// The sweep belongs to Sending / Waiting; Working shows the dots instead.
    private var hasShimmer: Bool {
        switch mode {
        case .sending, .waitingForReply:
            return true
        case .working:
            return false
        }
    }

    private static let borderPulse = MacMotionPulse(restOpacity: 0.28, fromOpacity: 0.28, toOpacity: 0.54, period: 1.15)
    private static let dotPulse = MacMotionPulse(
        restOpacity: 0.35,
        fromOpacity: 0.35,
        toOpacity: 1.0,
        fromOffsetY: 1.0,
        toOffsetY: -2.5,
        period: 0.6
    )

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacFeedLiveStatusCard")
        HStack(spacing: 10) {
            animatedDotsGlyph
                .frame(width: 22, height: 16)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(eyebrowText)
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(accentColor)
                Text(detailText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(accentColor.opacity(palette.isDark ? 0.10 : 0.08))
                .overlay {
                    if hasShimmer {
                        MacMotionDecorationView(
                            decoration: .shimmer(cornerRadius: 11, minimumBandWidth: 72, bandFraction: 0.38, period: 1.55),
                            color: accentColor.opacity(palette.isDark ? 0.18 : 0.14),
                            isAnimated: shouldAnimate
                        )
                        .allowsHitTesting(false)
                    }
                }
        }
        .overlay {
            MacMotionDecorationView(
                decoration: .pulsingBorder(cornerRadius: 11, lineWidth: 1, pulse: Self.borderPulse),
                color: accentColor,
                isAnimated: shouldAnimate
            )
            .allowsHitTesting(false)
        }
        .animation(.easeInOut(duration: 0.22), value: mode)
        .opacity(appeared ? 1 : 0)
        .offset(y: (appeared || reduceMotion) ? 0 : 7)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    appeared = true
                }
            }
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            if isScrolledIntoView != visible {
                isScrolledIntoView = visible
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(eyebrowText). \(detailText)")
    }

    @ViewBuilder
    private var animatedDotsGlyph: some View {
        if !shouldAnimate {
            Circle()
                .fill(accentColor)
                .frame(width: 8, height: 8)
        } else {
            MacMotionDecorationView(
                decoration: .bouncingDots(count: 3, diameter: 5, spacing: 3, stagger: 0.16, pulse: Self.dotPulse),
                color: accentColor,
                isAnimated: true
            )
            .allowsHitTesting(false)
        }
    }
}

/// Compact, quiet status row for a consolidated run of `.activity` tool calls (clickable to expand).
private struct MacFeedActivityGroupRow: View, Equatable {
    let spaceKey: String
    let spaceLabel: String
    let spaceIsPrivateLocal: Bool
    let group: FeedActivityGroup
    let isBookmarked: Bool
    let bookmarkedStepIDs: Set<String>
    let referenceDate: Date
    let isDark: Bool
    let actions: MacFeedRowActionBridge
    @Environment(\.deskPalette) private var palette
    @State private var expanded = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.spaceKey == rhs.spaceKey
            && lhs.spaceLabel == rhs.spaceLabel
            && lhs.spaceIsPrivateLocal == rhs.spaceIsPrivateLocal
            && lhs.group == rhs.group
            && lhs.isBookmarked == rhs.isBookmarked
            && lhs.bookmarkedStepIDs == rhs.bookmarkedStepIDs
            && lhs.referenceDate == rhs.referenceDate
            && lhs.isDark == rhs.isDark
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if group.isExpandable {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        expanded.toggle()
                    }
                } label: {
                    headerRow(expandable: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            expanded ? palette.surface : palette.surface.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(expanded ? palette.hairline : palette.hairline.opacity(0.6), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help(expanded ? "Collapse activity steps" : "Show \(group.count) activity steps")

                if expanded {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(group.items) { step in
                            let stepEntryId = "step:\(step.id)"
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(palette.inkTertiary.opacity(0.75))
                                    .frame(width: 4, height: 4)
                                    .padding(.top, 5.5)
                                Text(step.text.trimmingCharacters(in: .whitespacesAndNewlines))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(palette.inkSecondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 6)
                                if let stepTime = FeedTimestampFormatter.format(isoString: step.at, now: referenceDate) {
                                    Text(stepTime)
                                        .font(.system(size: 9.5, weight: .regular).monospacedDigit())
                                        .foregroundStyle(palette.inkTertiary.opacity(0.8))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .help(FeedTimestampFormatter.formatDetailed(isoString: step.at) ?? stepTime)
                                }
                            }
                            .contentShape(Rectangle())
                            .contextMenu {
                                MacFeedItemContextMenuContent(
                                    spaceKey: spaceKey,
                                    spaceLabel: spaceLabel,
                                    spaceIsPrivateLocal: spaceIsPrivateLocal,
                                    entryId: stepEntryId,
                                    item: step,
                                    isBookmarked: bookmarkedStepIDs.contains(stepEntryId),
                                    actions: actions
                                )
                            }
                        }
                    }
                    .padding(.leading, 11)
                    .padding(.trailing, 8)
                    .padding(.vertical, 5)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(palette.hairlineStrong)
                            .frame(width: 1.5)
                            .padding(.leading, 4)
                    }
                    .transition(.opacity)
                }
            } else {
                headerRow(expandable: false)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
            }
        }
        .contextMenu {
            MacActivityGroupContextMenuContent(
                spaceKey: spaceKey,
                spaceLabel: spaceLabel,
                spaceIsPrivateLocal: spaceIsPrivateLocal,
                group: group,
                isBookmarked: isBookmarked,
                actions: actions
            )
        }
    }

    private func headerRow(expandable: Bool) -> some View {
        HStack(spacing: 7) {
            if expandable {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.inkTertiary)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 10)
            } else {
                Circle()
                    .fill(palette.inkTertiary.opacity(0.65))
                    .frame(width: 4.5, height: 4.5)
                    .frame(width: 10)
            }

            if group.count > 1 {
                Text("\(group.count) steps")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)
                Text("·")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.inkTertiary)
            }

            Text(group.summaryText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
                .lineLimit(1)

            if group.isLocal {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(palette.accent.opacity(0.85))
            }

            if isBookmarked {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(palette.accent)
            }

            Spacer(minLength: 4)

            if let timestampText = FeedTimestampFormatter.format(activityGroup: group, now: referenceDate) {
                Text(timestampText)
                    .font(.system(size: 10, weight: .regular).monospacedDigit())
                    .foregroundStyle(palette.inkTertiary.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .help(FeedTimestampFormatter.formatDetailed(activityGroup: group) ?? timestampText)
            }
        }
    }
}

private struct MacFeedBubbleView: View {
    let item: FeedItem
    let spaceIsPrivateLocal: Bool
    var isStreaming: Bool = false
    var isBookmarked: Bool = false
    var referenceDate: Date = Date()
    var onReferenceCodeTapped: ((String) -> Void)? = nil
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let timestampText = FeedTimestampFormatter.format(isoString: item.at, now: referenceDate)
        VStack(alignment: item.role == .user ? .trailing : .leading, spacing: 4) {
            HStack(spacing: 6) {
                if item.role == .user { Spacer() }
                Text(roleLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(roleColor)
                if item.local {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(palette.accent)
                }
                if isBookmarked {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(palette.accent)
                }
                if let timestampText {
                    Text(timestampText)
                        .font(.system(size: 10, weight: .regular).monospacedDigit())
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(1)
                        .help(FeedTimestampFormatter.formatDetailed(isoString: item.at) ?? timestampText)
                }
                if item.role != .user { Spacer() }
            }

            VStack(alignment: .leading, spacing: 6) {
                MacRichMarkdownView(
                    text: item.text,
                    isStreaming: isStreaming,
                    isLocal: item.local || spaceIsPrivateLocal,
                    onReferenceCodeTapped: onReferenceCodeTapped
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(bubbleBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(bubbleBorder, lineWidth: 1)
            )
            .padding(.leading, item.role == .user ? 64 : 0)
            .frame(maxWidth: .infinity, alignment: item.role == .user ? .trailing : .leading)
        }
        .frame(maxWidth: .infinity, alignment: item.role == .user ? .trailing : .leading)
    }

    private var roleLabel: String {
        switch item.role {
        case .user: return "YOU"
        case .assistant: return "LEAD"
        case .system: return "SYSTEM"
        case .activity: return "ACTIVITY"
        }
    }

    private var roleColor: Color {
        switch item.role {
        case .user: return palette.accent
        case .assistant: return palette.working
        case .system, .activity: return palette.inkTertiary
        }
    }

    private var bubbleBackground: Color {
        switch item.role {
        case .user: return palette.accent.opacity(0.13)
        case .assistant: return palette.surface
        case .system, .activity: return palette.surfaceElevated.opacity(0.65)
        }
    }

    private var bubbleBorder: Color {
        item.role == .user ? palette.accent.opacity(0.30) : palette.hairline
    }
}

/// Styles the inline Markdown of a growing reply's blocks. Not cached: each block is an `Equatable`
/// view, so it is styled only when its text changes, and the text may belong to a private Space.
enum MacInlineMarkdown {
    static func makeAttributedString(for content: String, palette: DeskPalette) -> AttributedString {
        let prepared = FileLinkParser.prepareInlineMarkdown(content)
        guard var attributed = try? AttributedString(
            markdown: prepared,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            return AttributedString(content)
        }
        for run in attributed.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                attributed[run.range].swiftUI.backgroundColor = palette.surfaceMuted
                attributed[run.range].swiftUI.foregroundColor = palette.inkPrimary
            }
            if run.link != nil {
                attributed[run.range].swiftUI.foregroundColor = palette.accent
                attributed[run.range].swiftUI.underlineStyle = .single
            }
        }
        return attributed
    }

    /// Styled text of each inline piece of `block`, in `MarkdownBlock.revealPieceLengths`
    /// order (heading or paragraph: one; list: one per item; other blocks: none; a table styles its own cells).
    static func makeStyledPieces(for block: MarkdownBlock, palette: DeskPalette) -> [AttributedString] {
        switch block {
        case .heading(_, let text), .paragraph(let text):
            return [makeAttributedString(for: text, palette: palette)]
        case .list(let items):
            return items.map { makeAttributedString(for: $0.text, palette: palette) }
        case .codeBlock, .blockquote, .table, .thematicBreak:
            return []
        }
    }
}

/// Renders block-level and inline Markdown cleanly in SF Pro with SF Mono code cards and 1-click Copy on macOS.
///
/// A row is native text (`MacFinishedMarkdownView`) unless it is live (`isStreaming`: the reply
/// an agent is streaming) and its text grows on screen. Then it draws blocks from a
/// `StreamingMarkdownRenderer`, which parses only the open tail, off the main actor. Each block is its
/// own `Equatable` view, so blocks that did not change are not rebuilt, and only the open tail's last
/// blocks reveal new text over ~150 ms (JND-113).
struct MacRichMarkdownView: View {
    let text: String
    var isStreaming: Bool = false
    /// Whether the text is private, by itself or through its Space: decides how a copy of it is handled.
    var isLocal: Bool = false
    var onReferenceCodeTapped: ((String) -> Void)? = nil
    @Environment(\.deskPalette) private var palette
    @State private var renderer = StreamingMarkdownRenderer()

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacRichMarkdownView")
        if let frame = renderer.growingFrame(for: text, isLive: isStreaming) {
            // New live text reaches the renderer through `growingFrame` itself, so nothing here depends
            // on which branch below is showing.
            if frame.blocks.isEmpty {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    Text(trimmed)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.inkPrimary)
                        .textSelection(.enabled)
                }
            } else {
                MacRichMarkdownBlocksView(blocks: frame.blocks, isQuoted: false, reveal: frame.reveal)
                    .equatable()
                    .environment(\.markdownTableActions, MarkdownTableActions(
                        isLocal: isLocal,
                        onReferenceCodeTapped: onReferenceCodeTapped
                    ))
            }
        } else {
            MacFinishedMarkdownView(
                text: text,
                isLocal: isLocal,
                onReferenceCodeTapped: onReferenceCodeTapped
            )
        }
    }
}

private struct MacRichMarkdownBlocksView: View, Equatable {
    let blocks: [MarkdownBlock]
    let isQuoted: Bool
    var reveal: MarkdownStreamRevealState? = nil

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isQuoted == rhs.isQuoted
            && lhs.reveal == rhs.reveal
            && lhs.blocks == rhs.blocks
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacRichMarkdownBlocksView")
        VStack(alignment: .leading, spacing: isQuoted ? 6 : 8) {
            // Identity is the block's index within this message (the row is keyed by entry id), so
            // a settled block keeps its view and, being Equatable, is skipped when unchanged.
            ForEach(blocks.indices, id: \.self) { index in
                MacMarkdownBlockView(
                    block: blocks[index],
                    isFirst: index == 0,
                    isQuoted: isQuoted,
                    reveal: reveal?.blockReveal(at: index)
                )
                .equatable()
            }
        }
    }
}

/// One Markdown block. Settled blocks (`reveal == nil`) draw once and are skipped by SwiftUI while
/// they stay equal; the streaming reply's last blocks hand off to `MacMarkdownRevealingBlock`.
private struct MacMarkdownBlockView: View, Equatable {
    let block: MarkdownBlock
    let isFirst: Bool
    let isQuoted: Bool
    let reveal: MarkdownBlockReveal?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isFirst == rhs.isFirst
            && lhs.isQuoted == rhs.isQuoted
            && lhs.reveal == rhs.reveal
            && lhs.block == rhs.block
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacMarkdownBlockView")
        if let reveal {
            MacMarkdownRevealingBlock(block: block, isFirst: isFirst, isQuoted: isQuoted, reveal: reveal)
        } else {
            MacMarkdownBlockContent(block: block, isFirst: isFirst, isQuoted: isQuoted, styledPieces: nil, revealFrame: nil)
        }
    }
}

/// Styles a block of the streaming reply's open tail once per update, outside the reveal, which runs
/// again when it ends.
private struct MacMarkdownRevealingBlock: View {
    let block: MarkdownBlock
    let isFirst: Bool
    let isQuoted: Bool
    let reveal: MarkdownBlockReveal
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacMarkdownRevealingBlock")
        MacMarkdownRevealTimeline(
            block: block,
            isFirst: isFirst,
            isQuoted: isQuoted,
            reveal: reveal,
            pieces: MacInlineMarkdown.makeStyledPieces(for: block, palette: palette)
        )
    }
}

/// The small leaf that reveals newly arrived text of the streaming reply over ~150 ms. Only this
/// view's `TimelineView` content re-renders while a reveal runs, and it only changes
/// which glyphs are drawn (`MacMarkdownRevealTextRenderer`), never the layout, so the row's height
/// changes once per update exactly as before and scroll-follow sees the same geometry changes.
/// Reduce Motion shows new text at once. The timing lives in DeskCore (`MarkdownBlockReveal`).
private struct MacMarkdownRevealTimeline: View {
    let block: MarkdownBlock
    let isFirst: Bool
    let isQuoted: Bool
    let reveal: MarkdownBlockReveal
    let pieces: [AttributedString]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Bumped when the reveal ends so the timeline pauses.
    @State private var settleTick: UInt = 0

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacMarkdownRevealTimeline")
        let _ = settleTick
        let isAnimating = !reduceMotion && reveal.isAnimating(at: Date().timeIntervalSinceReferenceDate)
        TimelineView(.animation(minimumInterval: StreamingTextReveal.frameInterval, paused: !isAnimating)) { context in
            let visibleUnits: Int? = isAnimating
                ? reveal.visibleUnits(at: context.date.timeIntervalSinceReferenceDate)
                : nil
            MacMarkdownBlockContent(
                block: block,
                isFirst: isFirst,
                isQuoted: isQuoted,
                styledPieces: pieces,
                revealFrame: MarkdownRevealFrame(reveal: reveal, visibleUnits: visibleUnits)
            )
            .opacity(visibleUnits == 0 ? 0 : 1)
        }
        .task(id: RevealSettleKey(reveal: reveal, reduceMotion: reduceMotion)) {
            // Whenever this reveal can animate, wake once it has ended (at once if it already has)
            // and re-run body so the timeline pauses; never leave it running at display rate.
            guard let delay = reveal.settleDelay(
                at: Date().timeIntervalSinceReferenceDate,
                reduceMotion: reduceMotion
            ) else { return }
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled {
                settleTick &+= 1
            }
        }
    }
}

/// Identity of a revealing block's settle task: a new reveal or a Reduce Motion change restarts it.
private struct RevealSettleKey: Equatable {
    let reveal: MarkdownBlockReveal
    let reduceMotion: Bool
}

/// One frame of a revealing block: how many units of the block are visible (`nil`: all).
private struct MarkdownRevealFrame {
    let reveal: MarkdownBlockReveal
    let visibleUnits: Int?

    /// Glyphs to draw for inline piece `index`.
    func visibleGlyphs(ofPiece index: Int) -> Int {
        guard let visibleUnits else { return .max }
        return reveal.visibleUnits(ofPiece: index, blockVisibleUnits: visibleUnits)
    }

    /// Pieces the reveal has reached so far (`nil`: all). A table shows this many rows.
    var reachedPieces: Int? {
        visibleUnits.map { units in
            reveal.pieceLengths.indices.prefix { reveal.visibleUnits(ofPiece: $0, blockVisibleUnits: units) > 0 }.count
        }
    }
}

/// Draws only the first `visibleGlyphs` glyphs of a `Text`, fading the next two in, for the
/// streamed-text reveal. Layout is untouched, so the reveal never changes size or line wrapping.
private struct MacMarkdownRevealTextRenderer: TextRenderer {
    var visibleGlyphs: Int

    private static let edgeOpacities: [Double] = [0.55, 0.22]

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        // Nothing of this text is revealed yet: no faded edge either.
        guard visibleGlyphs > 0 else { return }
        var glyphIndex = 0
        for line in layout {
            for run in line {
                let runStart = glyphIndex
                glyphIndex += run.count
                if glyphIndex <= visibleGlyphs {
                    context.draw(run)
                    continue
                }
                for (offset, slice) in run.enumerated() {
                    let glyph = runStart + offset
                    if glyph < visibleGlyphs {
                        context.draw(slice)
                    } else if glyph - visibleGlyphs < Self.edgeOpacities.count {
                        var faded = context
                        faded.opacity = Self.edgeOpacities[glyph - visibleGlyphs]
                        faded.draw(slice)
                    } else {
                        return
                    }
                }
            }
        }
    }
}

/// Draws one Markdown block. `styledPieces` (live tail) is its inline text, already styled;
/// `revealFrame` (live tail) limits the drawn glyphs. Settled blocks pass `nil` for both.
private struct MacMarkdownBlockContent: View {
    let block: MarkdownBlock
    let isFirst: Bool
    let isQuoted: Bool
    let styledPieces: [AttributedString]?
    let revealFrame: MarkdownRevealFrame?
    @Environment(\.deskPalette) private var palette

    var body: some View {
        // Runs at frame rate only inside a revealing leaf's timeline; once per change otherwise.
        let _ = DeskBodyRunCounter.tick("MacMarkdownBlockContent")
        switch block {
        case .heading(let level, let content):
            if !content.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    revealing(inlineText(content, piece: 0), piece: 0)
                        .font(headingFont(for: level))
                        .tracking(level >= 5 ? 0.2 : 0)
                        .foregroundStyle(headingColor(for: level))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if level == 1 {
                        Rectangle()
                            .fill(palette.hairline)
                            .frame(height: 1)
                    }
                }
                .padding(.top, headingTopPadding(for: level, isFirst: isFirst))
            }

        case .paragraph(let content):
            revealing(inlineText(content, piece: 0), piece: 0)
                .font(.system(size: isQuoted ? 13 : 13.5))
                .lineSpacing(2)
                .foregroundStyle(isQuoted ? palette.inkSecondary : palette.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        listMarkerView(item.marker, indentLevel: item.indentLevel)
                            .opacity(isPieceReached(index) ? 1 : 0)
                        revealing(inlineText(item.text, piece: index), piece: index)
                            .font(.system(size: isQuoted ? 13 : 13.5))
                            .lineSpacing(2)
                            .foregroundStyle(isQuoted ? palette.inkSecondary : palette.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(.leading, CGFloat(item.indentLevel) * 16)
                }
            }

        case .blockquote(let innerBlocks):
            AnyView(MacRichMarkdownBlocksView(blocks: innerBlocks, isQuoted: true).equatable())
                .padding(.vertical, 6)
                .padding(.leading, 12)
                .padding(.trailing, 10)
                .background(palette.surfaceElevated.opacity(0.45), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(palette.accent.opacity(0.75))
                        .frame(width: 3)
                }

        case .thematicBreak:
            Rectangle()
                .fill(palette.hairlineStrong)
                .frame(height: 1)
                .padding(.vertical, 4)

        case .table(let table):
            MacMarkdownTableView(table: table, visibleRows: revealFrame?.reachedPieces)

        case .codeBlock(let lang, let code):
            MacCodeBlockCard(
                language: lang,
                code: code,
                visibleGlyphs: revealFrame.map { $0.visibleGlyphs(ofPiece: 0) }
            )
        }
    }

    /// A settled block draws its text plainly; a revealing one always goes through the reveal
    /// renderer (drawing everything once the reveal ends) so its structure never changes.
    @ViewBuilder
    private func revealing(_ text: Text, piece: Int) -> some View {
        if let revealFrame {
            text.textRenderer(MacMarkdownRevealTextRenderer(visibleGlyphs: revealFrame.visibleGlyphs(ofPiece: piece)))
        } else {
            text
        }
    }

    private func isPieceReached(_ piece: Int) -> Bool {
        guard let revealFrame else { return true }
        return revealFrame.visibleGlyphs(ofPiece: piece) > 0
    }

    @ViewBuilder
    private func listMarkerView(_ marker: MarkdownListMarker, indentLevel: Int) -> some View {
        switch marker {
        case .bullet:
            switch indentLevel {
            case 0:
                Text("•")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 12, alignment: .center)
            case 1:
                Text("◦")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: 12, alignment: .center)
            default:
                Text("▪")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.inkTertiary)
                    .frame(width: 12, alignment: .center)
            }
        case .ordered(let number):
            Text("\(number).")
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.accent)
                .frame(minWidth: 20, alignment: .trailing)
        }
    }

    private func inlineText(_ content: String, piece: Int) -> Text {
        if let styledPieces, styledPieces.indices.contains(piece) {
            return Text(styledPieces[piece])
        }
        return Text(MacInlineMarkdown.makeAttributedString(for: content, palette: palette))
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .system(size: 18.5, weight: .bold)
        case 2: return .system(size: 16, weight: .bold)
        case 3: return .system(size: 14.5, weight: .semibold)
        case 4: return .system(size: 13.5, weight: .semibold)
        default: return .system(size: 12.5, weight: .semibold)
        }
    }

    private func headingColor(for level: Int) -> Color {
        if isQuoted { return palette.inkPrimary }
        return level >= 5 ? palette.inkSecondary : palette.inkPrimary
    }

    private func headingTopPadding(for level: Int, isFirst: Bool) -> CGFloat {
        guard !isFirst else { return 0 }
        switch level {
        case 1: return 6
        case 2: return 5
        case 3: return 3
        default: return 2
        }
    }
}

private struct MacCodeBlockCard: View {
    let language: String
    let code: String
    /// `nil` for a settled block; glyphs to draw while the streaming reply reveals this block.
    var visibleGlyphs: Int? = nil
    @Environment(\.deskPalette) private var palette
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(language.isEmpty ? "CODE" : language.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                        Text(copied ? "Copied" : "Copy")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(copied ? palette.working : palette.inkSecondary)
                }
                .buttonStyle(.plain)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                codeText
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(palette.inkPrimary)
                    .textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var codeText: some View {
        if let visibleGlyphs {
            Text(code).textRenderer(MacMarkdownRevealTextRenderer(visibleGlyphs: visibleGlyphs))
        } else {
            Text(code)
        }
    }
}
