import DeskCore
import SwiftUI
import UIKit

@MainActor
private final class FeedTabRuntimeCache {
    var isActive: Bool = false
    /// Written by `FeedComposerSection`, so a tap on the conversation can tell without observing focus.
    var isComposerFocused: Bool = false
    var openURLAction: OpenURLAction?
    var rowActions: FeedRowActions?
    let hiddenState = HiddenContentCache<FeedRenderState>()
}

@MainActor
private func dismissKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil,
        from: nil,
        for: nil
    )
}

/// Applies `FeedScrollController.readingRestore` (a scrolled-up reader's place after a width
/// change or rows above changing height, JND-120) through a `ScrollPosition` owned here: SwiftUI's
/// write-backs to the position re-run only this modifier, never `FeedTabView.body`. Applied inside
/// the Feed `ScrollView`'s `.id(activeSpaceKey)`, so a new Space starts from its default bottom anchor.
private struct FeedReadingRestoreModifier: ViewModifier {
    let scrollController: FeedScrollController
    @State private var position = ScrollPosition()

    func body(content: Content) -> some View {
        content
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
private struct FeedReadingProbe: ViewModifier {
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
/// so scroll state transitions never invalidate `FeedTabView.body`.
private struct FeedJumpToLatestPill: View {
    let scrollController: FeedScrollController
    let onJump: () -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        Group {
            if scrollController.shouldShowJumpToLatestPill {
                Button(action: onJump) {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 11, weight: .bold))
                        Text("Jump to latest")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(scrollController.hasUnreadBelow ? palette.accent : palette.inkSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(palette.surfaceElevated, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            scrollController.hasUnreadBelow ? palette.accent.opacity(0.55) : palette.hairlineStrong,
                            lineWidth: 1
                        )
                    )
                    .shadow(color: .black.opacity(palette.isDark ? 0.35 : 0.14), radius: 10, y: 4)
                }
                .buttonStyle(ScalePressButtonStyle())
                .padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.18), value: scrollController.shouldShowJumpToLatestPill)
    }
}

struct FeedTabView: View {
    let store: DeskStore
    let isActive: Bool
    let onOpenArtifact: (ArtifactPreview) -> Void
    let onOpenDecisions: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var scrollController = FeedScrollController()
    @State private var runtimeCache = FeedTabRuntimeCache()
    @State private var lastObservedSpaceKey: String?
    @State private var bookmarkedEntryIDs: Set<String> = []
    @State private var sendToSpacePayload: SendToSpacePayload?
    @State private var editQueuedPayload: EditQueuedPromptPayload?
    @State private var shareMarkdownItem: FeedMarkdownShareItem?

    private static let bottomAnchorID = "feed-bottom-anchor"
    private static let liveStatusCardID = "feed-live-status-card"

    private func resolvedOpenURLAction() -> OpenURLAction {
        runtimeCache.isActive = isActive
        if let existing = runtimeCache.openURLAction {
            return existing
        }
        let deskStore = store
        let action = OpenURLAction { url in
            let result = deskStore.openFileLink(url)
            switch result {
            case .openFilePreview:
                DeskHaptics.light()
                return .handled
            case .openExternalInBrowser(let extURL):
                return .systemAction(extURL)
            case .unsupported:
                return .discarded
            }
        }
        runtimeCache.openURLAction = action
        return action
    }

    private func resolvedRowActions() -> FeedRowActions {
        if let existing = runtimeCache.rowActions {
            existing.openArtifact = onOpenArtifact
            existing.openDecisions = onOpenDecisions
            return existing
        }
        let created = FeedRowActions(
            store: store,
            openArtifact: onOpenArtifact,
            openDecisions: onOpenDecisions,
            // Only the bindings: capturing the view would keep `runtimeCache` and its Feed copy alive for good.
            presentSendToSpace: { [payload = $sendToSpacePayload] in payload.wrappedValue = $0 },
            presentShare: { [item = $shareMarkdownItem] in item.wrappedValue = $0 }
        )
        runtimeCache.rowActions = created
        return created
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("FeedTabView")
        let _ = DeskSignpost.event(DeskSignpost.feedBody)
        let cachedOpenURL = resolvedOpenURLAction()
        // Behind Terminal or Files the Feed stays mounted for its scroll position and keeps this state, so
        // updates do not run it. The first run after it shows again catches up, before `onChange(of: isActive)`.
        let state = runtimeCache.hiddenState.content(isShown: isActive, store: store) {
            FeedRenderState(slice: store.currentFeedSlice)
        }
        let liveStatusMode = FeedLiveStatusMode(state)
        // Stable per-calendar-day reference so SwiftUI skips re-rendering unchanged bubbles on each poll tick.
        let renderNow = Calendar.current.startOfDay(for: Date())

        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            VStack(alignment: .leading, spacing: 10) {
                            if state.hasSlice {
                                if state.hasListContent {
                                    FeedEntriesListView(
                                        state: state,
                                        bookmarkedEntryIDs: bookmarkedEntryIDs,
                                        referenceDate: renderNow,
                                        actions: resolvedRowActions(),
                                        scrollController: scrollController
                                    )
                                    .equatable()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }

                                // Immediate optimistic sent bubbles bridging the 1.5-3s transcript poll gap
                                ForEach(state.optimisticSends) { pending in
                                    FeedOptimisticBubbleView(send: pending, referenceDate: renderNow)
                                }

                                // Unified live status card: smoothly bridges Sending -> Waiting for reply -> Agent Working
                                if let liveStatusMode {
                                    FeedLiveStatusCard(mode: liveStatusMode)
                                        .id(Self.liveStatusCardID)
                                }
                            } else {
                                ProgressView("Loading Spaces...")
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, 80)
                            }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        TapGesture().onEnded {
                            if runtimeCache.isComposerFocused {
                                dismissKeyboard()
                            }
                        }
                    )

