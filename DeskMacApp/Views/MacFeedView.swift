import AppKit
import DeskCore
import SwiftUI

struct MacFeedView: View {
    @Bindable var store: DeskStore
    let isActive: Bool
    let onOpenArtifact: (ArtifactPreview) -> Void
    let onOpenDecisions: () -> Void

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSending: Bool = false
    @State private var scrollFollow = FeedScrollFollowState()
    @State private var isUserScrollActive: Bool = false
    @State private var scrollTask: Task<Void, Never>?
    @State private var lastObservedSpaceKey: String?
    @State private var sendToSpacePayload: MacSendToSpacePayload?
    @State private var editQueuedPayload: MacEditQueuedPromptPayload?
    @State private var composerFocused: Bool = false
    @State private var composerHeight: CGFloat = 36

    private static let bottomAnchorID = "mac-feed-bottom-anchor"
    private static let liveStatusCardID = "mac-feed-live-status-card"

    private var space: Space? { store.currentSpace }
    private var activeSpaceKey: String { space?.spaceKey ?? FeedDraftStore.fallbackSpaceKey }
    private var currentDraftBinding: Binding<String> {
        let key = space?.spaceKey
        return Binding(
            get: { store.composerDraft(for: key) },
            set: { store.setComposerDraft($0, for: key) }
        )
    }
    private var currentDraftText: String {
        store.composerDraft(for: space?.spaceKey)
    }
    private var hasDraftText: Bool {
        !currentDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        let visibleItems: [FeedItem] = space.map {
            FeedDisplayGrouper.visibleItems(
                from: $0.feed,
                isSpaceLocked: false,
                canAccessLocalSpaces: true
            )
        } ?? []
        let entries = FeedDisplayGrouper.group(visibleItems, showTurnReceipts: store.showTurnReceipts)
        let optimisticSends: [OptimisticFeedSend] = store.optimisticSends(for: space)
        let queuedPrompts: [QueuedPromptItem] = space?.activeQueuedPrompts ?? []
        // Stable per-calendar-day reference so SwiftUI skips re-rendering unchanged bubbles on each poll tick.
        let renderNow = Calendar.current.startOfDay(for: Date())
        let isWorking = space?.isActivelyWorking == true
        let isBusyTarget = (space?.isActivelyWorking == true) || (space?.isBlocked == true)
        let workingPhaseText = space.map { FeedDisplayGrouper.activeWorkingPhaseText(space: $0, visibleItems: visibleItems) } ?? "Thinking..."
        let liveStatusMode: MacFeedLiveStatusMode? = {
            guard let space else { return nil }
            if isWorking {
                return .working(phaseText: workingPhaseText)
            }
            if let latestPending = optimisticSends.last {
                switch latestPending.phase {
                case .sending:
                    return .sending(spaceLabel: space.label)
                case .delivered:
                    return .waitingForReply(spaceLabel: space.label)
                }
            }
            return nil
        }()
        let lastItem = visibleItems.last
        let lastOptimistic = optimisticSends.last
        let tailSignature = FeedTailSignature(
            spaceKey: activeSpaceKey,
            count: visibleItems.count,
            lastItemID: lastItem?.id ?? "",
            lastTextLength: lastItem?.text.count ?? 0,
            optimisticCount: optimisticSends.count,
            lastOptimisticID: lastOptimistic?.id ?? "",
            lastOptimisticPhase: lastOptimistic?.phase,
            isWorking: isWorking
        )

        GeometryReader { containerGeo in
            let isCompactWidth = containerGeo.size.width < 480
            let dynamicMaxComposerHeight = CGFloat(
                FeedComposerPolicy.macMaxComposerHeight(
                    containerHeight: Double(containerGeo.size.height),
                    isVoiceOpen: store.voice.isOpen
                )
            )
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    ScrollView {
                        // Bounded feed (<=150 items from desk-v2): plain VStack prevents SwiftUI
                        // LazyVStack viewport-culling glitches and estimated-height scroll jumps when reading up or resizing composer.
                        VStack(alignment: .leading, spacing: 10) {
                            if let space {
                                // Open decisions banner for this Space (blocked-pane prompts are pinned above the feed)
                                if space.openDecisionCount > 0 {
                                    Button {
                                        onOpenDecisions()
                                    } label: {
                                        HStack(spacing: 9) {
                                            Image(systemName: "bell.badge.fill")
                                                .font(.system(size: 13))
                                                .foregroundStyle(palette.accent)
                                            Text("\(space.openDecisionCount) open decision\(space.openDecisionCount == 1 ? "" : "s") waiting in \(space.label)")
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(palette.inkPrimary)
                                            Spacer()
                                            Text("Open Queue")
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
                                if !space.summary.isEmpty || !space.checklist.isEmpty {
                                    MacSpaceSummaryCard(space: space)
                                }

                                // Subtle clickable artifact strip
                                if !space.artifacts.isEmpty {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 7) {
                                            ForEach(space.artifacts.prefix(8)) { art in
                                                Button {
                                                    onOpenArtifact(art)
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
                                if entries.isEmpty && optimisticSends.isEmpty && liveStatusMode == nil {
                                    VStack(spacing: 8) {
                                        Image(systemName: "text.bubble")
                                            .font(.system(size: 24))
                                            .foregroundStyle(palette.inkTertiary)
                                        Text("No recent messages in \(space.label)")
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(palette.inkSecondary)
                                        Text(space.isPrivateLocal
                                             ? "Send a prompt below (↩) or switch to Terminal."
                                             : "Send a prompt below (↩), switch to Terminal, or click the mic to start Live Voice.")
                                            .font(.system(size: 12))
                                            .foregroundStyle(palette.inkTertiary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 64)
                                } else {
                                    ForEach(entries) { entry in
                                        switch entry {
                                        case .message(let item):
                                            MacFeedBubbleView(
                                                item: item,
                                                isBookmarked: store.isBookmarked(spaceKey: space.spaceKey, entryId: entry.id),
                                                referenceDate: renderNow
                                            )
                                            .contextMenu {
                                                feedItemContextMenu(space: space, item: item, entryId: entry.id)
                                            }
                                        case .activityGroup(let group):
                                            MacFeedActivityGroupRow(
                                                group: group,
                                                isBookmarked: store.isBookmarked(spaceKey: space.spaceKey, entryId: group.id),
                                                referenceDate: renderNow,
                                                stepContextMenu: { step in
                                                    feedItemContextMenu(space: space, item: step, entryId: "step:\(step.id)")
                                                }
                                            )
                                            .contextMenu {
                                                activityGroupContextMenu(space: space, group: group)
                                            }
                                        case .turnReceipt(let item, let receipt):
                                            MacTurnReceiptCardView(item: item, receipt: receipt)
                                        }
                                    }
                                }

                                // Immediate optimistic sent bubbles bridging the 1.5-3s transcript poll gap
                                ForEach(optimisticSends) { pending in
                                    MacFeedOptimisticBubbleView(send: pending, referenceDate: renderNow)
                                }

                                // Unified live status card: smoothly bridges Sending -> Waiting for reply -> Agent Working
                                if let liveStatusMode {
                                    MacFeedLiveStatusCard(mode: liveStatusMode)
                                        .id(Self.liveStatusCardID)
                                }

                                Color.clear
                                    .frame(height: 1)
                                    .id(Self.bottomAnchorID)
                            } else {
                                ProgressView("Loading Spaces...")
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, 96)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, isCompactWidth ? 14 : 24)
                        .padding(.vertical, 18)
                    }
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .defaultScrollAnchor(scrollFollow.isFollowingBottom ? .bottom : .top, for: .sizeChanges)
                    .id(activeSpaceKey)
                    .onScrollPhaseChange { _, newPhase in
                        isUserScrollActive = (newPhase == .interacting || newPhase == .decelerating)
                        if newPhase == .interacting {
                            scrollTask?.cancel()
                            scrollTask = nil
                        }
                    }
                    .onScrollGeometryChange(for: FeedScrollMetrics.self) { geo in
                        FeedScrollMetrics(
                            contentHeight: Double(geo.contentSize.height),
                            visibleHeight: Double(geo.visibleRect.height),
                            visibleMinY: Double(geo.visibleRect.minY),
                            visibleMaxY: Double(geo.visibleRect.maxY)
                        )
                    } action: { oldMetrics, newMetrics in
                        let effect = scrollFollow.handleScrollMetrics(
                            from: oldMetrics,
                            to: newMetrics,
                            isUserScrollActive: isUserScrollActive
                        )
                        if effect == .cancelPendingScroll {
                            scrollTask?.cancel()
                            scrollTask = nil
                        }
                    }

                    // Minimalist floating jump pill only when scrolled up AND new items arrived below
                    if scrollFollow.shouldShowJumpToLatestPill {
                        Button {
                            scrollFollow.jumpToLatest()
                            scheduleScrollToBottom(proxy: proxy, animated: true, isExplicitUserAction: true)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text("Jump to latest")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(palette.inkPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6.5)
                            .background(palette.surfaceElevated, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.hairlineStrong, lineWidth: 1))
                            .shadow(color: .black.opacity(palette.isDark ? 0.35 : 0.14), radius: 10, y: 4)
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.16), value: scrollFollow.shouldShowJumpToLatestPill)
                .onAppear {
                    lastObservedSpaceKey = activeSpaceKey
                    if isActive {
                        store.markSpaceFeedViewed(space)
                    }
                }
                .onDisappear {
                    scrollTask?.cancel()
                    scrollTask = nil
                }
                .onChange(of: isActive) { _, active in
                    if !active {
                        composerFocused = false
                    } else {
                        store.markSpaceFeedViewed(space)
                    }
                }
                .onChange(of: activeSpaceKey) { _, newKey in
                    guard newKey != lastObservedSpaceKey else { return }
                    lastObservedSpaceKey = newKey
                    scrollTask?.cancel()
                    scrollTask = nil
                    isUserScrollActive = false
                    scrollFollow.resetForContextChange()
                    if isActive {
                        store.markSpaceFeedViewed(space)
                    }
                }
                .onChange(of: space?.lastFinishedAt) { _, _ in
                    if isActive {
                        store.markSpaceFeedViewed(space)
                    }
                }
                .onChange(of: tailSignature) { oldSig, newSig in
                    guard activeSpaceKey == lastObservedSpaceKey else { return }
                    let effect = scrollFollow.handleTailChange(
                        from: oldSig,
                        to: newSig,
                        hasVisibleContent: !entries.isEmpty,
                        isUserScrollActive: isUserScrollActive
                    )
                    if case .scrollToBottom(let isExplicitUserAction) = effect {
                        scheduleScrollToBottom(
                            proxy: proxy,
                            animated: true,
                            isExplicitUserAction: isExplicitUserAction
                        )
                    }
                }
            }

            // Queued prompt chips above composer when prompts are queued
            if let space, !queuedPrompts.isEmpty {
                MacQueuedPromptsStripView(
                    space: space,
                    prompts: queuedPrompts,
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
            unifiedComposerBar(
                isBusyTarget: isBusyTarget,
                maxHeight: dynamicMaxComposerHeight,
                isCompactWidth: isCompactWidth
            )
            .disabled(!isActive)
        }
        }
        .environment(\.openURL, OpenURLAction { url in
            let action = store.openFileLink(url)
            switch action {
            case .openFilePreview:
                return .handled
            case .openExternalInBrowser(let extURL):
                NSWorkspace.shared.open(extURL)
                return .handled
            case .unsupported:
                return .discarded
            }
        })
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

    private func scheduleScrollToBottom(
        proxy: ScrollViewProxy,
        animated: Bool,
        isExplicitUserAction: Bool
    ) {
        scrollTask?.cancel()
        scrollTask = Task { @MainActor in
            // Wait one layout pass so composer height collapse and optimistic bubble layout settle first.
            await Task.yield()
            guard !Task.isCancelled else { return }
            guard scrollFollow.isFollowingBottom else { return }
            if !isExplicitUserAction && isUserScrollActive { return }
            if animated && !reduceMotion {
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                }
            } else {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        }
    }

    private func unifiedComposerBar(isBusyTarget: Bool, maxHeight: CGFloat, isCompactWidth: Bool) -> some View {
        let isPrivate = space?.isPrivateLocal == true
        let isVoiceOpen = store.voice.isOpen
        let action = FeedComposerPolicy.primaryAction(
            draftText: currentDraftText,
            isSending: isSending,
            isBusyTarget: isBusyTarget,
            isVoiceOpen: isVoiceOpen,
            isTargetPrivateLocal: isPrivate
        )
        let placeholder = FeedComposerPolicy.placeholder(
            spaceLabel: space?.label,
            isBusyTarget: isBusyTarget,
            isVoiceOpen: isVoiceOpen,
            voiceTargetSpaceKey: store.voice.targetSpaceKey,
            viewedSpaceKey: space?.spaceKey,
            compact: isCompactWidth,
            showDesktopHints: true
        )
        let draftEmpty = currentDraftText.isEmpty
        let textNSColor = palette.isDark
            ? NSColor(red: 0.961, green: 0.953, blue: 0.933, alpha: 1.0)
            : NSColor(red: 0.110, green: 0.106, blue: 0.098, alpha: 1.0)

        return VStack(spacing: 0) {
            Rectangle().fill(palette.hairline).frame(height: 1)

            HStack(alignment: .bottom, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    MacComposerTextView(
                        text: currentDraftBinding,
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
                                Task { await sendDraft() }
                            case .queuePrompt:
                                Task { await submitBusyDraft(mode: .queue) }
                            case .steerPrompt:
                                Task { await submitBusyDraft(mode: .steer) }
                            }
                        },
                        onSteer: {
                            guard isActive, hasDraftText, !isSending else { return }
                            switch FeedComposerPolicy.submitRoute(isBusyTarget: isBusyTarget, steerRequested: true) {
                            case .sendPrompt:
                                Task { await sendDraft() }
                            case .queuePrompt:
                                Task { await submitBusyDraft(mode: .queue) }
                            case .steerPrompt:
                                Task { await submitBusyDraft(mode: .steer) }
                            }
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
                            Task { await submitBusyDraft(mode: .queue) }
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
                                Task { await submitBusyDraft(mode: .queue) }
                            } label: {
                                Label("Queue for after turn (↩)", systemImage: "text.badge.plus")
                            }
                            Button {
                                Task { await submitBusyDraft(mode: .steer) }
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
                        Task { await sendDraft() }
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
                    Button {
                        if action == .startVoice, !isPrivate, !store.voice.isOpen {
                            Task { await store.voice.start(space: space) }
                        }
                    } label: {
                        Image(systemName: action == .voiceBlockedLocal ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(action == .voiceBlockedLocal ? palette.inkTertiary : .white)
                            .frame(width: 34, height: 34)
                            .background(
                                action == .voiceBlockedLocal ? palette.surfaceMuted : palette.voiceActive,
                                in: Circle()
                            )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                    .disabled(action.isDisabled)
                    .help(
                        action == .voiceBlockedLocal
                            ? "Live Voice is disabled on private local Spaces"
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

    private func submitBusyDraft(mode: QueuedPromptMode) async {
        guard isActive, !isSending else { return }
        guard let targetSpace = space else { return }
        let targetKey = targetSpace.spaceKey
        guard let rawText = store.takeComposerDraftForSend(spaceKey: targetKey) else { return }

        isSending = true
        defer { isSending = false }
        let ok = await store.queueOrSteerPrompt(text: rawText, mode: mode)
        if !ok {
            store.restoreFailedComposerDraft(rawText, for: targetKey)
        }
    }

    // MARK: - Feature #3 Right-Click Context Menus

    @ViewBuilder
    private func feedItemContextMenu(space: Space, item: FeedItem, entryId: String) -> some View {
        let outputText = FeedBlockActionFormatter.extractOutput(from: item)
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: item)
        let isLocal = item.local || space.isPrivateLocal
        let bookmarked = store.isBookmarked(spaceKey: space.spaceKey, entryId: entryId)

        Button {
            DeskMacClipboard.copy(outputText, isLocal: isLocal)
            store.showToast(isLocal ? "Copied privately (concealed)" : "Copied output")
        } label: {
            Label("Copy output", systemImage: "doc.on.doc")
        }

        Button {
            DeskMacClipboard.copy(cmdOutputText, isLocal: isLocal)
            store.showToast(isLocal ? "Copied privately (concealed)" : "Copied command & output")
        } label: {
            Label("Copy command & output", systemImage: "terminal")
        }

        Button {
            let mark = FeedBookmark(
                spaceKey: space.spaceKey,
                spaceLabel: space.label,
                entryId: entryId,
                role: item.role,
                title: FeedBlockActionFormatter.bookmarkTitle(from: cmdOutputText),
                text: outputText,
                commandAndOutput: cmdOutputText,
                local: item.local || space.isPrivateLocal
            )
            _ = store.toggleBookmark(mark)
        } label: {
            Label(bookmarked ? "Remove bookmark" : "Bookmark", systemImage: bookmarked ? "bookmark.slash" : "bookmark")
        }

        Divider()

        Button {
            let snippet = FeedBlockActionFormatter.formatSendToSpaceSnippet(
                fromSpaceLabel: space.label,
                role: item.role,
                text: cmdOutputText
            )
            sendToSpacePayload = MacSendToSpacePayload(
                sourceSpaceKey: space.spaceKey,
                sourceSpaceLabel: space.label,
                sourceIsLocal: item.local || space.isPrivateLocal,
                role: item.role,
                initialText: snippet
            )
        } label: {
            Label("Send to Space...", systemImage: "paperplane")
        }

        Button {
            MacFeedMarkdownSharer.share(
                spaceLabel: space.label,
                role: item.role,
                text: cmdOutputText,
                at: item.at,
                isLocal: item.local || space.isPrivateLocal,
                store: store
            )
        } label: {
            Label("Share as Markdown", systemImage: "square.and.arrow.up")
        }

        Button {
            MacFeedMarkdownSharer.saveAsMarkdown(
                spaceLabel: space.label,
                role: item.role,
                text: cmdOutputText,
                at: item.at,
                isLocal: item.local || space.isPrivateLocal,
                store: store
            )
        } label: {
            Label("Save as Markdown...", systemImage: "arrow.down.doc")
        }
    }

    @ViewBuilder
    private func activityGroupContextMenu(space: Space, group: FeedActivityGroup) -> some View {
        let outputText = FeedBlockActionFormatter.extractOutput(from: group)
        let cmdOutputText = FeedBlockActionFormatter.extractCommandAndOutput(from: group)
        let isLocal = group.isLocal || space.isPrivateLocal
        let bookmarked = store.isBookmarked(spaceKey: space.spaceKey, entryId: group.id)

        Button {
            DeskMacClipboard.copy(outputText, isLocal: isLocal)
            store.showToast(isLocal ? "Copied privately (concealed)" : "Copied output")
        } label: {
            Label("Copy output", systemImage: "doc.on.doc")
        }

        Button {
            DeskMacClipboard.copy(cmdOutputText, isLocal: isLocal)
            store.showToast(isLocal ? "Copied privately (concealed)" : "Copied command & output")
        } label: {
            Label("Copy command & output", systemImage: "terminal")
        }

        Button {
            let mark = FeedBookmark(
                spaceKey: space.spaceKey,
                spaceLabel: space.label,
                entryId: group.id,
                role: .activity,
                title: FeedBlockActionFormatter.bookmarkTitle(from: group.summaryText),
                text: outputText,
                commandAndOutput: cmdOutputText,
                local: group.isLocal || space.isPrivateLocal
            )
            _ = store.toggleBookmark(mark)
        } label: {
            Label(bookmarked ? "Remove bookmark" : "Bookmark", systemImage: bookmarked ? "bookmark.slash" : "bookmark")
        }

        Divider()

        Button {
            let snippet = FeedBlockActionFormatter.formatSendToSpaceSnippet(
                fromSpaceLabel: space.label,
                role: .activity,
                text: cmdOutputText
            )
            sendToSpacePayload = MacSendToSpacePayload(
                sourceSpaceKey: space.spaceKey,
                sourceSpaceLabel: space.label,
                sourceIsLocal: group.isLocal || space.isPrivateLocal,
                role: .activity,
                initialText: snippet
            )
        } label: {
            Label("Send to Space...", systemImage: "paperplane")
        }

        Button {
            MacFeedMarkdownSharer.share(
                spaceLabel: space.label,
                role: .activity,
                text: cmdOutputText,
                at: group.latestItem?.at,
                isLocal: group.isLocal || space.isPrivateLocal,
                store: store
            )
        } label: {
            Label("Share as Markdown", systemImage: "square.and.arrow.up")
        }

        Button {
            MacFeedMarkdownSharer.saveAsMarkdown(
                spaceLabel: space.label,
                role: .activity,
                text: cmdOutputText,
                at: group.latestItem?.at,
                isLocal: group.isLocal || space.isPrivateLocal,
                store: store
            )
        } label: {
            Label("Save as Markdown...", systemImage: "arrow.down.doc")
        }
    }

    private func sendDraft() async {
        guard isActive, !isSending else { return }
        guard let targetSpace = space else { return }
        let targetKey = targetSpace.spaceKey
        guard let rawText = store.takeComposerDraftForSend(spaceKey: targetKey) else { return }

        // Draft already cleared optimistically as the bubble enters the feed; restore cleanly on failure.
        scrollFollow.userSubmittedPrompt()

        isSending = true
        defer { isSending = false }
        let ok = await store.sendPrompt(text: rawText)
        if !ok {
            scrollFollow.clearPendingScrollIfUnused()
            store.restoreFailedComposerDraft(rawText, for: targetKey)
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

private struct MacSpaceSummaryCard: View {
    let space: Space
    @Environment(\.deskPalette) private var palette
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(space.summary.isEmpty ? "Live Checklist" : space.summary)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(expanded ? nil : 2)
                Spacer(minLength: 4)
                if !space.checklist.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(space.checklist.filter { $0.status == .done }.count)/\(space.checklist.count)")
                                .font(.system(size: 11, design: .monospaced).monospacedDigit())
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(palette.inkTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if expanded && !space.checklist.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(space.checklist) { item in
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

private enum MacFeedLiveStatusMode: Equatable {
    case sending(spaceLabel: String)
    case waitingForReply(spaceLabel: String)
    case working(phaseText: String)
}

/// Immediate right-aligned user bubble shown on Send before `desk-v2`'s transcript poll adds the real item.
private struct MacFeedOptimisticBubbleView: View {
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
                    .help(FeedTimestampFormatter.formatDetailed(date: send.sentAt))
                deliveryStatusChip
            }

            VStack(alignment: .leading, spacing: 6) {
                MacRichMarkdownView(text: send.text)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                palette.accent.opacity(send.phase == .sending ? 0.10 : 0.13),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        palette.accent.opacity(
                            send.phase == .sending
                                ? (borderPulse ? 0.54 : 0.24)
                                : 0.32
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
private struct MacFeedLiveStatusCard: View {
    let mode: MacFeedLiveStatusMode
    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var pulse = false
    @State private var shimmerSweep = false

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
            return !reduceMotion
        case .working:
            return false
        }
    }

    var body: some View {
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
                    if showsShimmer {
                        GeometryReader { geo in
                            let bandWidth = max(72, geo.size.width * 0.38)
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
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .allowsHitTesting(false)
                    }
                }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(accentColor.opacity(pulse ? 0.54 : 0.28), lineWidth: 1)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 1.15).repeatForever(autoreverses: true),
                    value: pulse
                )
        )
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
                pulse = true
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(eyebrowText). \(detailText)")
    }

    @ViewBuilder
    private var animatedDotsGlyph: some View {
        if reduceMotion {
            Circle()
                .fill(accentColor)
                .frame(width: 8, height: 8)
        } else {
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(accentColor)
                        .frame(width: 5, height: 5)
                        .opacity(pulse ? 1.0 : 0.35)
                        .offset(y: pulse ? -2.5 : 1.0)
                        .animation(
                            .easeInOut(duration: 0.6)
                                .repeatForever(autoreverses: true)
                                .delay(Double(index) * 0.16),
                            value: pulse
                        )
                }
            }
        }
    }
}

/// Compact, quiet status row for a consolidated run of `.activity` tool calls (clickable to expand).
private struct MacFeedActivityGroupRow<StepMenu: View>: View {
    let group: FeedActivityGroup
    let isBookmarked: Bool
    var referenceDate: Date = Date()
    @ViewBuilder let stepContextMenu: (FeedItem) -> StepMenu
    @Environment(\.deskPalette) private var palette
    @State private var expanded = false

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
                                stepContextMenu(step)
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
    var isBookmarked: Bool = false
    var referenceDate: Date = Date()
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
                MacRichMarkdownView(text: item.text)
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

/// Renders block-level and inline Markdown cleanly in SF Pro with SF Mono code cards and 1-click Copy on macOS.
struct MacRichMarkdownView: View {
    let text: String
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let blocks = MarkdownBlockParser.parse(text)
        if blocks.isEmpty {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                Text(trimmed)
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.inkPrimary)
                    .textSelection(.enabled)
            }
        } else {
            MacRichMarkdownBlocksView(blocks: blocks, isQuoted: false)
        }
    }
}

private struct MacRichMarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    let isQuoted: Bool
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: isQuoted ? 6 : 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                blockView(block, index: index)
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, index: Int) -> some View {
        switch block {
        case .heading(let level, let content):
            if !content.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    inlineText(content)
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
                .padding(.top, headingTopPadding(for: level, isFirst: index == 0))
            }

        case .paragraph(let content):
            inlineText(content)
                .font(.system(size: isQuoted ? 13 : 13.5))
                .lineSpacing(2)
                .foregroundStyle(isQuoted ? palette.inkSecondary : palette.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        listMarkerView(item.marker, indentLevel: item.indentLevel)
                        inlineText(item.text)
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
            AnyView(MacRichMarkdownBlocksView(blocks: innerBlocks, isQuoted: true))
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
            MacCodeBlockCard(language: lang, code: code)
        }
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

    private func inlineText(_ content: String) -> Text {
        let prepared = FileLinkParser.prepareInlineMarkdown(content)
        guard var attributed = try? AttributedString(
            markdown: prepared,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) else {
            return Text(content)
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
        return Text(attributed)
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
                Text(code)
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
}
