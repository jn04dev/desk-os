import DeskCore
import SwiftUI

struct MainWorkspaceView: View {
    @Bindable var store: DeskStore
    let notificationManager: DeskNotificationManager
    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility

    // Left slide-out navigation shelf. `body` must not read it: see `NavigationShelfState`.
    @State private var shelf = NavigationShelfState()

    // Action & document sheets
    @State private var helpWizard = HelpWizardState(steps: HelpWizardContent.steps(for: .phone), store: UserDefaultsHelpWizardStore())
    @State private var showSettings = false
    @State private var showBookmarks = false
    @State private var showAgenda = false
    @State private var showCreateSpace = false
    @State private var renameTargetSpace: Space?
    @State private var rolloverConfirmSpace: Space?
    @State private var closeConfirmSpace: Space?
    @State private var forceCloseConfirmSpace: Space?
    @State private var selectedArtifact: ArtifactPreview?
    @State private var selectedRoadmapTarget: LinearRoadmapInspectTarget?
    @State private var lastFilePreviewRequest: FilePreviewSheetRequest?
    @State private var showOfflineBanner = false
    @State private var offlineBannerDebounceTask: Task<Void, Never>?

    private static let offlineBannerDebounceSeconds: Double = 1.8

    // Stored chrome facts (never `store.snapshot`): Space feed updates do not re-run this shell.
    private var openDecisionCount: Int { store.chrome.queue.openDecisionCount }
    private var waitingPermissionCount: Int { store.chrome.queue.visiblePermissionCount }
    private var needsApprovalCount: Int { store.chrome.queue.needsApprovalCount }
    private var queueBadgeCount: Int { store.chrome.queue.badgeCount }
    private var hasBlockedSpace: Bool { store.chrome.queue.hasBlockedSpace }
    /// Header pulses (working halo, urgent queue badge, blocked dot) run only while the app is visible,
    /// Reduce Motion and Low Power Mode are off, and each only while its own condition holds.
    private var allowsHeaderPulse: Bool {
        surfaceVisibility.allowsRepeatingAnimation(reduceMotion: reduceMotion)
    }

    private static let workingHaloPulse = MotionPulse(restOpacity: 0, fromOpacity: 0.12, toOpacity: 0.34, period: 1.4)
    private static let queueBadgePulse = MotionPulse(restOpacity: 1, fromOpacity: 1, toOpacity: 1, toScale: 1.08, period: 1.4)
    private static let blockedDotPulse = MotionPulse(restOpacity: 1, fromOpacity: 1, toOpacity: 1, toScale: 1.15, period: 1.4)