                        if state.hasSlice {
                            // Placed outside vertical padding so scrollTo(.bottom) reaches true bottom (0pt gap).
                            Color.clear
                                .frame(height: 1)
                                .id(Self.bottomAnchorID)
                        }
                        }
                        .coordinateSpace(.named(FeedReadingAnchor.coordinateSpaceName))
                    }
                .modifier(FeedReadingRestoreModifier(scrollController: scrollController))
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .id(state.spaceKey)
                .onScrollPhaseChange { oldPhase, newPhase in
                    guard runtimeCache.isActive else { return }
                    let effect = scrollController.handleScrollPhaseChange(
                        from: Self.mapScrollPhase(oldPhase),
                        to: Self.mapScrollPhase(newPhase)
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
                    guard runtimeCache.isActive else { return }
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
                .refreshable {
                    await store.refreshNow()
                }

                // Isolated minimalist floating jump pill whenever the reader is above the latest content.
                FeedJumpToLatestPill(scrollController: scrollController) {
                    DeskHaptics.light()
                    scrollController.jumpToLatest()
                    scheduleScrollToBottom(
                        proxy: proxy,
                        animated: true,
                        isExplicitUserAction: true
                    )
                }
            }
            .background {
                if isActive {
                    FeedBookmarkObserver(
                        store: store,
                        spaceKey: state.spaceKey,
                        bookmarkedEntryIDs: $bookmarkedEntryIDs
                    )
                }
            }
            .onAppear {
                runtimeCache.isActive = isActive
                scrollController.isFeedActive = isActive
                lastObservedSpaceKey = state.spaceKey
                if isActive {
                    store.markSpaceFeedViewed(store.currentFeedSlice?.space)
                }
            }
            .onDisappear {
                scrollController.cancelPendingScroll()
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active, runtimeCache.isActive else { return }
                let effect = scrollController.handleBecameActive()
                if effect == .repinToBottomWithoutAnimation {
                    scheduleScrollToBottom(proxy: proxy, animated: false, isExplicitUserAction: false)
                }
            }
            .onChange(of: isActive) { _, active in
                runtimeCache.isActive = active
                scrollController.isFeedActive = active
                if !active {
                    scrollController.cancelPendingScroll()
                } else {
                    store.markSpaceFeedViewed(store.currentFeedSlice?.space)
                    let effect = scrollController.handleBecameActive()
                    if effect == .repinToBottomWithoutAnimation {
                        scheduleScrollToBottom(proxy: proxy, animated: false, isExplicitUserAction: false)
                    }
                }
            }
            .onChange(of: state.spaceKey) { _, newKey in
                guard newKey != lastObservedSpaceKey else { return }
                lastObservedSpaceKey = newKey
                scrollController.resetForContextChange()
                if isActive {
                    store.markSpaceFeedViewed(store.currentFeedSlice?.space)
                }
            }
            .onChange(of: state.lastFinishedAt) { _, _ in
                if isActive {
                    store.markSpaceFeedViewed(store.currentFeedSlice?.space)
                }
            }
            .onChange(of: state.tailSignature) { oldSig, newSig in
                guard state.spaceKey == lastObservedSpaceKey else { return }
                let effect = scrollController.handleTailChange(
                    from: oldSig,
                    to: newSig,
                    hasVisibleContent: !state.entries.isEmpty
                )
                guard runtimeCache.isActive else { return }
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

            FeedQueuedPromptsSection(store: store, isActive: isActive, editing: $editQueuedPayload)
            FeedComposerSection(
                store: store,
                isActive: isActive,
                scrollController: scrollController,
                runtimeCache: runtimeCache
            )
        }
        .sheet(item: $sendToSpacePayload) { payload in
            SendToSpaceSheet(store: store, payload: payload)
        }
        .sheet(item: $editQueuedPayload) { payload in
            EditQueuedPromptSheet(store: store, payload: payload)
        }
        .sheet(item: $shareMarkdownItem, onDismiss: {
            DeskArtifactExporter.cleanupAll()
        }) { item in
            ActivityShareSheet(activityItems: [item.fileURL])
                .presentationDetents([.medium, .large])
        }
        .environment(\.openURL, cachedOpenURL)
    }

    private static func mapScrollPhase(_ phase: ScrollPhase) -> FeedScrollPhase {
        switch phase {
        case .idle: return .idle
        case .tracking: return .tracking
        case .interacting: return .interacting
        case .decelerating: return .decelerating
        case .animating: return .animating
        }
    }

    private func scheduleScrollToBottom(
        proxy: ScrollViewProxy,
        animated: Bool,
        isExplicitUserAction: Bool
    ) {
        let cache = runtimeCache
        scrollController.scheduleScrollToBottom(
            animated: animated,
            isExplicitUserAction: isExplicitUserAction,
            reduceMotion: reduceMotion,
            isActive: { cache.isActive },
            performScroll: { shouldAnimate in
                if shouldAnimate {
                    withAnimation(.easeOut(duration: 0.22)) {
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
}

/// What the Feed's rows and summary cards can do (computed on tap). A stable reference refreshed by every
/// `FeedTabView` body run, so `FeedEntriesListView` can skip a run without keeping outdated closures.
@MainActor
private final class FeedRowActions {
    let store: DeskStore
    var openArtifact: (ArtifactPreview) -> Void
    var openDecisions: () -> Void
    let presentSendToSpace: (SendToSpacePayload) -> Void
    let presentShare: (FeedMarkdownShareItem) -> Void

    init(
        store: DeskStore,
        openArtifact: @escaping (ArtifactPreview) -> Void,
        openDecisions: @escaping () -> Void,
        presentSendToSpace: @escaping (SendToSpacePayload) -> Void,
        presentShare: @escaping (FeedMarkdownShareItem) -> Void
    ) {
        self.store = store
        self.openArtifact = openArtifact
        self.openDecisions = openDecisions
        self.presentSendToSpace = presentSendToSpace
        self.presentShare = presentShare
    }

    func handleItemAction(
        _ action: FeedBlockContextAction,
        spaceKey: String,
        rowSpaceIsPrivateLocal: Bool,
        item: FeedItem,
        entryId: String
    ) {
        let liveSlice = store.feedSlice(for: spaceKey)
        let spaceLabel = liveSlice.label
        let isLocal = item.local || rowSpaceIsPrivateLocal || liveSlice.isPrivateLocal

        switch action {
        case .copyOutput:
            let outputText = FeedBlockActionFormatter.extractOutput(from: item)
            DeskIOSClipboard.copy(outputText, isLocal: isLocal)
            DeskHaptics.light()
            store.showToast(isLocal ? "Copied locally (2m)" : "Copied output")

        case .copyCommandAndOutput:
            let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: item)
            DeskIOSClipboard.copy(cmdOutputText, isLocal: isLocal)
            DeskHaptics.light()
            store.showToast(isLocal ? "Copied locally (2m)" : "Copied command & output")

        case .toggleBookmark:
            DeskHaptics.light()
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
                local: isLocal
            )
            _ = store.toggleBookmark(mark)

        case .sendToSpace:
            DeskHaptics.light()
            let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: item)
            let snippet = FeedBlockActionFormatter.formatSendToSpaceSnippet(
                fromSpaceLabel: spaceLabel,
                role: item.role,
                text: cmdOutputText
            )
            presentSendToSpace(SendToSpacePayload(
                sourceSpaceKey: spaceKey,
                sourceSpaceLabel: spaceLabel,
                sourceIsLocal: isLocal,
                role: item.role,
                initialText: snippet
            ))

        case .shareMarkdown:
            let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: item)
            shareBlockAsMarkdown(
                spaceLabel: spaceLabel,
                role: item.role,
                text: cmdOutputText,
                at: item.at,
                isLocal: isLocal
            )
        }
    }

    func handleGroupAction(
        _ action: FeedBlockContextAction,
        spaceKey: String,
        rowSpaceIsPrivateLocal: Bool,
        group: FeedActivityGroup
    ) {
        let liveSlice = store.feedSlice(for: spaceKey)
        let spaceLabel = liveSlice.label
        let isLocal = group.isLocal || rowSpaceIsPrivateLocal || liveSlice.isPrivateLocal

        switch action {
        case .copyOutput:
            let outputText = FeedBlockActionFormatter.extractOutput(from: group)
            DeskIOSClipboard.copy(outputText, isLocal: isLocal)
            DeskHaptics.light()
            store.showToast(isLocal ? "Copied locally (2m)" : "Copied output")

        case .copyCommandAndOutput:
            let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: group)
            DeskIOSClipboard.copy(cmdOutputText, isLocal: isLocal)
            DeskHaptics.light()
            store.showToast(isLocal ? "Copied locally (2m)" : "Copied command & output")

        case .toggleBookmark:
            DeskHaptics.light()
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
                local: isLocal
            )
            _ = store.toggleBookmark(mark)

        case .sendToSpace:
            DeskHaptics.light()
            let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: group)
            let snippet = FeedBlockActionFormatter.formatSendToSpaceSnippet(
                fromSpaceLabel: spaceLabel,
                role: .activity,
                text: cmdOutputText
            )
            presentSendToSpace(SendToSpacePayload(
                sourceSpaceKey: spaceKey,
                sourceSpaceLabel: spaceLabel,
                sourceIsLocal: isLocal,
                role: .activity,
                initialText: snippet
            ))

        case .shareMarkdown:
            let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: group)
            shareBlockAsMarkdown(
                spaceLabel: spaceLabel,
                role: .activity,
                text: cmdOutputText,
                at: group.latestItem?.at,
                isLocal: isLocal
            )
        }
    }

    private func shareBlockAsMarkdown(
        spaceLabel: String,
        role: FeedRole,
        text: String,
        at: String?,
        isLocal: Bool
    ) {
        let md = FeedBlockActionFormatter.formatMarkdownShare(
            spaceLabel: spaceLabel,
            role: role,
            text: text,
            at: at
        )
        do {
            let url = try DeskArtifactExporter.exportMarkdownSnippet(
                title: "\(spaceLabel)-\(FeedBlockActionFormatter.bookmarkTitle(from: text))",
                markdown: md
            )
            DeskHaptics.light()
            presentShare(FeedMarkdownShareItem(fileURL: url))
        } catch {
            DeskHaptics.warning()
            store.showToast(error.localizedDescription, isError: true)
        }
    }
}

