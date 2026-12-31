import AppKit
import DeskCore
import SwiftUI

@MainActor
private final class MacWorkspaceActionCache {
    var openURLAction: OpenURLAction?
}

/// What the split preview pane shows.
private struct MacShownFilePreview: Equatable {
    let request: FilePreviewSheetRequest
    let sessionID: UUID?
    let privateContentRevision: UInt64
}

/// A panel that is closed, or on its way out: still mounted, but not there for the mouse, the keyboard,
/// VoiceOver or anything that only runs while it can be seen.
private struct MacClosedPanel: ViewModifier {
    let isClosed: Bool

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(!isClosed)
            .disabled(isClosed)
            .accessibilityHidden(isClosed)
            .deskSurfaceCovered(when: isClosed)
    }
}

struct MacWorkspaceView: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Bindable var updater: MacUpdateManager
    let notificationManager: MacNotificationManager

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The widths the user chose. What is on screen is their `SidebarFit` in this window.
    @State private var sidebarWidths = SidebarWidths.load(from: .standard)
    @State private var filePreviewSplitFraction: CGFloat = 0.5
    /// While a sidebar or split divider is dragged; the Feed keeps its width until then (`MacFeedWidthHold`).
    @State private var isDividerMoving = false
    @State private var isFilePreviewFullWidth = false
    @State private var actionCache = MacWorkspaceActionCache()
    /// The last file preview, kept on screen while it slides away after closing.
    @State private var lastFilePreview: MacShownFilePreview?

    private func resolvedFeedOpenURLAction() -> OpenURLAction {
        if let existing = actionCache.openURLAction {
            return existing
        }
        let deskStore = store
        let action = OpenURLAction { url in
            let result = deskStore.openFileLink(url)
            switch result {
            case .openFilePreview:
                return .handled
            case .openExternalInBrowser(let extURL):
                NSWorkspace.shared.open(extURL)
                return .handled
            case .unsupported:
                return .discarded
            }
        }
        actionCache.openURLAction = action
        return action
    }

    var body: some View {
        MacSidebarFitReader(
            chosen: sidebarWidths,
            sidebars: router.sidebars,
            previewFraction: filePreviewSplitFraction
        ) { fit in
            workspace(fit)
        }
        .modifier(MacTourTasks(store: store, router: router))
        .modifier(TourHost(
            store: store,
            tour: router.tour,
            isCovered: router.showQuickJump,
            reveal: { region in
                // At full width a file preview lies over everything that belongs to a Space.
                if [.agenda, .feedSwitch, .voice].contains(region) { isFilePreviewFullWidth = false }
                router.revealForTour(region, store: store)
            }
        ))
        .sheet(isPresented: $router.showSettings, onDismiss: {
            router.tour.settingsDidClose()
            router.setup.settingsDidClose()
        }) {
            MacSettingsSheet(
                store: store,
                updater: updater,
                notificationManager: notificationManager,
                onStartTour: { router.tour.restartAfterSettings() },
                onRunSetup: { router.setup.openAfterSettings() }
            )
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .sheet(isPresented: $router.showBookmarks) {
            MacBookmarksSheet(store: store, router: router)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .sheet(isPresented: $router.showCreateSpace) {
            MacCreateSpaceSheet(store: store)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .sheet(item: $router.modalArtifact) { artifact in
            MacArtifactPreviewSheet(store: store, artifact: artifact)
                // Markdown links open in Desk's viewer, like Feed links (JND-132).
                .environment(\.openURL, resolvedFeedOpenURLAction())
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .sheet(item: $router.renamingSpace) { space in
            MacRenameSpaceSheet(store: store, space: space)
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .alert(
            "Roll over \(router.rolloverConfirmSpace?.label ?? "")?",
            isPresented: Binding(
                get: { router.rolloverConfirmSpace != nil },
                set: { if !$0 { router.rolloverConfirmSpace = nil } }
            )
        ) {
            Button("Roll Over") {
                if let target = router.rolloverConfirmSpace {
                    router.rolloverConfirmSpace = nil
                    Task { _ = await store.triggerRollover(space: target) }
                }
            }
            Button("Cancel", role: .cancel) {
                router.rolloverConfirmSpace = nil
            }
        } message: {
            Text("Starts a fresh lead session with handover state and closes the old tab.")
        }
        .confirmationDialog(
            "Retire Space \(router.closingSpace?.label ?? "")?",
            isPresented: Binding(
                get: { router.closingSpace != nil },
                set: { if !$0 { router.closingSpace = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Retire Space", role: .destructive) {
                if let target = router.closingSpace {
                    router.closingSpace = nil
                    Task {
                        let res = await store.closeSpace(target, force: false)
                        if res.needsForceConfirm {
                            router.forceCloseSpace = target
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                router.closingSpace = nil
            }
        } message: {
            Text("Ends its agents and closes the workspace in Herdr. To only take it out of the inbox, settle it instead. Desk asks again before it stops active work.")
        }
        .confirmationDialog(
            "Force-Close Active Space \(router.forceCloseSpace?.label ?? "")?",
            isPresented: Binding(
                get: { router.forceCloseSpace != nil },
                set: { if !$0 { router.forceCloseSpace = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Force Close", role: .destructive) {
                if let target = router.forceCloseSpace {
                    router.forceCloseSpace = nil
                    Task { _ = await store.closeSpace(target, force: true) }
                }
            }
            Button("Cancel", role: .cancel) {
                router.forceCloseSpace = nil
            }
        } message: {
            Text("This Space still has an active working pane. Force-closing terminates its running session.")
        }
    }

    private func workspace(_ fit: SidebarFit) -> some View {
        MacEdgeSlide(
            edge: .leading,
            panelWidth: CGFloat(fit.spaces) + MacEdgeResizeDivider.hitWidth,
            isOpen: router.isSidebarExpanded
        ) {
            VStack(spacing: 0) {
                MacOperationsTopHeaderBar(
                    store: store,
                    router: router,
                    updater: updater,
                    isViewingSpace: isViewingSpace,
                    isAgendaRailExpanded: $router.isAgendaRailExpanded,
                    isSidebarExpanded: $router.isSidebarExpanded
                )

                splitAwareDetailContainer(fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Compact active-call bar isolated from MacWorkspaceView.body
                MacActiveVoiceBarHost(store: store)
            }
            .background(palette.canvas)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } panel: {
            HStack(spacing: 0) {
                MacSidebarView(store: store, router: router)
                    .frame(width: CGFloat(fit.spaces))
                    .tourRegion(.spaces, isVisible: router.isSidebarExpanded)
                resizeDivider(.spaces, fit)
                    .background(palette.sidebarBG)
                    .tourRegion(.sidebarEdge, isVisible: router.isSidebarExpanded)
            }
            .modifier(MacClosedPanel(isClosed: !router.isSidebarExpanded))
        }
    }

    private func resizeDivider(_ sidebar: WorkspaceSidebars.Sidebar, _ fit: SidebarFit) -> some View {
        MacEdgeResizeDivider(sidebar: sidebar, fit: fit, widths: $sidebarWidths, isMoving: $isDividerMoving) {
            sidebarWidths.save($0, to: .standard)
            router.tour.record(.resizedSidebar)
        }
    }

    /// The open file preview, or the closed one while it slides away. A privacy lock takes it off the screen
    /// at once.
    private var shownFilePreview: MacShownFilePreview? {
        if let open = openFilePreview { return open }
        guard let last = lastFilePreview, last.privateContentRevision == store.privateContentRevision else { return nil }
        return last
    }

    private var openFilePreview: MacShownFilePreview? {
        store.activeFilePreviewRequest.map {
            MacShownFilePreview(
                request: $0,
                sessionID: store.filePreviewSessionID,
                privateContentRevision: store.privateContentRevision
            )
        }
    }

    /// Docked 50/50 resizable split-screen container. `detailContent` stays mounted in the same place across
    /// split open/close, Split <-> Full Width toggles, and Space switches, keeping Feed scroll position,
    /// composer drafts, and SwiftTerm PTY completely intact.
    private func splitAwareDetailContainer(_ fit: SidebarFit) -> some View {
        let isOpen = router.isFilePreviewOpen
        let isFull = isOpen && isFilePreviewFullWidth

        return GeometryReader { geo in
            let dividerW = MacSplitResizeDivider.hitWidth
            let split = SplitPreviewWidths(
                containerWidth: Double(geo.size.width),
                fraction: Double(filePreviewSplitFraction),
                dividerWidth: Double(dividerW)
            )
            let laneW = CGFloat(split.preview) + dividerW

            // Keep the Feed's split width even in Full Width mode so hidden SwiftTerm never resizes the
            // shared PTY to 0 columns, while disabling focus, hit testing, and accessibility.
            MacEdgeSlide(
                edge: .trailing,
                panelWidth: isFilePreviewFullWidth ? max(laneW, geo.size.width) : laneW,
                laneWidth: laneW,
                isOpen: isOpen
            ) {
                detailContent(fit)
                    .clipped()
                    .opacity(isFull ? 0 : 1)
                    .disabled(isFull)
                    .allowsHitTesting(!isFull)
                    .accessibilityHidden(isFull)
                    .deskSurfaceCovered(when: isFull)
                    .environment(\.isTourAreaCovered, isFull)
            } panel: {
                if let preview = shownFilePreview {
                    HStack(spacing: 0) {
                        if !isFilePreviewFullWidth {
                            MacSplitResizeDivider(
                                totalWidth: geo.size.width,
                                minLeftWidth: CGFloat(split.minimumContent),
                                minRightWidth: CGFloat(split.minimumPreview),
                                splitFraction: $filePreviewSplitFraction,
                                isMoving: $isDividerMoving
                            )
                        }
                        MacSplitFilePreviewPane(
                            store: store,
                            request: preview.request,
                            sessionID: preview.sessionID,
                            isFullWidth: $isFilePreviewFullWidth,
                            onClose: { store.closeFilePreview() }
                        )
                    }
                    .modifier(MacClosedPanel(isClosed: !isOpen))
                }
            }
            .coordinateSpace(name: "macSplitContainer")
        }
        .onChange(of: isFilePreviewFullWidth) { _, expanded in
            if expanded {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
        // Asking for Roadmap or File Map under a Full Width preview would show nothing: the preview goes back
        // to Split, and the page beside it is on screen.
        .onChange(of: router.topLevelRequests) { isFilePreviewFullWidth = false }
        .onChange(of: openFilePreview, initial: true) { previous, open in
            guard let open else { return }
            // Every preview opens split, also when the last one is still leaving in Full Width.
            if previous == nil { isFilePreviewFullWidth = false }
            lastFilePreview = open
        }
        .task(id: isOpen) {
            guard !isOpen, lastFilePreview != nil else { return }
            try? await Task.sleep(for: .seconds(SidebarSlidePolicy.duration(reduceMotion: reduceMotion) ?? 0))
            // A file opened at this very moment is not the one that was leaving.
            guard !Task.isCancelled, openFilePreview == nil else { return }
            lastFilePreview = nil
            isFilePreviewFullWidth = false
        }
    }

    private var isViewingSpace: Bool {
        switch router.destination {
        case .space, .none:
            return true
        case .roadmap, .files:
            return false
        }
    }

    private var isFeedActive: Bool {
        let isFilePreviewCoveringFeed = store.activeFilePreviewRequest != nil && isFilePreviewFullWidth
        return isViewingSpace && store.selectedTab == .feed && !isFilePreviewCoveringFeed
    }

    @ViewBuilder
    private func detailContent(_ fit: SidebarFit) -> some View {
        ZStack {
            // Keep the feed and rail mounted across Roadmap and Files switches so Feed scroll position and
            // unsent drafts are preserved seamlessly. Hidden chrome keeps the same width.
            MacEdgeSlide(
                edge: .trailing,
                panelWidth: CGFloat(fit.agenda),
                isOpen: router.isAgendaRailExpanded
            ) {
                spaceWorkspaceColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } panel: {
                MacAgendaRail(store: store, router: router)
                    // Beside the divider's hairline. The rest of its strip lies over the rail's own margin.
                    .padding(.leading, 1)
                    .background(palette.surface)
                    .overlay(alignment: .leading) { resizeDivider(.agenda, fit) }
                    .modifier(MacClosedPanel(isClosed: !router.isAgendaRailExpanded))
                    .tourRegion(.agenda, isVisible: router.isAgendaRailExpanded && isViewingSpace)
            }
            .opacity(isViewingSpace ? 1 : 0)
            .allowsHitTesting(isViewingSpace)
            .disabled(!isViewingSpace)
            .accessibilityHidden(!isViewingSpace)
            .deskSurfaceCovered(when: !isViewingSpace)

            switch router.destination {
            case .roadmap:
                MacRoadmapView(store: store, router: router)
                    .zIndex(2)
            case .files:
                MacMasterFilesView(store: store)
                    .zIndex(2)
            case .space, .none:
                EmptyView()
            }
        }
    }

    private var spaceWorkspaceColumn: some View {
        VStack(spacing: 0) {
            MacSpaceTopBar(
                store: store,
                router: router,
                isViewingSpace: isViewingSpace
            )

            MacCrossSpaceBlockerBanner(store: store, router: router)

            MacRolloverBannerView(store: store, router: router)

            MacOfflineBanner(store: store)

            // Keep MacFeedView mounted across Feed <-> Terminal and top-nav switches so
            // ScrollView scroll offset stays intact; when `isActive == false`, MacFeedView freezes its
            // render state and unsubscribes from `SpaceFeedSlice` / `DeskStore` so hidden CPU is 0%
            // (composer drafts remain persisted in `store.composerDrafts`).
            // Keep MacTerminalView conditional so its WebSocket disconnects cleanly when inactive.
            ZStack {
                MacFeedWidthHold(isDividerMoving: isDividerMoving, isVisible: isFeedActive) {
                    MacFeedView(
                        store: store,
                        router: router,
                        isActive: isFeedActive
                    )
                    .equatable()
                }
                .environment(\.isTourAreaCovered, !isFeedActive)
                .environment(\.openURL, resolvedFeedOpenURLAction())
                .opacity(store.selectedTab == .feed ? 1 : 0)
                .deskSurfaceCovered(when: store.selectedTab != .feed)
                .allowsHitTesting(isFeedActive)
                .disabled(!isFeedActive)
                .accessibilityHidden(!isFeedActive)
                .zIndex(store.selectedTab == .feed ? 1 : 0)

                if isViewingSpace && store.selectedTab == .terminal {
                    MacTerminalHostView(store: store)
                        .zIndex(2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Tells the tour what the person did, whichever way they did it: the button, its shortcut or the menu.
private struct MacTourTasks: ViewModifier {
    let store: DeskStore
    let router: DeskMacRouter

    func body(content: Content) -> some View {
        content
            // Not the terminal icon beside it: that one makes something at once.
            .onChange(of: router.showCreateSpace) { _, isOpen in
                if isOpen { router.tour.record(.openedNewSpace) }
            }
            .onChange(of: router.showSettings) { _, isOpen in
                if isOpen { router.tour.record(.openedSettings) }
            }
            // Apart, because a preview may be open already when the person clicks File Map.
            .onChange(of: router.destination == .files) { _, isOpen in
                if isOpen { router.tour.record(.openedFileMap) }
            }
            .onChange(of: store.activeFilePreviewRequest != nil) { _, isOpen in
                if isOpen { router.tour.record(.openedFileMap) }
            }
            .onChange(of: store.appearance) { router.tour.record(.changedAppearance) }
            .onChange(of: router.tour.isPresented ? router.tour.stop.id : nil) { old, new in
                router.tourMoved(from: old, to: new, store: store)
            }
    }
}

/// Isolated active-call bar host so voice session state ticks never invalidate `MacWorkspaceView.body`.
private struct MacActiveVoiceBarHost: View {
    let store: DeskStore

    var body: some View {
        if store.voice.isOpen || store.voice.busyTakeoverPending || store.voice.pendingConfirm != nil {
            MacActiveVoiceBar(store: store)
        }
    }
}

/// "Connection lost" strip with Retry. Waits a moment before it shows: most drops reconnect at once, and a
/// strip that flashes in and out would push the Feed below it down and up again.
private struct MacOfflineBanner: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette
    @State private var isOverdue = false

    private static let showDelay: Duration = .seconds(1.8)

    private var isOffline: Bool {
        store.connectionError != nil && !store.isConnected
    }

    var body: some View {
        // A stack, not a Group: the task needs a view to hang on while there is nothing to show.
        VStack(spacing: 0) {
            if isOverdue, isOffline, let err = store.connectionError {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.waiting)
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Retry") {
                        Task { await store.refreshNow() }
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.accent)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(palette.waiting.opacity(0.10))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                }
            }
        }
        .task(id: isOffline) {
            isOverdue = false
            guard isOffline else { return }
            try? await Task.sleep(for: Self.showDelay)
            guard !Task.isCancelled else { return }
            isOverdue = true
        }
    }
}

/// Isolated rollover status banner so `MacWorkspaceView.body` never observes `store.currentSpace`.
private struct MacRolloverBannerView: View {
    let store: DeskStore
    let router: DeskMacRouter
    @Environment(\.deskPalette) private var palette

    var body: some View {
        if store.isRollingOver {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Rolling over \(store.rollingOverSpaceLabel ?? store.currentFeedSlice?.label ?? "Lead")...")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Text("Starting fresh lead session")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(palette.accent.opacity(0.11))
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.accent.opacity(0.28)).frame(height: 1)
            }
        } else if let space = store.chrome.currentSpace,
                  let banner = space.rolloverBanner(staleAgySpaceKey: store.voice.staleAgySpaceKey)
        {
            RolloverBannerView(content: banner, isDisabled: store.isRollingOver) {
                router.rolloverConfirmSpace = store.liveSpace(forKey: space.spaceKey)
            }
        }
    }
}

/// Isolated terminal host reading fine-grained `SpaceFeedSlice` + `selectedPaneId` instead of `store.snapshot`.
private struct MacTerminalHostView: View {
    let store: DeskStore

    var body: some View {
        let slice = store.currentFeedSlice
        let resolvedPaneId: String? = {
            if let selected = store.selectedPaneId, slice?.paneTitlesById[selected] != nil {
                return selected
            }
            return slice?.activePaneId
        }()
        let resolvedTitle = resolvedPaneId.flatMap { slice?.paneTitlesById[$0] } ?? ""
        MacTerminalView(
            store: store,
            paneId: resolvedPaneId,
            paneTitle: resolvedTitle
        )
    }
}

/// Isolated operations header. Navigation stays small while fleet telemetry remains visible at a glance.
/// so `store.snapshot` reads here never invalidate `MacWorkspaceView` or `MacFeedView`.
private struct MacOperationsTopHeaderBar: View {
    let store: DeskStore
    @Bindable var router: DeskMacRouter
    @Bindable var updater: MacUpdateManager
    let isViewingSpace: Bool
    @Binding var isAgendaRailExpanded: Bool
    @Binding var isSidebarExpanded: Bool
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacOperationsTopHeaderBar")
        // Stored chrome facts only (never `store.snapshot`): Space feed updates do not re-run this bar.
        let chrome = store.chrome
        let waitingSpaces = chrome.waitingSpaces

        HStack(spacing: 8) {
            Button {
                isSidebarExpanded.toggle()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isSidebarExpanded ? palette.inkPrimary : palette.inkSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help(isSidebarExpanded ? "Hide Spaces sidebar" : "Show Spaces sidebar")

            HStack(spacing: 2) {
                // 1. Active Space / Spaces
                Button {
                    if let target = chrome.currentSpace ?? chrome.sortedSpaces.first {
                        router.destination = .space(target.spaceKey)
                    } else {
                        router.destination = nil
                    }
                } label: {
                    HStack(spacing: 5.5) {
                        if let current = chrome.currentSpace {
                            Circle()
                                .fill(palette.color(for: current.status))
                                .frame(width: 6.5, height: 6.5)
                            Text(current.label)
                                .font(.system(size: 11.5, weight: isViewingSpace ? .semibold : .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 160, alignment: .leading)
                        } else {
                            Image(systemName: "rectangle.stack")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Spaces")
                                .font(.system(size: 11.5, weight: isViewingSpace ? .semibold : .medium))
                        }
                    }
                    .foregroundStyle(isViewingSpace ? palette.inkPrimary : palette.inkSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(
                        isViewingSpace ? palette.surfaceElevated : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isViewingSpace ? palette.hairlineStrong : Color.clear, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Active Space (⌘1..⌘9)")

                // Lanes-only Roadmap and the cross-project Files are top-level destinations.
                topNavItem(
                    title: "Roadmap",
                    icon: "calendar.day.timeline.left",
                    badgeCount: 0,
                    statusDot: nil,
                    isSelected: router.destination == .roadmap,
                    tooltip: "Roadmap (⌘⇧R)"
                ) {
                    router.openTopLevel(.roadmap)
                }
                .tourRegion(.roadmap)

                topNavItem(
                    title: "File Map",
                    icon: "folder",
                    badgeCount: 0,
                    statusDot: nil,
                    isSelected: router.destination == .files,
                    tooltip: "File Map across every project (⌘⇧F)"
                ) {
                    router.openTopLevel(.files)
                }
                .tourRegion(.fileMap)
            }
            .padding(2.5)
            .background(palette.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )

            // Lowest layout priority: the strip compresses (ViewThatFits) before the buttons clip.
            MacTelemetryHeaderStrip(store: store) { router.tour.record(.openedStats) }
                .frame(minWidth: 0, maxWidth: .infinity)
                .layoutPriority(-1)

            HStack(spacing: 5) {
                if let nextWaiting = chrome.nextWaitingSpace(excluding: isViewingSpace ? store.selectedSpaceKey : nil) {
                    let isBlocked = nextWaiting.kind == .blocked
                    Button {
                        router.jumpToNextWaitingSpace(store: store)
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(isBlocked ? palette.blocked : palette.working)
                                .frame(width: 5.5, height: 5.5)
                            Text(waitingSpaces.count > 1 ? "Next (\(waitingSpaces.count))" : "Next")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(palette.inkPrimary)
                        }
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 3.5)
                        .background(
                            (isBlocked ? palette.blocked : palette.working).opacity(0.14),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                (isBlocked ? palette.blocked : palette.working).opacity(0.40),
                                lineWidth: 1
                            )
                        )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                    .help("Jump to next waiting Space: \(nextWaiting.label) (⌘⇧U)")
                }

                if updater.shouldShowToolbarPill {
                    updateToolbarPill
                }

                // Same stored count as the rail's Needs You section (`AgendaNeedsYouSection`).
                let needsYouCount = chrome.queue.needsYouCount
                if needsYouCount > 0 {
                    Button {
                        router.revealAgendaNeedsYou()
                        if !isViewingSpace {
                            if let target = chrome.currentSpace ?? chrome.sortedSpaces.first {
                                router.selectSpace(byKey: target.spaceKey, store: store, tab: .feed)
                            } else {
                                // No Space to select: still leave Roadmap or Files so the rail is visible.
                                router.destination = nil
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Needs \(needsYouCount)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced).monospacedDigit())
                        }
                        .foregroundStyle(chrome.queue.hasBlockedSpace ? palette.blocked : palette.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background((chrome.queue.hasBlockedSpace ? palette.blocked : palette.accent).opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Open Needs You in the telemetry and agenda rail")
                }

                if isViewingSpace {
                    Button {
                        isAgendaRailExpanded.toggle()
                    } label: {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isAgendaRailExpanded ? palette.inkPrimary : palette.inkSecondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(isAgendaRailExpanded ? "Hide telemetry and agenda rail" : "Show telemetry and agenda rail")
                }

                Button {
                    router.showBookmarks = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: store.hasVisibleBookmarks ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(store.hasVisibleBookmarks ? palette.accent : palette.inkSecondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())

                        if store.hasVisibleBookmarks {
                            Circle()
                                .fill(palette.accent)
                                .frame(width: 5, height: 5)
                                .offset(x: -1, y: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help("Bookmarks (⌘⇧B)")

                Button {
                    router.tour.open()
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(TourCopy.helpButton)
                .accessibilityLabel(TourCopy.helpButton)
            }
            // The action buttons never compress or clip; the telemetry strip gives way first.
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.top, 24)
        .padding(.bottom, 7)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private func topNavItem(
        title: String,
        icon: String,
        badgeCount: Int,
        badgeColor: Color? = nil,
        badgeForeground: Color = .black,
        statusDot: Color?,
        isSelected: Bool,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)

                Text(title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
                    .lineLimit(1)

                if badgeCount > 0 {
                    Text("\(badgeCount)")
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(badgeForeground)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 0.5)
                        .background(badgeColor ?? palette.accent, in: Capsule())
                } else if let statusDot {
                    Circle()
                        .fill(statusDot)
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                isSelected ? palette.surfaceElevated : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isSelected ? palette.hairlineStrong : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    @ViewBuilder
    private var updateToolbarPill: some View {
        Button {
            updater.openUpdateSheet()
        } label: {
            HStack(spacing: 5) {
                switch updater.state {
                case .available(let release):
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text("Update \(release.displayVersion)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)
                case .downloading(_, let progress):
                    ProgressView()
                        .controlSize(.mini)
                    Text("Updating \(Int((progress * 100).rounded()))%")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                case .verifying:
                    ProgressView()
                        .controlSize(.mini)
                    Text("Verifying...")
                        .font(.system(size: 11.5, weight: .medium))
                case .installing:
                    ProgressView()
                        .controlSize(.mini)
                    Text("Relaunching...")
                        .font(.system(size: 11.5, weight: .medium))
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text("Update Failed")
                        .font(.system(size: 11.5, weight: .medium))
                case .idle, .checking, .upToDate:
                    EmptyView()
                }
            }
            .foregroundStyle(isFailedUpdateState ? palette.blocked : palette.accent)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                (isFailedUpdateState ? palette.blocked : palette.accent).opacity(0.14),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder((isFailedUpdateState ? palette.blocked : palette.accent).opacity(0.32), lineWidth: 1)
            )
        }
        .buttonStyle(MacScalePressButtonStyle())
        .help("Review and install Desk macOS update")
    }

    private var isFailedUpdateState: Bool {
        if case .failed = updater.state { return true }
        return false
    }
}

/// Isolated Space top header bar. Reads the current Space's stored chrome summary (never
/// `store.snapshot`), so feed updates do not re-run it, nor `MacWorkspaceView` or `MacFeedView`.
private struct MacSpaceTopBar: View {
    let store: DeskStore
    @Bindable var router: DeskMacRouter
    let isViewingSpace: Bool
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacSpaceTopBar")
        let current = store.chrome.currentSpace
        HStack(spacing: 8) {
            // Left: Space title + status dot + folded inline Model/Effort/Context % pill
            if let space = current {
                let currentPane = space.resolvedPane(id: store.selectedPaneId)
                let metadata = store.showSessionMetadataStrip
                    ? space.metadata(forPaneId: store.selectedPaneId)
                    : .empty

                HStack(spacing: 7) {
                    Circle()
                        .fill(palette.color(for: space.status))
                        .frame(width: 7, height: 7)

                    Text(space.label)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                        .layoutPriority(1)

                    if space.isVoiceSealed {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.inkTertiary)
                            .help("Private local Space: audio stays on the Mac, so Live Voice is off")
                    }

                    if space.isActivelyWorking {
                        Text("Working")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.working)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.working.opacity(0.13), in: Capsule())
                    }

                    if space.panes.count > 1 {
                        Menu {
                            ForEach(space.panes) { pane in
                                Button {
                                    store.selectPane(pane)
                                } label: {
                                    HStack {
                                        Text("\(pane.paneId) • \(pane.title)")
                                        if pane.paneId == currentPane?.paneId {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(currentPane?.paneId ?? "Pane")
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .foregroundStyle(palette.inkSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    // Folded inline Model + Effort + Context % pill
                    if !metadata.isEmpty {
                        headerInlineMetadataPill(metadata)
                    }
                }
            } else {
                Text("Desk")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
            }

            Spacer(minLength: 6)

            // Center/Right: Compact segmented tab bar (Feed | Terminal)
            compactHeaderTabBar
                .tourRegion(.feedSwitch, isVisible: isViewingSpace)

            // Space-specific right-side utility actions
            HStack(spacing: 4) {
                if let space = current, space.canRollOver, let candidate = space.rolloverCandidate {
                    Button {
                        router.rolloverConfirmSpace = store.liveSpace(forKey: space.spaceKey)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("Roll Over")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.accent, in: Capsule())
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                    .disabled(store.isRollingOver)
                    .help(
                        space.rolloverBanner(staleAgySpaceKey: store.voice.staleAgySpaceKey)?.restoresLiveVoice == true
                            ? RolloverBannerContent.liveVoiceRefreshTitle
                            : "Roll over \(space.label): \(candidate.reason)"
                    )
                }

                if let space = current, space.canRollOver || !space.isProtectedSystemSpace {
                    Menu {
                        if space.canRollOver {
                            Button {
                                router.rolloverConfirmSpace = store.liveSpace(forKey: space.spaceKey)
                            } label: {
                                Label("Roll Over Lead", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(store.isRollingOver)
                        }
                        if !space.isProtectedSystemSpace {
                            Button {
                                router.renamingSpace = store.liveSpace(forKey: space.spaceKey)
                            } label: {
                                Label("Rename Space...", systemImage: "pencil")
                            }
                            Divider()
                            Button(role: .destructive) {
                                router.closingSpace = store.liveSpace(forKey: space.spaceKey)
                            } label: {
                                Label("Retire Space...", systemImage: "archivebox")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.inkSecondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Session actions for \(space.label)")
                }

                Button {
                    Task { await store.refreshNow() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Refresh (⌘R)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private var compactHeaderTabBar: some View {
        HStack(spacing: 2) {
            ForEach(SpaceTab.allCases) { tab in
                let isSelected = isViewingSpace && store.selectedTab == tab
                Button {
                    store.selectedTab = tab
                    if let current = store.chrome.currentSpace {
                        router.destination = .space(current.spaceKey)
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(
                            isSelected ? palette.surfaceElevated : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                .strokeBorder(isSelected ? palette.hairlineStrong : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(palette.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func headerInlineMetadataPill(_ summary: SessionMetadataSummary) -> some View {
        let ctxColor: Color = {
            switch summary.contextSeverity {
            case .normal: return palette.inkSecondary
            case .warning: return palette.waiting
            case .critical: return palette.blocked
            }
        }()

        let tooltipParts: [String] = [
            summary.primaryModelHeadline,
            summary.contextLabel,
            summary.gitBranch.map { "branch: \($0)" },
            summary.fullCwd ?? summary.folderName,
            summary.quotaLabel.map { "quota: \($0)" },
            summary.activeOffload.map { "offload: \($0)" },
        ].compactMap { $0 }

        HStack(spacing: 5) {
            if summary.primaryModelHeadline != nil || summary.contextCompactLabel != nil {
                HStack(spacing: 4.5) {
                    if let headline = summary.primaryModelHeadline {
                        Text(headline)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    if summary.primaryModelHeadline != nil && summary.contextCompactLabel != nil {
                        Text("·")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.inkTertiary)
                    }
                    if let ctx = summary.contextCompactLabel {
                        HStack(spacing: 3) {
                            if summary.contextSeverity != .normal {
                                Circle()
                                    .fill(ctxColor)
                                    .frame(width: 5, height: 5)
                            }
                            Text(ctx)
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced).monospacedDigit())
                                .foregroundStyle(ctxColor)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, 7.5)
                .padding(.vertical, 2.5)
                .background(
                    summary.contextSeverity == .critical
                        ? palette.blocked.opacity(0.14)
                        : (summary.contextSeverity == .warning ? palette.waiting.opacity(0.12) : palette.surfaceElevated),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        summary.contextSeverity == .critical
                            ? palette.blocked.opacity(0.38)
                            : (summary.contextSeverity == .warning ? palette.waiting.opacity(0.32) : palette.hairline),
                        lineWidth: 1
                    )
                )
                .help(tooltipParts.joined(separator: " • "))
            }

            if let offload = summary.activeOffload {
                HStack(spacing: 3) {
                    Image(systemName: "bolt.horizontal.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                    Text(offload)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(palette.voiceActive)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(palette.voiceActive.opacity(0.13), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.voiceActive.opacity(0.30), lineWidth: 1))
                .help("Active offloaded job: \(offload)")
            }
        }
    }
}

/// Pure Spaces-only left sidebar (all approvals, decisions, and review items live in top-bar `Agenda`).
private struct MacSidebarView: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette
    @State private var dropTargetWorkspaceId: String?
    @State private var groupPrompt: SpaceGroupPrompt?

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacSidebarView")
        VStack(spacing: 0) {
            // Subtle Brand Logo + Quick Jump trigger
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image("DeskLogo")
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(
                                    palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10),
                                    lineWidth: 1
                                )
                        )
                        .accessibilityHidden(true)

                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("DESK")
                            .font(.system(size: 12.5, weight: .bold))
                            .tracking(1.6)
                            .foregroundStyle(palette.inkPrimary)
                            .fixedSize()

                        if let versionBadge = FleetDashboardFormatter.liveAppVersionBadge() {
                            Text(versionBadge)
                                .font(.system(size: 10, weight: .medium, design: .monospaced).monospacedDigit())
                                .foregroundStyle(palette.inkTertiary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                if !store.isConnected {
                    Circle()
                        .fill(palette.waiting)
                        .frame(width: 6.5, height: 6.5)
                        .help("Reconnecting to Desk v2")
                }

            }
            .padding(.horizontal, 14)
            .padding(.top, 24)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("SPACES")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(1.0)
                            .foregroundStyle(palette.inkTertiary)
                        Spacer()
                        if store.hasSpaceGroups, !store.railPreferences.isFlat {
                            NewGroupButton(size: 20) { groupPrompt = .create(spaceKey: nil) }
                                .font(.system(size: 11, weight: .semibold))
                                .buttonStyle(.plain)
                        }
                        if store.hasSpaceInbox {
                            FlatListToggle(store: store, size: 20)
                                .font(.system(size: 11, weight: .semibold))
                                .buttonStyle(.plain)
                        }
                        Button {
                            Task { await store.createTerminal() }
                        } label: {
                            Image(systemName: "terminal")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.inkSecondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isCreatingTerminal)
                        .help("\(PlainTerminalCopy.newTerminal) (⇧⌘T)")
                        .accessibilityLabel(PlainTerminalCopy.newTerminal)
                        .tourRegion(.newSpace, isVisible: router.isSidebarExpanded)
                        Button {
                            router.showCreateSpace = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.inkSecondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("New Space (⌘N)")
                        .tourRegion(.newSpace, isVisible: router.isSidebarExpanded)
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)

                    // Crisp one-line fleet rollup strip in Spaces header
                    let rollup = store.chrome.fleetRollup
                    HStack(spacing: 5) {
                        Circle()
                            .fill(
                                rollup.blockedCount > 0
                                    ? palette.blocked
                                    : (rollup.doneUnreadCount > 0 ? palette.working : (rollup.workingCount > 0 ? palette.accent : palette.inkTertiary))
                            )
                            .frame(width: 5.5, height: 5.5)
                        Text(rollup.formattedText)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(rollup.isAllQuiet ? palette.inkTertiary : palette.inkSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                    }
                    .help(rollup.formattedText)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 5)

                    let orderedSpaces = store.chrome.sortedSpaces
                    if orderedSpaces.isEmpty {
                        Text(store.isConnected ? "No active Spaces" : "Connecting...")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.inkTertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    } else if let sections = store.chrome.inboxSections, !store.railPreferences.isFlat {
                        // ⌘1 to ⌘9 keep the fixed order of the flat list, whatever section a Space is in.
                        let places = Dictionary(orderedSpaces.enumerated().map { ($1.spaceKey, $0) }, uniquingKeysWith: { first, _ in first })
                        SpaceInboxSectionsView(
                            sections: sections,
                            preferences: store.railPreferences,
                            onChangePreferences: { store.setRailPreferences($0) },
                            groupActions: SpaceGroupActions(store: store) { groupPrompt = $0 }
                        ) { spaceKey in
                            if let summary = store.chrome.summary(for: spaceKey), let index = places[spaceKey] {
                                row(summary, index: index, totalCount: orderedSpaces.count, canReorder: false)
                            }
                        }
                    } else {
                        ForEach(Array(orderedSpaces.enumerated()), id: \.element.spaceKey) { index, summary in
                            row(summary, index: index, totalCount: orderedSpaces.count, canReorder: true)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            // Sidebar Footer: Connection Status + Theme Toggle + Settings
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.isConnected ? palette.working : palette.waiting)
                        .frame(width: 7, height: 7)
                    Text(store.isLocalLoopbackSession ? "Local Mac" : (store.isConnected ? "Tailscale" : "Reconnecting"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                }
                .help(store.serverURLString)

                Spacer()

                Button {
                    store.setAppearance(store.appearance == .studioDark ? .warmLight : .studioDark)
                } label: {
                    Image(systemName: palette.isDark ? "sun.max" : "moon")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Toggle Studio Dark / Warm Light (⌘⇧A)")
                .tourRegion(.appearance, isVisible: router.isSidebarExpanded)

                Button {
                    router.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Settings & Pairing (⌘,)")
                .tourRegion(.settings, isVisible: router.isSidebarExpanded)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .background(palette.sidebarBG)
        .modifier(SpaceGroupPrompts(store: store, prompt: $groupPrompt))
    }

    /// Each row observes only its own Space summary: a change in one Space re-runs that row alone, and
    /// feed-only updates re-run none.
    private func row(_ summary: SpaceChromeSummary, index: Int, totalCount: Int, canReorder: Bool) -> some View {
        MacSidebarSpaceRow(
            store: store,
            router: router,
            space: summary,
            index: index,
            totalCount: totalCount,
            canReorder: canReorder,
            canGroup: !canReorder && store.hasSpaceGroups,
            shortcutIndex: index < 9 ? index + 1 : nil,
            isDropTarget: dropTargetWorkspaceId == summary.workspaceId,
            setDropTarget: { workspaceId, targeted in
                if targeted {
                    dropTargetWorkspaceId = workspaceId
                } else if dropTargetWorkspaceId == workspaceId {
                    dropTargetWorkspaceId = nil
                }
            },
            onGroupPrompt: { groupPrompt = $0 }
        )
        .equatable()
    }
}

/// One sidebar Space row. Reads its own `SpaceChromeSummary` only, so it re-runs when that Space's
/// chrome-facing fields change (status, label, attention, metadata), never on feed-only updates.
/// Equatable on its plain inputs so a parent re-run with the same inputs skips the row.
private struct MacSidebarSpaceRow: View, Equatable {
    let store: DeskStore
    let router: DeskMacRouter
    let space: SpaceChromeSummary
    let index: Int
    let totalCount: Int
    /// Only the flat list has an order of its own to change.
    let canReorder: Bool
    /// In the inbox a Space is dragged into a group instead.
    let canGroup: Bool
    let shortcutIndex: Int?
    let isDropTarget: Bool
    let setDropTarget: (_ workspaceId: String, _ targeted: Bool) -> Void
    let onGroupPrompt: (SpaceGroupPrompt) -> Void
    @Environment(\.deskPalette) private var palette
    @State private var isHovered = false

    nonisolated static func == (lhs: MacSidebarSpaceRow, rhs: MacSidebarSpaceRow) -> Bool {
        lhs.space === rhs.space
            && lhs.index == rhs.index
            && lhs.totalCount == rhs.totalCount
            && lhs.canReorder == rhs.canReorder
            && lhs.canGroup == rhs.canGroup
            && lhs.shortcutIndex == rhs.shortcutIndex
            && lhs.isDropTarget == rhs.isDropTarget
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacSidebarSpaceRow")
        let isSelected: Bool = {
            if case .space(let key) = router.destination { return key == space.spaceKey }
            return false
        }()
        let isVoiceTarget = store.voice.isOpen && store.voice.targetSpaceKey == space.spaceKey
        // A settled Space asks for nothing.
        let attention = space.settledOutcome == nil ? space.attention : nil
        let hasCue = attention != nil || space.openDecisionCount > 0
        let showsChips = isHovered && store.hasSpaceInbox && space.settledOutcome == nil
        let showPreview = store.showSpacePreviewAndBranch
        let meta = space.primaryPaneMetadata
        let cleanBranch = showPreview ? meta.gitBranch : nil
        let cleanLastLine = showPreview ? space.lastLine?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let groupTag = canGroup ? space.awayFromGroup : nil
        let hasSidebarMetaRow = groupTag != nil || meta.primaryModelHeadline != nil || meta.contextCompactLabel != nil || (cleanBranch?.isEmpty == false)
        let rowBorderColor: Color = {
            if let attention {
                return attention == .blocked ? palette.blocked.opacity(0.48) : palette.working.opacity(0.45)
            }
            return isSelected ? palette.hairline : Color.clear
        }()

        return Button {
            if let live = store.liveSpace(forKey: space.spaceKey) {
                router.selectSpace(live, store: store)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    ZStack {
                        if let attention {
                            Circle()
                                .stroke(
                                    attention == .blocked ? palette.blocked.opacity(0.55) : palette.working.opacity(0.55),
                                    lineWidth: 1.4
                                )
                                .frame(width: 11.5, height: 11.5)
                        }
                        Circle()
                            .fill(attention == .doneUnread ? palette.working : palette.color(for: space.status))
                            .frame(width: 7, height: 7)
                    }
                    .frame(width: 12, height: 12)

                    Text(space.label)
                        .font(.system(size: 13, weight: isSelected || space.isAthena || attention != nil ? .semibold : .regular))
                        .foregroundStyle(isSelected || attention != nil ? palette.inkPrimary : palette.inkSecondary)
                        .lineLimit(1)

                    if space.isVoiceSealed {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(palette.inkTertiary)
                    }

                    if isVoiceTarget {
                        Image(systemName: "waveform")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.voiceActive)
                    }

                    Spacer(minLength: 4)

                    if showsChips {
                        // The chips lie over the row, as a button inside this button would not get the click.
                        SpaceOutcomeChips(isCompact: true, isBusy: false, onChoose: { _ in }).hidden()
                    } else if let outcome = space.settledOutcome {
                        Image(systemName: outcome.symbolName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.color(for: outcome))
                            .help("Settled as \(outcome.title)")
                    } else if attention == .blocked {
                        Circle()
                            .fill(palette.blocked)
                            .frame(width: 6, height: 6)
                    } else if space.openDecisionCount > 0 {
                        Text("\(space.openDecisionCount)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(palette.accent, in: Capsule())
                    } else if attention == .doneUnread {
                        Text("Done")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(palette.working, in: Capsule())
                    } else if !hasCue, let shortcutIndex {
                        Text("⌘\(shortcutIndex)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.inkTertiary.opacity(0.65))
                    }
                }

                if hasSidebarMetaRow {
                    HStack(spacing: 5) {
                        if let groupTag {
                            SpaceGroupTag(name: groupTag, isWaiting: !space.isPinned && space.settledOutcome == nil)
                        }

                        if let headline = meta.primaryModelHeadline {
                            Text(headline)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(palette.inkTertiary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }

                        if let ctxCompact = meta.contextCompactLabel {
                            Text(ctxCompact)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                                .foregroundStyle(sidebarContextColor(for: meta.contextSeverity))
                                .fixedSize()
                        }

                        if let cleanBranch, !cleanBranch.isEmpty {
                            HStack(spacing: 2.5) {
                                Image(systemName: "arrow.triangle.branch")
                                    .font(.system(size: 8, weight: .semibold))
                                Text(cleanBranch)
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(palette.inkTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(palette.surfaceMuted.opacity(0.85), in: Capsule())
                        }
                    }
                    .padding(.leading, 20)
                }

                if let cleanLastLine, !cleanLastLine.isEmpty {
                    Text(cleanLastLine)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 20)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, (hasSidebarMetaRow || (cleanLastLine?.isEmpty == false)) ? 7.5 : 6.5)
            .background(
                isSelected ? palette.surfaceElevated : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(rowBorderColor, lineWidth: attention != nil ? 1.2 : 1)
            )
            .overlay(alignment: .top) {
                if isDropTarget {
                    Capsule()
                        .fill(palette.accent)
                        .frame(height: 2.5)
                        .padding(.horizontal, 6)
                        .offset(y: -1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if showsChips {
                SpaceOutcomeChips(isCompact: true, isBusy: store.inboxInFlight.contains(space.spaceKey)) { outcome in
                    Task { await store.settleSpace(space, as: outcome) }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, (hasSidebarMetaRow || (cleanLastLine?.isEmpty == false)) ? 7.5 : 6.5)
            }
        }
        .onHover { isHovered = $0 }
        .modifier(RailDrag(item: canReorder || canGroup ? .space(workspaceId: space.workspaceId) : nil) {
            HStack(spacing: 6) {
                Circle()
                    .fill(palette.color(for: space.status))
                    .frame(width: 7, height: 7)
                Text(space.label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.accent.opacity(0.6), lineWidth: 1))
        })
        .modifier(SpaceReorderDrop(isEnabled: canReorder) { sourceWorkspaceId in
            setDropTarget(space.workspaceId, false)
            guard sourceWorkspaceId != space.workspaceId else { return false }
            Task {
                await store.moveSpace(workspaceId: sourceWorkspaceId, to: space.workspaceId)
            }
            return true
        } onTargeted: { targeted in
            setDropTarget(space.workspaceId, targeted)
        })
        .contextMenu {
            SpaceInboxMenuItems(store: store, space: space)
            SpaceGroupMenuItems(store: store, space: space, ask: onGroupPrompt)
            if canReorder, totalCount > 1 {
                if index > 0 {
                    Button {
                        moveSpace(delta: -1)
                    } label: {
                        Label("Move Up", systemImage: "arrow.up")
                    }
                    if index > 1 {
                        Button {
                            moveSpace(delta: -index)
                        } label: {
                            Label("Move to Top", systemImage: "arrow.up.to.line")
                        }
                    }
                }
                if index < totalCount - 1 {
                    Button {
                        moveSpace(delta: 1)
                    } label: {
                        Label("Move Down", systemImage: "arrow.down")
                    }
                }
                Divider()
            }
            if !space.isProtectedSystemSpace {
                Button("Rename Space...") {
                    router.renamingSpace = store.liveSpace(forKey: space.spaceKey)
                }
            }
            if space.canRollOver {
                Button("Roll Over Lead...") {
                    router.rolloverConfirmSpace = store.liveSpace(forKey: space.spaceKey)
                }
                .disabled(store.isRollingOver)
            }
            if !space.isVoiceSealed {
                Button(isVoiceTarget ? "Hang Up Live Voice" : "Start Live Voice Here") {
                    if isVoiceTarget {
                        store.voice.hangUp()
                    } else {
                        if let live = store.liveSpace(forKey: space.spaceKey) {
                            Task { await store.voice.start(space: live) }
                        }
                    }
                }
            }
            if !space.isProtectedSystemSpace {
                Divider()
                Button("Retire Space...", role: .destructive) {
                    router.closingSpace = store.liveSpace(forKey: space.spaceKey)
                }
            }
        }
    }

    private func moveSpace(delta: Int) {
        guard let live = store.liveSpace(forKey: space.spaceKey) else { return }
        Task { await store.moveSpace(live, delta: delta) }
    }

    private func sidebarContextColor(for severity: ContextSeverity) -> Color {
        switch severity {
        case .normal: return palette.inkTertiary
        case .warning: return palette.waiting
        case .critical: return palette.blocked
        }
    }
}