    private var shelfAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .spring(duration: 0.28, bounce: 0.0)
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MainWorkspaceView")
        ShelfContainer(
            shelf: shelf,
            animation: shelfAnimation,
            onEdgeDrag: { dismissKeyboard() },
            onClose: { closeShelf() },
            workspace: {
                // Main Ultra-Minimalist Workspace Surface
                VStack(spacing: 0) {
                    headerBar
                    tabControlStrip

                    if store.showSessionMetadataStrip, let space = store.chrome.currentSpace {
                        let metadata = space.metadata(forPaneId: store.selectedPaneId)
                        if !metadata.isEmpty {
                            SessionMetadataStripView(summary: metadata)
                        }
                    }

                    if !store.chrome.crossSpaceBlockers.isEmpty {
                        CrossSpaceBlockerBanner(store: store)
                    }

                    if store.isRollingOver {
                        rolloverProgressBanner(label: store.rollingOverSpaceLabel ?? store.chrome.currentSpace?.label ?? "Lead")
                    } else if let space = store.chrome.currentSpace,
                              space.canRollOver,
                              let candidate = space.rolloverCandidate
                    {
                        rolloverCandidateBanner(space: space, candidate: candidate)
                    }
                    if showOfflineBanner, !store.isConnected, let err = store.connectionError {
                        offlineBanner(message: err)
                    }

                    // Keep FeedTabView mounted across Feed <-> Terminal switches so
                    // exact scroll offset, draft text, and expanded activity runs are preserved.
                    ZStack {
                        FeedTabView(
                            store: store,
                            isActive: store.selectedTab == .feed,
                            onOpenArtifact: { selectedArtifact = $0 },
                            onOpenDecisions: { openShelf(to: .queue) }
                        )
                        .opacity(store.selectedTab == .feed ? 1 : 0)
                        .deskSurfaceCovered(when: store.selectedTab != .feed)
                        .allowsHitTesting(store.selectedTab == .feed)
                        .disabled(store.selectedTab != .feed)
                        .accessibilityHidden(store.selectedTab != .feed)
                        .zIndex(store.selectedTab == .feed ? 1 : 0)

                        if store.selectedTab == .terminal {
                            TerminalTabView(store: store)
                                .zIndex(2)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        // On Feed, VoiceDockView docks directly above the compact text/paste composer
                        // so typing, pasting, and keyboard avoidance work seamlessly during Live Voice.
                        // On Terminal, keep the floating bottom Live Voice bar here.
                        if store.selectedTab != .feed {
                            VoiceDockView(store: store, presentation: .floating)
                        }
                    }
                }
                .background(palette.canvas)
            },
            drawer: {
                NavigationShelfView(
                    store: store,
                    shelf: shelf,
                    onDismiss: { closeShelf() },
                    onSelectSpace: { space in
                        store.selectSpace(space)
                        store.selectedTab = .feed
                        closeShelf()
                    },
                    onCreateSpace: { showCreateSpace = true },
                    onRenameSpace: { space in renameTargetSpace = space },
                    onCloseSpace: { space in closeConfirmSpace = space },
                    onRollover: { space in
                        closeShelf()
                        rolloverConfirmSpace = space
                    },
                    onOpenBookmarks: { showBookmarks = true },
                    onOpenSettings: { showSettings = true },
                    onInspectRoadmap: { target in selectedRoadmapTarget = target }
                )
            }
        )
        .onChange(of: store.selectedTab) { _, nextTab in
            if nextTab != .feed {
                dismissKeyboard()
            }
        }
        .onChange(of: store.voice.errorMessage) { _, nextError in
            guard let nextError, !nextError.isEmpty, !store.voice.busyTakeoverPending else { return }
            let isViewingStaleSpaceFeed = store.voice.staleAgySpaceKey != nil
                && store.voice.staleAgySpaceKey == store.selectedSpaceKey
                && store.selectedTab == .feed
                && store.activeFilePreviewRequest == nil
            if !isViewingStaleSpaceFeed {
                store.showToast(nextError, isError: true)
            }
        }
        .onChange(of: scenePhase) { _, nextPhase in
            if nextPhase == .active {
                syncOfflineBannerVisibility(resetDebounce: true, showImmediately: false)
            } else {
                // Suppress stale banner across suspension so wake reconnect gets a full grace window
                // without shifting the Feed ScrollView viewport height on unlock.
                offlineBannerDebounceTask?.cancel()
                offlineBannerDebounceTask = nil
                if !store.isConnected {
                    showOfflineBanner = false
                }
            }
        }
        .onChange(of: store.isConnected) { _, _ in
            syncOfflineBannerVisibility(resetDebounce: false, showImmediately: false)
        }
        .onChange(of: store.connectionError) { _, _ in
            syncOfflineBannerVisibility(resetDebounce: false, showImmediately: false)
        }
        .onChange(of: store.toast?.id) { _, _ in
            if store.toast?.isError == true, !store.isConnected, store.connectionError != nil {
                syncOfflineBannerVisibility(resetDebounce: false, showImmediately: true)
            }
        }
        .onAppear {
            syncOfflineBannerVisibility(resetDebounce: true, showImmediately: false)
        }
        .onDisappear {
            offlineBannerDebounceTask?.cancel()
            offlineBannerDebounceTask = nil
        }
        .modifier(HelpWizardSheet(store: store, wizard: helpWizard, palette: palette))
        .sheet(isPresented: $showSettings, onDismiss: { helpWizard.settingsDidClose() }) {
            SettingsSheet(
                store: store,
                notificationManager: notificationManager,
                onReplayHelpTour: { helpWizard.replayAfterSettings() }
            )
        }
        .sheet(isPresented: $showBookmarks) {
            BookmarksSheet(store: store)
        }
        .sheet(isPresented: $showAgenda) {
            AgendaSheetView(store: store)
        }
        .sheet(isPresented: $showCreateSpace) {
            CreateSpaceSheet(store: store)
        }
        .sheet(item: $renameTargetSpace) { space in
            RenameSpaceSheet(store: store, space: space)
        }
        .sheet(item: $selectedArtifact) { artifact in
            ArtifactViewerSheet(store: store, artifact: artifact)
        }
        .onChange(of: store.activeFilePreviewRequest) { _, next in
            if let next {
                lastFilePreviewRequest = next
            }
        }
        .fullScreenCover(
            isPresented: Binding(
                get: { store.activeFilePreviewRequest != nil },
                set: { if !$0 { store.closeFilePreview() } }
            )
        ) {
            if let previewReq = store.activeFilePreviewRequest ?? lastFilePreviewRequest {
                FilePreviewSheet(store: store, request: previewReq)
            }
        }
        .sheet(item: $selectedRoadmapTarget) { target in
            RoadmapDetailSheet(
                store: store,
                target: target,
                snapshot: store.linearRoadmap,
                onSelectTarget: { nextTarget in
                    selectedRoadmapTarget = nextTarget
                }
            )
        }
        .alert(
            "Roll over \(rolloverConfirmSpace?.label ?? "")?",
            isPresented: Binding(
                get: { rolloverConfirmSpace != nil },
                set: { if !$0 { rolloverConfirmSpace = nil } }
            )
        ) {
            Button("Roll Over") {
                guard let target = rolloverConfirmSpace else { return }
                rolloverConfirmSpace = nil
                DeskHaptics.medium()
                Task {
                    let ok = await store.triggerRollover(space: target)
                    if ok {
                        DeskHaptics.success()
                    } else {
                        DeskHaptics.warning()
                    }
                }
            }
            Button("Cancel", role: .cancel) { rolloverConfirmSpace = nil }
        } message: {
            Text("Starts a fresh lead session with handover state and closes the old tab.")
        }
        .confirmationDialog(
            "Retire Space \(closeConfirmSpace?.label ?? "")?",
            isPresented: Binding(
                get: { closeConfirmSpace != nil },
                set: { if !$0 { closeConfirmSpace = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Retire Space", role: .destructive) {
                guard let target = closeConfirmSpace else { return }
                closeConfirmSpace = nil
                Task {
                    let result = await store.closeSpace(target, force: false)
                    if result.needsForceConfirm {
                        forceCloseConfirmSpace = target
                    }
                }
            }
            Button("Cancel", role: .cancel) { closeConfirmSpace = nil }
        } message: {
            Text("Ends its agents and closes the workspace on your Mac. To only take it out of the inbox, settle it instead. ATHENA and DESK are protected.")
        }
        .alert(
            "Active Working Pane",
            isPresented: Binding(
                get: { forceCloseConfirmSpace != nil },
                set: { if !$0 { forceCloseConfirmSpace = nil } }
            )
        ) {
            Button("Force Close", role: .destructive) {
                guard let target = forceCloseConfirmSpace else { return }
                forceCloseConfirmSpace = nil
                Task { _ = await store.closeSpace(target, force: true) }
            }
            Button("Keep Running", role: .cancel) { forceCloseConfirmSpace = nil }
        } message: {
            Text("\(forceCloseConfirmSpace?.label ?? "This Space") has an active working pane. Force close it anyway?")
        }
    }

    // MARK: - Shelf Helpers

    private func openShelf(to section: NavigationShelfSection = .spaces) {
        dismissKeyboard()
        DeskHaptics.light()
        shelf.section = section
        withAnimation(shelfAnimation) {
            shelf.isOpen = true
        }
    }

    private func closeShelf() {
        DeskHaptics.light()
        withAnimation(shelfAnimation) {
            shelf.isOpen = false
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    // MARK: - Minimalist Header Bar

    private var headerBar: some View {
        let currentSpace = store.chrome.currentSpace
        let isWorking = currentSpace?.isActivelyWorking == true
        let hasSpaceMenu = (currentSpace?.canRollOver == true) || (currentSpace != nil && currentSpace?.isProtectedSystemSpace == false) || !store.visibleBookmarks.isEmpty
        let rightReserve: CGFloat = hasSpaceMenu ? 80 : 40
        let waitingCount = store.chrome.waitingSpaces.count
        let nextWaiting = store.chrome.nextWaitingSpace(excluding: store.selectedSpaceKey)

        return ZStack {
            // Centered Space Title + Live Status Dot (optically centered regardless of side controls)
            VStack(spacing: 0) {
                Button {
                    openShelf(to: .spaces)
                } label: {
                    HStack(spacing: 7) {
                        ZStack {
                            MotionDecorationView(
                                decoration: .pulsingDisc(diameter: 15, pulse: Self.workingHaloPulse),
                                color: palette.working,
                                isAnimated: isWorking && allowsHeaderPulse
                            )
                            .frame(width: 15, height: 15)
                            .allowsHitTesting(false)
                            Circle()
                                .fill(palette.color(for: currentSpace?.status ?? .idle))
                                .frame(width: 8, height: 8)
                        }
                        .frame(width: 12, height: 12)

                        Text(currentSpace?.label ?? "ATHENA")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)

                        if currentSpace?.isVoiceSealed == true {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.inkTertiary)
                        }
                        if store.voice.isOpen && store.voice.targetSpaceKey == currentSpace?.spaceKey {
                            Image(systemName: "waveform")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(palette.voiceActive)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Current Space \(currentSpace?.label ?? "ATHENA")\(isWorking ? ", actively working" : ""), open navigation shelf")

                SpaceProgressPill(store: store)
            }
            .padding(.horizontal, max(waitingCount > 0 ? 114 : 56, rightReserve))

            HStack(spacing: 6) {
                // Top-Left Shelf Trigger Button with Unobtrusive Badge
                Button {
                    openShelf(to: .spaces)
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .frame(width: 36, height: 36)
                            .background(palette.surfaceElevated, in: Circle())
                            .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))

                        if queueBadgeCount > 0 {
                            let isPermOnly = waitingPermissionCount > 0 && openDecisionCount == 0
                            let isUrgent = needsApprovalCount > 0
                            Text("\(queueBadgeCount)")
                                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(isPermOnly ? .white : .black)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 17, minHeight: 17)
                                .background {
                                    pulsingRimmedPill(
                                        fill: isPermOnly ? palette.blocked : palette.accent,
                                        pulse: Self.queueBadgePulse,
                                        isAnimated: isUrgent && allowsHeaderPulse
                                    )
                                }
                                .offset(x: 4, y: -3)
                        } else if hasBlockedSpace {
                            pulsingRimmedPill(
                                fill: palette.blocked,
                                pulse: Self.blockedDotPulse,
                                isAnimated: allowsHeaderPulse
                            )
                            .frame(width: 9, height: 9)
                            .offset(x: 1, y: -1)
                        }
                    }
                    .frame(width: 40, height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel(shelfButtonAccessibilityLabel)

                if let nextWaiting, waitingCount >= 1 {
                    let isBlockedNext = nextWaiting.kind == .blocked
                    Button {
                        DeskHaptics.light()
                        store.jumpToNextWaitingSpace()
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(isBlockedNext ? palette.blocked : palette.working)
                                .frame(width: 6, height: 6)
                            Text(waitingCount > 1 ? "Next \(waitingCount)" : "Next")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 32)
                        .background(
                            (isBlockedNext ? palette.blocked : palette.working).opacity(0.14),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                (isBlockedNext ? palette.blocked : palette.working).opacity(0.45),
                                lineWidth: 1
                            )
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel("Jump to next waiting Space: \(nextWaiting.label)")
                }

                Button {
                    DeskHaptics.light()
                    showAgenda = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "checklist")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .frame(width: 34, height: 34)
                            .background(palette.surfaceElevated, in: Circle())
                            .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                        if store.chrome.agenda.needsYouCount > 0 {
                            Text("\(store.chrome.agenda.needsYouCount)")
                                .font(.system(size: 9, weight: .bold, design: .monospaced).monospacedDigit())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(palette.accent, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.canvas, lineWidth: 1.5))
                                .offset(x: 5, y: -4)
                        }
                    }
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Open Agenda\(store.chrome.agenda.needsYouCount > 0 ? ", \(store.chrome.agenda.needsYouCount) need your attention" : "")")

                Spacer()

                Button {
                    DeskHaptics.light()
                    helpWizard.open()
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .frame(width: 34, height: 34)
                        .background(palette.surfaceElevated, in: Circle())
                        .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Help Tour")

                if let space = currentSpace, hasSpaceMenu {
                    Menu {
                        Button {
                            DeskHaptics.light()
                            showBookmarks = true
                        } label: {
                            Label(
                                store.visibleBookmarks.isEmpty
                                    ? "Bookmarks"
                                    : "Bookmarks (\(store.visibleBookmarks.count))",
                                systemImage: "bookmark"
                            )
                        }
                        if space.canRollOver {
                            Button {
                                DeskHaptics.light()
                                rolloverConfirmSpace = store.liveSpace(forKey: space.spaceKey)
                            } label: {
                                Label("Roll Over Lead", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(store.isRollingOver)
                        }
                        if !space.isProtectedSystemSpace {
                            Button {
                                DeskHaptics.light()
                                renameTargetSpace = store.liveSpace(forKey: space.spaceKey)
                            } label: {
                                Label("Rename Space", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                DeskHaptics.light()
                                closeConfirmSpace = store.liveSpace(forKey: space.spaceKey)
                            } label: {
                                Label("Retire Space", systemImage: "archivebox")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .frame(width: 34, height: 34)
                            .background(palette.surfaceElevated, in: Circle())
                            .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                    }
                    .accessibilityLabel("Session actions for \(space.label)")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(palette.canvas)
    }

    /// A capsule with a 1.5 pt canvas-coloured rim that grows and shrinks as one shape: both layers scale
    /// about the same centre with the same pulse.
    private func pulsingRimmedPill(fill: Color, pulse: MotionPulse, isAnimated: Bool) -> some View {
        ZStack {
            MotionDecorationView(decoration: .pulsingPill(pulse: pulse), color: palette.canvas, isAnimated: isAnimated)
            MotionDecorationView(decoration: .pulsingPill(pulse: pulse), color: fill, isAnimated: isAnimated)
                .padding(1.5)
        }
        .allowsHitTesting(false)
    }

    private var shelfButtonAccessibilityLabel: String {
        if openDecisionCount > 0 && waitingPermissionCount > 0 {
            return "Open navigation shelf, \(openDecisionCount) decisions and \(waitingPermissionCount) permissions waiting"
        }
        if openDecisionCount > 0 {
            return "Open navigation shelf, \(openDecisionCount) decisions waiting"
        }
        if waitingPermissionCount > 0 {
            return "Open navigation shelf, \(waitingPermissionCount) permissions waiting"
        }
        if queueBadgeCount > 0 {
            return "Open navigation shelf, \(queueBadgeCount) items in Queue"
        }
        if hasBlockedSpace {
            return "Open navigation shelf, blocked Space waiting"
        }
        return "Open navigation shelf"
    }

    // MARK: - Airy Segmented Switcher (Feed | Terminal)

    private var tabControlStrip: some View {
        VStack(spacing: 7) {
            HStack(spacing: 3) {
                ForEach(SpaceTab.allCases) { tab in
                    let selected = store.selectedTab == tab
                    Button {
                        store.selectedTab = tab
                        DeskHaptics.light()
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? palette.inkPrimary : palette.inkSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .background(
                            selected ? palette.surfaceElevated : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected ? palette.hairlineStrong : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )

            // Only show pane-switcher chips when the active Space actually has multiple panes
            if let space = store.chrome.currentSpace, space.panes.count > 1 {
                let currentPaneId = space.resolvedPane(id: store.selectedPaneId)?.paneId
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(space.panes) { pane in
                            let isSel = currentPaneId == pane.paneId
                            Button {
                                DeskHaptics.light()
                                store.selectPane(pane)
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(palette.color(for: pane.status))
                                        .frame(width: 6, height: 6)
                                    Text(pane.title.isEmpty ? pane.paneId : pane.title)
                                        .font(.system(size: 11, weight: isSel ? .semibold : .medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(isSel ? palette.inkPrimary : palette.inkSecondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    isSel ? palette.surfaceElevated : palette.surface,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        isSel ? palette.accent.opacity(0.5) : palette.hairline,
                                        lineWidth: 1
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    // MARK: - Conditional Banners

    private func rolloverCandidateBanner(space: SpaceChromeSummary, candidate: RolloverCandidate) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("Lead ready for refresh")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text(candidate.reason)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                DeskHaptics.light()
                rolloverConfirmSpace = store.liveSpace(forKey: space.spaceKey)
            } label: {
                Text("Roll Over")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(palette.accent, in: Capsule())
            }
            .buttonStyle(ScalePressButtonStyle())
            .disabled(store.isRollingOver)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.accent.opacity(0.11))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.accent.opacity(0.28)).frame(height: 1)
        }
    }

    private func rolloverProgressBanner(label: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(palette.accent)
            Text("Rolling over \(label)...")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
            Spacer()
            Text("Starting fresh lead")
                .font(.system(size: 11))
                .foregroundStyle(palette.inkSecondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.accent.opacity(0.12))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.accent.opacity(0.30)).frame(height: 1)
        }
    }

    private func syncOfflineBannerVisibility(resetDebounce: Bool, showImmediately: Bool) {
        guard !store.isConnected, store.connectionError != nil else {
            offlineBannerDebounceTask?.cancel()
            offlineBannerDebounceTask = nil
            if showOfflineBanner {
                showOfflineBanner = false
            }
            return
        }

        guard scenePhase == .active else {
            offlineBannerDebounceTask?.cancel()
            offlineBannerDebounceTask = nil
            return
        }

        if showImmediately || showOfflineBanner {
            offlineBannerDebounceTask?.cancel()
            offlineBannerDebounceTask = nil
            showOfflineBanner = true
            return
        }

        if resetDebounce {
            offlineBannerDebounceTask?.cancel()
            offlineBannerDebounceTask = nil
        }

        guard offlineBannerDebounceTask == nil else { return }
        offlineBannerDebounceTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.offlineBannerDebounceSeconds))
            guard !Task.isCancelled else { return }
            offlineBannerDebounceTask = nil
            if !store.isConnected, store.connectionError != nil, scenePhase == .active {
                showOfflineBanner = true
            }
        }
    }

    private func offlineBanner(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.blocked)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
            Spacer()
            Button("Retry") {
                Task { await store.refreshNow() }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(palette.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(palette.blocked.opacity(0.14))
    }
}

private struct SessionMetadataStripView: View {
    let summary: SessionMetadataSummary
    @Environment(\.deskPalette) private var palette

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if let headline = summary.primaryModelHeadline {
                    HStack(spacing: 4) {
                        if summary.showsDistinctAgentBadge, let agent = summary.agentLabel {
                            Text(agent)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(palette.inkTertiary)
                            Text("·")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.inkTertiary.opacity(0.7))
                        }
                        Text(headline)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(palette.surfaceElevated, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                }

                if let ctxLabel = summary.contextLabel {
                    let fg = contextForegroundColor
                    HStack(spacing: 4) {
                        if summary.contextSeverity != .normal {
                            Circle()
                                .fill(fg)
                                .frame(width: 5.5, height: 5.5)
                        } else {
                            Image(systemName: "gauge.medium")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(palette.inkTertiary)
                        }
                        Text(ctxLabel)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                            .foregroundStyle(fg)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(contextBackgroundColor, in: Capsule())
                    .overlay(Capsule().strokeBorder(contextBorderColor, lineWidth: 1))
                }

                if let offload = summary.activeOffload {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.horizontal.fill")
                            .font(.system(size: 9, weight: .semibold))
                        Text(offload)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(palette.voiceActive)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(palette.voiceActive.opacity(0.13), in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.voiceActive.opacity(0.32), lineWidth: 1))
                }

                if let branch = summary.gitBranch {
                    HStack(spacing: 3.5) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(palette.inkTertiary)
                        Text(branch)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(palette.surfaceMuted.opacity(0.75), in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                }

                if let folder = summary.folderName {
                    HStack(spacing: 3.5) {
                        Image(systemName: "folder")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(palette.inkTertiary)
                        Text(folder)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(palette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                }

                if let quota = summary.quotaLabel {
                    HStack(spacing: 3.5) {
                        Image(systemName: "clock")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(palette.inkTertiary)
                        Text(quota)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkTertiary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(palette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
        .background(palette.surface.opacity(0.55))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var contextForegroundColor: Color {
        switch summary.contextSeverity {
        case .normal: return palette.inkSecondary
        case .warning: return palette.waiting
        case .critical: return palette.blocked
        }
    }

    private var contextBackgroundColor: Color {
        switch summary.contextSeverity {
        case .normal: return palette.surfaceElevated
        case .warning: return palette.waiting.opacity(0.14)
        case .critical: return palette.blocked.opacity(0.15)
        }
    }

    private var contextBorderColor: Color {
        switch summary.contextSeverity {
        case .normal: return palette.hairline
        case .warning: return palette.waiting.opacity(0.38)
        case .critical: return palette.blocked.opacity(0.42)
        }
    }
}

/// Slides the navigation shelf over the workspace. The drag state, the offset and the width live here, and
/// both children arrive already built, so a finger moving the shelf (or the keyboard changing the height)
/// re-runs only this body and neither the Feed nor the shelf's pages.
private struct ShelfContainer<Workspace: View, Drawer: View>: View {
    let shelf: NavigationShelfState
    let animation: Animation
    let onEdgeDrag: () -> Void
    let onClose: () -> Void
    private let workspace: Workspace
    private let drawer: Drawer

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var edgeOpenDragX: CGFloat = 0
    @GestureState private var shelfCloseDragX: CGFloat = 0
    /// Zero until the first layout; the closed shelf is outside the screen at every width.
    @State private var width: CGFloat = 0

    init(
        shelf: NavigationShelfState,
        animation: Animation,
        onEdgeDrag: @escaping () -> Void,
        onClose: @escaping () -> Void,
        @ViewBuilder workspace: () -> Workspace,
        @ViewBuilder drawer: () -> Drawer
    ) {
        self.shelf = shelf
        self.animation = animation
        self.onEdgeDrag = onEdgeDrag
        self.onClose = onClose
        self.workspace = workspace()
        self.drawer = drawer()
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("ShelfContainer")
        // The File Map needs room; the other pages are lists.
        let drawerWidth = shelf.section == .files ? max(276, min(width - 40, 1100)) : min(320, max(276, width * 0.84))
        let closedOffset = -(drawerWidth + 2)
        let activeDragX: CGFloat = shelf.isOpen ? shelfCloseDragX : edgeOpenDragX
        let isDragging = edgeOpenDragX != 0 || shelfCloseDragX != 0
        let baseOffset: CGFloat = shelf.isOpen ? 0 : closedOffset
        let clampedOffset = min(0, max(closedOffset, baseOffset + activeDragX))
        let openProgress = max(0, min(1, (clampedOffset - closedOffset) / -closedOffset))

        ZStack(alignment: .leading) {
            workspace
                .simultaneousGesture(edgeOpenDragGesture(drawerWidth: drawerWidth))

            // Dimmed Scrim behind Open Shelf (smoothly fades in and out in lockstep with shelf)
            Color.black
                .opacity((palette.isDark ? 0.56 : 0.32) * openProgress)
                .ignoresSafeArea()
                .allowsHitTesting(shelf.isOpen || isDragging)
                .onTapGesture {
                    onClose()
                }
                .gesture(shelfCloseDragGesture(drawerWidth: drawerWidth, isOnDrawer: false))
                .animation(isDragging ? nil : animation, value: openProgress)
                .zIndex(10)

            // Classic Left Slide-Out Navigation Shelf. It stays mounted while closed, so its pages keep
            // their scroll position, drafts and filters.
            drawer
                .deskSurfaceCovered(when: !shelf.isOpen && !isDragging)
                .frame(width: drawerWidth)
                .offset(x: reduceMotion ? 0 : clampedOffset)
                .opacity(reduceMotion ? openProgress : 1)
                .shadow(
                    color: Color.black.opacity((palette.isDark ? 0.50 : 0.18) * openProgress),
                    radius: 22,
                    x: 8,
                    y: 0
                )
                .animation(isDragging ? nil : animation, value: clampedOffset)
                .animation(isDragging ? nil : animation, value: openProgress)
                .allowsHitTesting(shelf.isOpen || isDragging)
                .accessibilityHidden(!shelf.isOpen)
                .simultaneousGesture(shelfCloseDragGesture(drawerWidth: drawerWidth, isOnDrawer: true))
                .zIndex(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            width = newWidth
        }
    }

    private func edgeOpenDragGesture(drawerWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .updating($edgeOpenDragX) { value, state, _ in
                guard !shelf.isOpen, value.startLocation.x < 28 else {
                    state = 0
                    return
                }
                let dx = value.translation.width
                let dy = value.translation.height
                guard dx > 0, abs(dx) > abs(dy) * 1.25 else {
                    state = 0
                    return
                }
                state = min(drawerWidth, dx)
            }
            .onChanged { value in
                guard !shelf.isOpen, value.startLocation.x < 28 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if dx > 12, abs(dx) > abs(dy) * 1.25 {
                    onEdgeDrag()
                }
            }
            .onEnded { value in
                guard !shelf.isOpen, value.startLocation.x < 28 else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard dx > 0, abs(dx) > abs(dy) * 1.25 else { return }
                let predicted = value.predictedEndTranslation.width
                let shouldOpen = dx > drawerWidth * 0.30 || predicted > drawerWidth * 0.45
                if shouldOpen {
                    DeskHaptics.light()
                    withAnimation(animation) {
                        shelf.isOpen = true
                    }
                }
            }
    }

    /// A finger on the File Map moves the map. There the shelf closes by its header, or from beside it.
    private func closesShelf(_ value: DragGesture.Value, isOnDrawer: Bool) -> Bool {
        shelf.isOpen && !(isOnDrawer && shelf.section == .files && value.startLocation.y > 96)
    }

    private func shelfCloseDragGesture(drawerWidth: CGFloat, isOnDrawer: Bool) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .updating($shelfCloseDragX) { value, state, _ in
                guard closesShelf(value, isOnDrawer: isOnDrawer) else {
                    state = 0
                    return
                }
                let dx = value.translation.width
                let dy = value.translation.height
                guard dx < 0, abs(dx) > abs(dy) * 1.25 else {
                    state = 0
                    return
                }
                state = max(-drawerWidth, dx)
            }
            .onEnded { value in
                guard closesShelf(value, isOnDrawer: isOnDrawer) else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                guard dx < 0, abs(dx) > abs(dy) * 1.25 else { return }
                let predicted = value.predictedEndTranslation.width
                let shouldClose = dx < -drawerWidth * 0.30 || predicted < -drawerWidth * 0.45
                if shouldClose {
                    withAnimation(animation) {
                        shelf.isOpen = false
                    }
                }
            }
    }
}