/// The conversation rows and the cards above them. Equatable, so an optimistic send, a new phase text, a
/// sheet or a tab switch re-runs `FeedTabView` without walking up to 150 rows. The rows stay in an eager
/// `VStack`: a lazy one can leave the Feed blank (`MacFeedRowStackGuardTests`).
private struct FeedEntriesListView: View, Equatable {
    let state: FeedRenderState
    let bookmarkedEntryIDs: Set<String>
    let referenceDate: Date
    let actions: FeedRowActions
    let scrollController: FeedScrollController
    @Environment(\.deskPalette) private var palette

    nonisolated static func == (lhs: FeedEntriesListView, rhs: FeedEntriesListView) -> Bool {
        lhs.state.hasSameList(as: rhs.state)
            && lhs.bookmarkedEntryIDs == rhs.bookmarkedEntryIDs
            && lhs.referenceDate == rhs.referenceDate
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("FeedEntriesListView")
        VStack(alignment: .leading, spacing: 10) {
            // Open decision alert banner for this Space (blocked-pane prompts are pinned above the feed)
            if state.openDecisionCount > 0 {
                Button {
                    actions.openDecisions()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "bell.badge.fill")
                            .foregroundStyle(palette.accent)
                        Text("\(state.openDecisionCount) open decision\(state.openDecisionCount == 1 ? "" : "s") waiting in \(state.label)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.inkSecondary)
                    }
                    .padding(12)
                    .background(palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.accent.opacity(0.35), lineWidth: 1)
                    )
                }
                .buttonStyle(ScalePressButtonStyle())
            }

            // Space summary + live checklist card
            if !state.summary.isEmpty || !state.checklist.isEmpty {
                SpaceSummaryCard(
                    summary: state.summary,
                    checklist: state.checklist
                )
                .equatable()
            }

            // Inline clickable artifact strip
            if !state.artifacts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(state.artifacts.prefix(6)) { art in
                            Button {
                                DeskHaptics.light()
                                actions.openArtifact(art)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: iconForArtifact(art.kind))
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(palette.accent)
                                    Text(art.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                    if art.local {
                                        Image(systemName: "lock.fill")
                                            .font(.system(size: 10))
                                            .foregroundStyle(palette.inkTertiary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                }
            }

            // Conversation stream (consecutive `.activity` runs consolidated into quiet rows)
            if state.showsEmptyPlaceholder {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 26))
                        .foregroundStyle(palette.inkTertiary)
                    Text("No recent messages in \(state.label)")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                    Text("Message below, open Terminal, or tap the mic button.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            } else {
                // The oldest rows report their position so a scrolled-up reader keeps
                // their place when rows above change (JND-120). A row that becomes one
                // of them is rebuilt once, at the top of the history.
                ForEach(state.entries.prefix(FeedReadingAnchor.probeRowCount)) { entry in
                    feedRow(entry)
                        .modifier(FeedReadingProbe(rowID: entry.id, scrollController: scrollController))
                }
                ForEach(state.entries.dropFirst(FeedReadingAnchor.probeRowCount)) { entry in
                    feedRow(entry)
                }
            }
        }
    }

    @ViewBuilder
    private func feedRow(_ entry: FeedDisplayEntry) -> some View {
        switch entry {
        case .message(let item):
            FeedBubbleView(
                item: item,
                isStreaming: entry.id == state.streamingEntryID,
                isBookmarked: bookmarkedEntryIDs.contains(entry.id),
                referenceDate: referenceDate,
                onContextAction: { action in
                    actions.handleItemAction(
                        action,
                        spaceKey: state.spaceKey,
                        rowSpaceIsPrivateLocal: state.isPrivateLocal,
                        item: item,
                        entryId: entry.id
                    )
                }
            )
            .equatable()
        case .activityGroup(let group):
            let stepBookmarks: Set<String> = bookmarkedEntryIDs.isEmpty
                ? []
                : Set(group.items.compactMap { step in
                    let id = "step:\(step.id)"
                    return bookmarkedEntryIDs.contains(id) ? id : nil
                })
            FeedActivityGroupRow(
                group: group,
                isBookmarked: bookmarkedEntryIDs.contains(group.id),
                bookmarkedStepIDs: stepBookmarks,
                referenceDate: referenceDate,
                onGroupAction: { action in
                    actions.handleGroupAction(
                        action,
                        spaceKey: state.spaceKey,
                        rowSpaceIsPrivateLocal: state.isPrivateLocal,
                        group: group
                    )
                },
                onStepAction: { step, action in
                    actions.handleItemAction(
                        action,
                        spaceKey: state.spaceKey,
                        rowSpaceIsPrivateLocal: state.isPrivateLocal,
                        item: step,
                        entryId: "step:\(step.id)"
                    )
                }
            )
            .equatable()
        case .turnReceipt(let item, let receipt):
            TurnReceiptCardView(item: item, receipt: receipt)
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

/// Prompts queued behind the running turn. Its own view because it needs the whole `Space`, which changes
/// with every update.
private struct FeedQueuedPromptsSection: View {
    let store: DeskStore
    let isActive: Bool
    @Binding var editing: EditQueuedPromptPayload?
    @State private var hiddenQueue = HiddenContentCache<(space: Space, prompts: [QueuedPromptItem])?>()

    var body: some View {
        let queue = hiddenQueue.content(isShown: isActive, store: store) {
            guard let slice = store.currentFeedSlice,
                  !slice.queuedPrompts.isEmpty,
                  let space = slice.space
            else { return nil }
            return (space: space, prompts: slice.queuedPrompts)
        }
        if let (space, prompts) = queue {
            QueuedPromptsStripView(
                space: space,
                prompts: prompts,
                onEdit: { item in
                    editing = EditQueuedPromptPayload(space: space, item: item)
                },
                onCancel: { item in
                    Task { _ = await store.deleteQueuedPrompt(space: space, item: item) }
                }
            )
        }
    }
}

/// The voice warning, the Live Voice pill and the text composer. It alone reads the draft, the composer's
/// focus and the voice state, so typing re-runs this view and not the conversation above it.
private struct FeedComposerSection: View {
    let store: DeskStore
    let isActive: Bool
    let scrollController: FeedScrollController
    let runtimeCache: FeedTabRuntimeCache

    @Environment(\.deskPalette) private var palette
    @State private var hiddenInputs = HiddenContentCache<FeedComposerInputs>()
    @State private var isSending = false
    @State private var voiceEligibilityWarning: VoiceEligibility?
    @FocusState private var composerFocused: Bool

    var body: some View {
        let _ = DeskBodyRunCounter.tick("FeedComposerSection")
        let inputs = hiddenInputs.content(isShown: isActive, store: store) {
            FeedComposerInputs(store: store)
        }
        VStack(spacing: 0) {
            // Compact Live Voice pill sits cleanly above the composer only when active or confirming.
            // Zero chrome when Live Voice is idle; composer remains 1-tap accessible for typing & pasting.
            if let warning = voiceEligibilityWarning {
                VoiceEligibilityWarningCard(
                    eligibility: warning,
                    fallback: VoiceEligibilityResolver.bestFallbackSpace(
                        from: store.snapshot.spaces,
                        focusedSpaceKey: store.selectedSpaceKey,
                        excluding: inputs.spaceKey
                    ),
                    onSwitch: { space in
                        voiceEligibilityWarning = nil
                        store.selectSpace(space)
                    },
                    onDismiss: { voiceEligibilityWarning = nil }
                )
            }
            if isActive {
                VoiceDockView(
                    store: store,
                    presentation: .compactAboveComposer,
                    isComposerFocused: composerFocused
                )
            }

            // Text & paste composer stays accessible even during active Live Voice without interrupting the call.
            composerBar(inputs)
                .disabled(!isActive)
        }
        .onChange(of: isActive) { _, active in
            if !active {
                composerFocused = false
            }
        }
        .onChange(of: composerFocused) { _, focused in
            runtimeCache.isComposerFocused = focused
        }
        .onChange(of: inputs.spaceKey) { _, _ in
            voiceEligibilityWarning = nil
        }
    }

    private func composerBar(_ inputs: FeedComposerInputs) -> some View {
        let isPrivateLocal = inputs.isPrivateLocal
        let isBusyTarget = inputs.isBusyTarget
        let spaceLabel = inputs.spaceLabel
        let spaceKey = inputs.spaceKey
        let isVoiceOpen = inputs.isVoiceOpen
        let action = FeedComposerPolicy.primaryAction(
            draftText: inputs.draft,
            isSending: isSending,
            isBusyTarget: isBusyTarget,
            isVoiceOpen: isVoiceOpen,
            isTargetPrivateLocal: isPrivateLocal,
            voiceEligibility: inputs.voiceEligibility
        )
        let placeholder = FeedComposerPolicy.placeholder(
            spaceLabel: spaceLabel,
            isBusyTarget: isBusyTarget,
            isVoiceOpen: isVoiceOpen,
            voiceTargetSpaceKey: inputs.voiceTargetSpaceKey,
            viewedSpaceKey: spaceKey,
            compact: false
        )
        let maxLines = FeedComposerPolicy.maxVisibleLines(isVoiceOpen: isVoiceOpen)

        return HStack(alignment: .bottom, spacing: 8) {
            TextField(
                placeholder,
                text: Binding(
                    get: { store.composerDraft(for: spaceKey) },
                    set: { store.setComposerDraft($0, for: spaceKey) }
                ),
                axis: .vertical
            )
            .focused($composerFocused)
            .lineLimit(1...maxLines)
            .font(.system(size: 14.5))
            .foregroundStyle(palette.inkPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        composerFocused
                            ? (isBusyTarget ? palette.accent.opacity(0.55) : palette.hairlineStrong)
                            : (isBusyTarget ? palette.accent.opacity(0.32) : palette.hairline),
                        lineWidth: 1
                    )
            )

            // Contextual Action Button (driven by FeedComposerPolicy):
            // - Working/Blocked + draft -> Queue pill (tap queues; long-press menu offers Queue vs Steer now)
            // - Idle + draft -> Send (arrow.up) — sends without interrupting Live Voice
            // - Empty + Live Voice open -> disabled Send icon (zero accidental hang-ups)
            // - Empty + Live Voice idle -> Live Voice (mic) or disabled lock cue on `local: true` Spaces
            if action == .queueOrSteer || (action == .sending && isBusyTarget) {
                Button {
                    Task { await submitBusyDraft(mode: .queue) }
                } label: {
                    HStack(spacing: 5) {
                        if action == .sending {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.black)
                        } else {
                            Image(systemName: "text.badge.plus")
                                .font(.system(size: 13, weight: .bold))
                            Text("Queue")
                                .font(.system(size: 12.5, weight: .bold))
                        }
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(palette.accent, in: Capsule())
                }
                .buttonStyle(ScalePressButtonStyle())
                .disabled(action.isDisabled)
                .contextMenu {
                    Button {
                        Task { await submitBusyDraft(mode: .queue) }
                    } label: {
                        Label("Queue for after turn", systemImage: "text.badge.plus")
                    }
                    Button {
                        Task { await submitBusyDraft(mode: .steer) }
                    } label: {
                        Label("Steer now", systemImage: "bolt.fill")
                    }
                }
                .accessibilityLabel(FeedComposerPolicy.accessibilityLabel(for: action, spaceLabel: spaceLabel))
            } else {
                Button {
                    switch action {
                    case .send:
                        Task { await sendDraft() }
                    case .startVoice:
                        guard !isPrivateLocal, !store.voice.isOpen else { return }
                        dismissKeyboard()
                        DeskHaptics.medium()
                        Task { await store.voice.start(space: store.currentFeedSlice?.space ?? store.currentSpace) }
                    case .voiceBlockedUnsupported:
                        voiceEligibilityWarning = inputs.voiceEligibility
                    case .sending, .queueOrSteer, .voiceBlockedLocal, .sendDisabledWhileVoiceActive:
                        break
                    }
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        Group {
                            switch action {
                            case .sending:
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.black)
                            case .send, .queueOrSteer:
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(.black)
                                    .contentTransition(.symbolEffect(.replace))
                            case .sendDisabledWhileVoiceActive:
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundStyle(palette.inkTertiary)
                                    .contentTransition(.symbolEffect(.replace))
                            case .voiceBlockedLocal:
                                Image(systemName: "mic.slash.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.inkTertiary)
                                    .contentTransition(.symbolEffect(.replace))
                            case .voiceBlockedUnsupported:
                                Image(systemName: "mic.slash.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(palette.inkSecondary)
                            case .startVoice:
                                Image(systemName: "mic.fill")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(
                            composerActionBackground(action: action),
                            in: Circle()
                        )
                        .overlay(
                            Circle().strokeBorder(
                                (action == .voiceBlockedLocal || action == .voiceBlockedUnsupported || action == .sendDisabledWhileVoiceActive)
                                    ? palette.hairlineStrong
                                    : Color.clear,
                                lineWidth: 1
                            )
                        )

                        if action == .voiceBlockedLocal {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(palette.accent)
                                .frame(width: 15, height: 15)
                                .background(palette.surface, in: Circle())
                                .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 0.75))
                                .offset(x: 2, y: 2)
                        }
                    }
                }
                .buttonStyle(ScalePressButtonStyle())
                .disabled(action.isDisabled)
                .accessibilityLabel(FeedComposerPolicy.accessibilityLabel(for: action, spaceLabel: spaceLabel))
                .animation(.easeOut(duration: 0.16), value: action)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.canvas)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private func submitBusyDraft(mode: QueuedPromptMode) async {
        guard isActive, !isSending else { return }
        guard let targetSpace = store.currentFeedSlice?.space else { return }
        let targetKey = targetSpace.spaceKey
        guard let rawText = store.takeComposerDraftForSend(spaceKey: targetKey) else { return }

        DeskHaptics.light()

        isSending = true
        defer { isSending = false }
        let ok = await store.queueOrSteerPrompt(text: rawText, mode: mode)
        if ok {
            DeskHaptics.success()
        } else {
            DeskHaptics.warning()
            store.restoreFailedComposerDraft(rawText, for: targetKey)
        }
    }

    private func composerActionBackground(action: FeedComposerAction) -> Color {
        switch action {
        case .sending, .send, .queueOrSteer:
            return palette.accent
        case .startVoice:
            return palette.voiceActive
        case .voiceBlockedLocal, .voiceBlockedUnsupported, .sendDisabledWhileVoiceActive:
            return palette.surfaceMuted
        }
    }

    private func sendDraft() async {
        guard isActive, !isSending else { return }
        guard let targetSpace = store.currentFeedSlice?.space else { return }
        let targetKey = targetSpace.spaceKey
        guard let rawText = store.takeComposerDraftForSend(spaceKey: targetKey) else { return }

        // Draft already cleared optimistically as the bubble enters the feed; restore cleanly on failure.
        scrollController.userSubmittedPrompt()
        DeskHaptics.light()

        isSending = true
        defer { isSending = false }
        let ok = await store.sendPrompt(text: rawText)
        if !ok {
            scrollController.clearPendingScrollIfUnused()
            DeskHaptics.warning()
            store.restoreFailedComposerDraft(rawText, for: targetKey)
        }
    }
}

private struct VoiceEligibilityWarningCard: View {
    let eligibility: VoiceEligibility
    let fallback: Space?
    let onSwitch: (Space) -> Void
    let onDismiss: () -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "mic.slash.fill")
                .foregroundStyle(palette.blocked)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(eligibility.headline)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.inkPrimary)
                Text(eligibility.explanation)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let fallback {
                    Button {
                        onSwitch(fallback)
                    } label: {
                        Label("Switch to \(fallback.label)", systemImage: "arrow.right.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(palette.voiceActive, in: Capsule())
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Live Voice warning")
        }
        .padding(12)
        .background(palette.blocked.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.blocked.opacity(0.35), lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }
}

/// Isolates bookmark observation strictly to `store.bookmarksRevision` so snapshot changes never
/// invalidate the active Space's feed rows.
private struct FeedBookmarkObserver: View {
    let store: DeskStore
    let spaceKey: String
    @Binding var bookmarkedEntryIDs: Set<String>

    var body: some View {
        let currentIDs = store.bookmarkedEntryIDs(for: spaceKey)
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: currentIDs, initial: true) { _, next in
                if bookmarkedEntryIDs != next {
                    bookmarkedEntryIDs = next
                }
            }
    }
}

private enum FeedBlockContextAction {
    case copyOutput
    case copyCommandAndOutput
    case toggleBookmark
    case sendToSpace
    case shareMarkdown
}

private struct SpaceSummaryCard: View, Equatable {
    let summary: String
    let checklist: [ChecklistItem]
    @Environment(\.deskPalette) private var palette
    @State private var expanded = false

    nonisolated static func == (lhs: SpaceSummaryCard, rhs: SpaceSummaryCard) -> Bool {
        lhs.summary == rhs.summary && lhs.checklist == rhs.checklist
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(summary.isEmpty ? "Live Checklist" : summary)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(expanded ? nil : 2)
                Spacer(minLength: 4)
                if !checklist.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() }
                    } label: {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.inkSecondary)
                            .frame(width: 24, height: 24)
                    }
                }
            }

            if expanded && !checklist.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(checklist) { item in
                        HStack(alignment: .top, spacing: 7) {
                            Image(systemName: icon(for: item.status))
                                .font(.system(size: 12))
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
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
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

struct PermissionAlertCard: View {
    let prompt: PermissionPrompt
    var showSpaceBadge: Bool = false
    var compact: Bool = false
    var showAgentOptionButtons: Bool = true
    var onSelectSpace: (() -> Void)? = nil
    let onRespond: (String) async -> Bool
    var onSelectOption: ((PromptOption) async -> Bool)? = nil
    let onOpenTerminal: () -> Void
    @Environment(\.deskPalette) private var palette
    @State private var customReply = ""
    @State private var showOtherInput = false
    @State private var isResponding = false

    private var statusTitle: String {
        prompt.kind == .approval ? "Approval Waiting" : "Input Waiting"
    }

    private var usesStructuredOptions: Bool {
        showAgentOptionButtons && !prompt.resolvedOptions.isEmpty && onSelectOption != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            if showSpaceBadge {
                HStack(spacing: 6) {
                    if let onSelectSpace {
                        Button {
                            onSelectSpace()
                        } label: {
                            spaceBadgePill
                        }
                        .buttonStyle(.plain)
                    } else {
                        spaceBadgePill
                    }

                    if prompt.local {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.inkTertiary)
                    }

                    Spacer(minLength: 4)

                    if compact {
                        Button {
                            onOpenTerminal()
                        } label: {
                            Image(systemName: "terminal")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.inkSecondary)
                                .frame(width: 26, height: 24)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: 1)
                                )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityLabel("Open Terminal for \(prompt.spaceLabel)")
                    }

                    Text(prompt.agent.rawValue.uppercased())
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }

                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.blocked)
                    Text("\(statusTitle) • \(prompt.paneId)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.blocked)
                        .lineLimit(1)
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .foregroundStyle(palette.blocked)
                    Text("\(statusTitle) • \(prompt.paneId)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(palette.blocked)
                    if prompt.local {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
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
            }

            Text(prompt.promptText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(compact ? 6 : 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(palette.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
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
                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                    .foregroundStyle(option.selected == true ? .black : palette.accent)
                                    .frame(minWidth: 26, minHeight: 26)
                                    .background(
                                        option.selected == true ? palette.accent : palette.accent.opacity(0.16),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    )

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label)
                                        .font(.system(size: 13.5, weight: .semibold))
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
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(palette.inkTertiary)
                                }
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        option.selected == true ? palette.accent.opacity(0.6) : palette.hairlineStrong,
                                        lineWidth: 1
                                    )
                            )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(isResponding)
                    }

                    HStack(spacing: 8) {
                        if prompt.supportsOtherReply {
                            Button {
                                DeskHaptics.light()
                                withAnimation(.easeOut(duration: 0.16)) {
                                    showOtherInput.toggle()
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "keyboard")
                                        .font(.system(size: 11.5, weight: .semibold))
                                    Text("Other")
                                        .font(.system(size: 12.5, weight: .semibold))
                                }
                                .foregroundStyle(palette.inkPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(showOtherInput ? palette.accent.opacity(0.55) : palette.hairlineStrong, lineWidth: 1)
                                )
                            }
                            .buttonStyle(ScalePressButtonStyle())
                            .disabled(isResponding)
                        }

                        Spacer(minLength: 4)

                        if !compact {
                            Button {
                                onOpenTerminal()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "terminal")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text("Terminal")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .foregroundStyle(palette.inkSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 8)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: 1)
                                )
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                }
                .opacity(isResponding ? 0.55 : 1.0)
            } else if prompt.kind == .approval || !compact {
                HStack(spacing: compact ? 6 : 7) {
                    if prompt.kind == .approval {
                        Button {
                            submit("allow_once")
                        } label: {
                            Text(isResponding ? "Sending..." : "Allow Once")
                                .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .foregroundStyle(.black)
                                .padding(.horizontal, compact ? 9 : 11)
                                .padding(.vertical, 7)
                                .background(palette.working, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(isResponding)

                        Button {
                            submit("allow_always")
                        } label: {
                            Text("Always")
                                .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                                .lineLimit(1)
                                .foregroundStyle(palette.inkPrimary)
                                .padding(.horizontal, compact ? 9 : 10)
                                .padding(.vertical, 7)
                                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                                )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(isResponding)

                        Button {
                            submit("deny")
                        } label: {
                            Text("Deny")
                                .font(.system(size: compact ? 11.5 : 12, weight: .semibold))
                                .lineLimit(1)
                                .foregroundStyle(palette.blocked)
                                .padding(.horizontal, compact ? 9 : 10)
                                .padding(.vertical, 7)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(palette.blocked.opacity(0.35), lineWidth: 1)
                                )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(isResponding)
                    }

                    Spacer(minLength: 2)

                    if !compact {
                        Button {
                            onOpenTerminal()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "terminal")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Terminal")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(palette.inkSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .opacity(isResponding ? 0.55 : 1.0)
            }

            if !usesStructuredOptions || showOtherInput {
                HStack(spacing: 7) {
                    TextField(usesStructuredOptions ? "Type custom reply..." : "Custom reply or choice (1, 2, 3)...", text: $customReply)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 1)
                        )
                        .disabled(isResponding)
                        .onSubmit {
                            submitCustom()
                        }

                    Button("Send") {
                        submitCustom()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.inkTertiary : .black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.surfaceMuted : palette.accent,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .buttonStyle(ScalePressButtonStyle())
                    .disabled(isResponding || customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .opacity(isResponding ? 0.55 : 1.0)
            }
        }
        .padding(12)
        .background(palette.blocked.opacity(0.11), in: RoundedRectangle(cornerRadius: compact ? 13 : 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 13 : 14, style: .continuous)
                .strokeBorder(palette.blocked.opacity(0.4), lineWidth: 1)
        )
    }

    private var spaceBadgePill: some View {
        Text(prompt.spaceLabel)
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(palette.blocked, in: Capsule())
            .lineLimit(1)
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

private enum FeedLiveStatusMode: Equatable {
    case sending(spaceLabel: String)
    case waitingForReply(spaceLabel: String)
    case working(phaseText: String)

    /// Nil when no turn is running and nothing was just sent.
    init?(_ state: FeedRenderState) {
        if state.isActivelyWorking {
            self = .working(phaseText: state.workingPhaseText)
        } else if let latestPending = state.optimisticSends.last {
            switch latestPending.phase {
            case .sending:
                self = .sending(spaceLabel: state.label)
            case .delivered:
                self = .waitingForReply(spaceLabel: state.label)
            }
        } else {
            return nil
        }
    }
}

/// Immediate right-aligned user bubble shown on Send before `desk-v2`'s transcript poll adds the real item.
private struct FeedOptimisticBubbleView: View {
    let send: OptimisticFeedSend
    var referenceDate: Date = Date()
    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var borderPulse = false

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
                deliveryStatusChip
            }

            VStack(alignment: .leading, spacing: 6) {
                RichMarkdownView(text: send.text)
                    .equatable()
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(
                palette.accent.opacity(send.phase == .sending ? 0.11 : 0.14),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        palette.accent.opacity(
                            send.phase == .sending
                                ? (borderPulse ? 0.56 : 0.24)
                                : 0.34
                        ),
                        lineWidth: 1
                    )
                    .animation(
                        (!reduceMotion && send.phase == .sending)
                            ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true)
                            : .easeOut(duration: 0.2),
                        value: borderPulse
                    )
            )
            .opacity(send.phase == .sending ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.22), value: send.phase)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .opacity(appeared ? 1 : 0)
        .offset(y: (appeared || reduceMotion) ? 0 : 10)
        .scaleEffect((appeared || reduceMotion) ? 1.0 : 0.97, anchor: .bottomTrailing)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                    appeared = true
                }
                if send.phase == .sending {
                    borderPulse = true
                }
            }
        }
        .onChange(of: send.phase) { _, next in
            if next != .sending {
                borderPulse = false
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
                Circle()
                    .fill(palette.accent)
                    .frame(width: 5, height: 5)
                    .opacity(borderPulse ? 1.0 : 0.35)
                    .animation(
                        (!reduceMotion && send.phase == .sending)
                            ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true)
                            : .easeOut(duration: 0.2),
                        value: borderPulse
                    )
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
private struct FeedLiveStatusCard: View {
    let mode: FeedLiveStatusMode
    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility
    @State private var appeared = false
    @State private var shimmerSweep = false
    @State private var isScrolledIntoView = true

    /// D-09: the dots, border pulse and shimmer run only while the Feed tab shows, the card is scrolled
    /// into view, the app is visible and Reduce Motion is off. Otherwise the animated views are removed
    /// (which really stops them) and the static card shows.
    private var shouldAnimate: Bool {
        isScrolledIntoView && surfaceVisibility.allowsRepeatingAnimation(reduceMotion: reduceMotion)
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

    private var showsShimmer: Bool {
        switch mode {
        case .sending, .waitingForReply:
            return shouldAnimate
        case .working:
            return false
        }
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("FeedLiveStatusCard")
        HStack(spacing: 11) {
            animatedDotsGlyph
                .frame(width: 24, height: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(eyebrowText)
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(accentColor)

                Text(detailText)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(accentColor.opacity(palette.isDark ? 0.10 : 0.08))
                .overlay {
                    if showsShimmer {
                        GeometryReader { geo in
                            let bandWidth = max(64, geo.size.width * 0.42)
                            LinearGradient(
                                colors: [.clear, accentColor.opacity(palette.isDark ? 0.18 : 0.14), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: bandWidth)
                            .offset(x: shimmerSweep ? geo.size.width : -bandWidth)
                            .animation(
                                .linear(duration: 1.55).repeatForever(autoreverses: false),
                                value: shimmerSweep
                            )
                            .onAppear {
                                shimmerSweep = false
                                Task { @MainActor in
                                    await Task.yield()
                                    shimmerSweep = true
                                }
                            }
                            .onDisappear {
                                shimmerSweep = false
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .allowsHitTesting(false)
                    }
                }
        }
        .overlay {
            if shouldAnimate {
                DeskRepeatingPulse(animation: .easeInOut(duration: 1.15).repeatForever(autoreverses: true)) { pulse in
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(accentColor.opacity(pulse ? 0.56 : 0.28), lineWidth: 1)
                }
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(accentColor.opacity(0.28), lineWidth: 1)
            }
        }
        .animation(.easeInOut(duration: 0.24), value: mode)
        .opacity(appeared ? 1 : 0)
        .offset(y: (appeared || reduceMotion) ? 0 : 8)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    appeared = true
                }
            }
        }
        .onChange(of: shouldAnimate) { _, active in
            if !active {
                shimmerSweep = false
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
                .frame(width: 9, height: 9)
        } else {
            HStack(spacing: 3.5) {
                ForEach(0..<3, id: \.self) { index in
                    DeskRepeatingPulse(
                        animation: .easeInOut(duration: 0.6)
                            .repeatForever(autoreverses: true)
                            .delay(Double(index) * 0.16)
                    ) { pulse in
                        Circle()
                            .fill(accentColor)
                            .frame(width: 5.5, height: 5.5)
                            .opacity(pulse ? 1.0 : 0.35)
                            .offset(y: pulse ? -3.0 : 1.0)
                    }
                }
            }
        }
    }
}

/// Compact, quiet status row for a consolidated run of `.activity` tool calls (tappable to expand).
private struct FeedActivityGroupRow: View, Equatable {
    let group: FeedActivityGroup
    let isBookmarked: Bool
    let bookmarkedStepIDs: Set<String>
    let referenceDate: Date
    let onGroupAction: @MainActor (FeedBlockContextAction) -> Void
    let onStepAction: @MainActor (FeedItem, FeedBlockContextAction) -> Void
    @Environment(\.deskPalette) private var palette
    @State private var expanded = false

    nonisolated static func == (lhs: FeedActivityGroupRow, rhs: FeedActivityGroupRow) -> Bool {
        lhs.group == rhs.group
            && lhs.isBookmarked == rhs.isBookmarked
            && lhs.bookmarkedStepIDs == rhs.bookmarkedStepIDs
            && lhs.referenceDate == rhs.referenceDate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if group.isExpandable {
                Button {
                    DeskHaptics.light()
                    withAnimation(.easeOut(duration: 0.16)) {
                        expanded.toggle()
                    }
                } label: {
                    headerRow(expandable: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6.5)
                        .background(
                            expanded ? palette.surface : palette.surface.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(expanded ? palette.hairline : palette.hairline.opacity(0.6), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Collapse activity steps" : "Expand \(group.count) activity steps")

                if expanded {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(group.items) { step in
                            let stepEntryID = "step:\(step.id)"
                            let stepBookmarked = bookmarkedStepIDs.contains(stepEntryID)
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(palette.inkTertiary.opacity(0.75))
                                    .frame(width: 4, height: 4)
                                    .padding(.top, 6)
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
                                }
                            }
                            .contentShape(Rectangle())
                            .contextMenu {
                                feedBlockContextMenuButtons(isBookmarked: stepBookmarked) { action in
                                    onStepAction(step, action)
                                }
                            }
                        }
                    }
                    .padding(.leading, 11)
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)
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
            feedBlockContextMenuButtons(isBookmarked: isBookmarked, onAction: onGroupAction)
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
            }
        }
    }
}

@MainActor
@ViewBuilder
private func feedBlockContextMenuButtons(
    isBookmarked: Bool,
    onAction: @MainActor @escaping (FeedBlockContextAction) -> Void
) -> some View {
    Button {
        onAction(.copyOutput)
    } label: {
        Label("Copy output", systemImage: "doc.on.doc")
    }

    Button {
        onAction(.copyCommandAndOutput)
    } label: {
        Label("Copy command & output", systemImage: "terminal")
    }

    Button {
        onAction(.toggleBookmark)
    } label: {
        Label(isBookmarked ? "Remove bookmark" : "Bookmark", systemImage: isBookmarked ? "bookmark.slash" : "bookmark")
    }

    Button {
        onAction(.sendToSpace)
    } label: {
        Label("Send to Space...", systemImage: "paperplane")
    }

    Button {
        onAction(.shareMarkdown)
    } label: {
        Label("Share as Markdown", systemImage: "square.and.arrow.up")
    }
}

private struct FeedBubbleView: View, Equatable {
    let item: FeedItem
    let isStreaming: Bool
    let isBookmarked: Bool
    let referenceDate: Date
    let onContextAction: @MainActor (FeedBlockContextAction) -> Void
    @Environment(\.deskPalette) private var palette

    nonisolated static func == (lhs: FeedBubbleView, rhs: FeedBubbleView) -> Bool {
        lhs.isStreaming == rhs.isStreaming
            && lhs.item == rhs.item
            && lhs.isBookmarked == rhs.isBookmarked
            && lhs.referenceDate == rhs.referenceDate
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("FeedBubbleView")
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
                }
                Button {
                    onContextAction(.copyOutput)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy message")
                Menu {
                    feedBlockContextMenuButtons(isBookmarked: isBookmarked, onAction: onContextAction)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("More message actions")
                if item.role != .user { Spacer() }
            }

            VStack(alignment: .leading, spacing: 6) {
                RichMarkdownView(text: item.text, isStreaming: isStreaming, isLocal: item.local)
                    .equatable()
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(bubbleBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(bubbleBorder, lineWidth: 1)
            )
            .frame(maxWidth: .infinity, alignment: item.role == .user ? .trailing : .leading)
        }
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
        case .user: return palette.accent.opacity(0.14)
        case .assistant: return palette.surface
        case .system, .activity: return palette.surfaceElevated.opacity(0.65)
        }
    }

    private var bubbleBorder: Color {
        item.role == .user ? palette.accent.opacity(0.32) : palette.hairline
    }
}

struct InlineMarkdownCacheKey: Hashable, Sendable {
    let text: String
    let isDark: Bool
}

enum IOSInlineMarkdownCache {
    static let shared = BoundedLRUCache<InlineMarkdownCacheKey, AttributedString>(
        maxEntries: 1024,
        maxTotalCost: 4 * 1024 * 1024
    )

    static func attributedString(for content: String, palette: DeskPalette) -> AttributedString {
        let key = InlineMarkdownCacheKey(text: content, isDark: palette.isDark)
        let byteCost = max(1, content.utf8.count)
        return shared.getOrInsert(key, cost: byteCost) {
            makeAttributedString(for: content, palette: palette)
        }
    }

    /// Styles `content` without touching the cache. The streaming reply's open tail uses this: its
    /// text changes on every update, so caching it would only evict settled rows (JND-113).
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

    /// Uncached styled text of each inline piece of `block`, in `MarkdownBlock.revealPieceLengths`
    /// order (heading or paragraph: one; list: one per item; other blocks: none).
    static func makeStyledPieces(for block: MarkdownBlock, palette: DeskPalette) -> [AttributedString] {
        switch block {
        case .heading(_, let text), .paragraph(let text):
            return [makeAttributedString(for: text, palette: palette)]
        case .list(let items):
            return items.map { makeAttributedString(for: $0.text, palette: palette) }
        case .codeBlock, .blockquote, .thematicBreak:
            return []
        }
    }
}

/// Renders block-level and inline Markdown cleanly in SF Pro with dedicated SF Mono code cards.
///
/// A settled row reads its blocks from the shared `MarkdownBlockCache` synchronously. The live row
/// (`isStreaming`: the reply an agent is streaming) gets them from a `StreamingMarkdownRenderer`,
/// which parses only the open tail, off the main actor, and never caches intermediate texts. Each
/// block is its own `Equatable` view, so blocks that did not change are not rebuilt, and only the
/// open tail's last blocks reveal new text over ~150 ms (JND-113).
struct RichMarkdownView: View, Equatable {
    let text: String
    var isStreaming: Bool = false
    var isLocal: Bool = false
    @Environment(\.deskPalette) private var palette
    @State private var renderer = StreamingMarkdownRenderer()

    nonisolated static func == (lhs: RichMarkdownView, rhs: RichMarkdownView) -> Bool {
        lhs.isStreaming == rhs.isStreaming && lhs.text == rhs.text
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("RichMarkdownView")
        if !isStreaming {
            IOSSelectableRichTextView(
                text: text,
                isLocal: isLocal,
                fontSize: 14,
                foregroundColor: UIColor(palette.inkPrimary),
                linkColor: UIColor(palette.accent)
            )
                .fixedSize(horizontal: false, vertical: true)
        } else {
        let frame = isStreaming
            ? renderer.liveFrame(for: text)
            : StreamingMarkdownFrame(blocks: renderer.settledBlocks(for: text), reveal: nil)
        // New live text reaches the renderer through `liveFrame(for:)` itself, so nothing here
        // depends on which branch below is showing.
        if frame.blocks.isEmpty {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                Text(trimmed)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.inkPrimary)
                    .textSelection(.enabled)
            }
        } else {
            RichMarkdownBlocksView(blocks: frame.blocks, isQuoted: false, reveal: frame.reveal)
                .equatable()
        }
        }
    }
}

private struct RichMarkdownBlocksView: View, Equatable {
    let blocks: [MarkdownBlock]
    let isQuoted: Bool
    var reveal: MarkdownStreamRevealState? = nil

    nonisolated static func == (lhs: RichMarkdownBlocksView, rhs: RichMarkdownBlocksView) -> Bool {
        lhs.isQuoted == rhs.isQuoted
            && lhs.reveal == rhs.reveal
            && lhs.blocks == rhs.blocks
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("RichMarkdownBlocksView")
        VStack(alignment: .leading, spacing: isQuoted ? 6 : 8) {
            // Identity is the block's index within this message (the row is keyed by entry id), so
            // a settled block keeps its view and, being Equatable, is skipped when unchanged.
            ForEach(blocks.indices, id: \.self) { index in
                MarkdownBlockView(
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
/// they stay equal; the streaming reply's last blocks hand off to `MarkdownRevealingBlock`.
private struct MarkdownBlockView: View, Equatable {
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
        let _ = DeskBodyRunCounter.tick("MarkdownBlockView")
        if let reveal {
            MarkdownRevealingBlock(block: block, isFirst: isFirst, isQuoted: isQuoted, reveal: reveal)
        } else {
            MarkdownBlockContent(block: block, isFirst: isFirst, isQuoted: isQuoted, styledPieces: nil, revealFrame: nil)
        }
    }
}

/// The small leaf that reveals newly arrived text of the streaming reply over ~150 ms. Only this
/// view's `TimelineView` content re-renders at frame rate while a reveal runs, and it only changes
/// which glyphs are drawn (`MarkdownRevealTextRenderer`), never the layout, so the row's height
/// changes once per update exactly as before and scroll-follow sees the same geometry changes.
/// Reduce Motion shows new text at once. The timing lives in DeskCore (`MarkdownBlockReveal`).
private struct MarkdownRevealingBlock: View {
    let block: MarkdownBlock
    let isFirst: Bool
    let isQuoted: Bool
    let reveal: MarkdownBlockReveal
    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Bumped when the reveal ends so the timeline pauses.
    @State private var settleTick: UInt = 0

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MarkdownRevealingBlock")
        let _ = settleTick
        // Styled once per update, outside the timeline, and never cached (the text keeps changing).
        let pieces = IOSInlineMarkdownCache.makeStyledPieces(for: block, palette: palette)
        let isAnimating = !reduceMotion && reveal.isAnimating(at: Date().timeIntervalSinceReferenceDate)
        TimelineView(.animation(minimumInterval: nil, paused: !isAnimating)) { context in
            let visibleUnits: Int? = isAnimating
                ? reveal.visibleUnits(at: context.date.timeIntervalSinceReferenceDate)
                : nil
            MarkdownBlockContent(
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
}

/// Draws only the first `visibleGlyphs` glyphs of a `Text`, fading the next two in, for the
/// streamed-text reveal. Layout is untouched, so the reveal never changes size or line wrapping.
private struct MarkdownRevealTextRenderer: TextRenderer {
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

/// Draws one Markdown block. `styledPieces` (live tail) replaces the inline cache lookups;
/// `revealFrame` (live tail) limits the drawn glyphs. Settled blocks pass `nil` for both.
private struct MarkdownBlockContent: View {
    let block: MarkdownBlock
    let isFirst: Bool
    let isQuoted: Bool
    let styledPieces: [AttributedString]?
    let revealFrame: MarkdownRevealFrame?
    @Environment(\.deskPalette) private var palette

    var body: some View {
        // Runs at frame rate only inside a revealing leaf's timeline; once per change otherwise.
        let _ = DeskBodyRunCounter.tick("MarkdownBlockContent")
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
                .font(.system(size: isQuoted ? 13.5 : 14))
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
                            .font(.system(size: isQuoted ? 13.5 : 14))
                            .lineSpacing(2)
                            .foregroundStyle(isQuoted ? palette.inkSecondary : palette.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(.leading, CGFloat(item.indentLevel) * 16)
                }
            }

        case .blockquote(let innerBlocks):
            AnyView(RichMarkdownBlocksView(blocks: innerBlocks, isQuoted: true).equatable())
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

        case .codeBlock(let lang, let code):
            IOSCodeBlockCard(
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
            text.textRenderer(MarkdownRevealTextRenderer(visibleGlyphs: revealFrame.visibleGlyphs(ofPiece: piece)))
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
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 12, alignment: .center)
            case 1:
                Text("◦")
                    .font(.system(size: 14, weight: .semibold))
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
                .font(.system(size: 13, weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(palette.accent)
                .frame(minWidth: 20, alignment: .trailing)
        }
    }

    private func inlineText(_ content: String, piece: Int) -> Text {
        if let styledPieces, styledPieces.indices.contains(piece) {
            return Text(styledPieces[piece])
        }
        return Text(IOSInlineMarkdownCache.attributedString(for: content, palette: palette))
    }

    private func headingFont(for level: Int) -> Font {
        switch level {
        case 1: return .system(size: 19, weight: .bold)
        case 2: return .system(size: 16.5, weight: .bold)
        case 3: return .system(size: 15, weight: .semibold)
        case 4: return .system(size: 14, weight: .semibold)
        default: return .system(size: 13, weight: .semibold)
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

private struct IOSCodeBlockCard: View {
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
                    UIPasteboard.general.string = code
                    DeskHaptics.light()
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
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var codeText: some View {
        if let visibleGlyphs {
            Text(code).textRenderer(MarkdownRevealTextRenderer(visibleGlyphs: visibleGlyphs))
        } else {
            Text(code)
        }
    }
}
