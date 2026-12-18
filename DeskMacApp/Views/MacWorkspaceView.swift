import AppKit
import DeskCore
import SwiftUI

@MainActor
private final class MacWorkspaceActionCache {
    var openURLAction: OpenURLAction?
}

struct MacWorkspaceView: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Bindable var updater: MacUpdateManager
    let notificationManager: MacNotificationManager

    @Environment(\.deskPalette) private var palette
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var filePreviewSplitFraction: CGFloat = 0.5
    @State private var isFilePreviewFullWidth = false
    @State private var actionCache = MacWorkspaceActionCache()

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
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MacSidebarView(store: store, router: router)
                .navigationSplitViewColumnWidth(min: 215, ideal: 245, max: 310)
        } detail: {
            VStack(spacing: 0) {
                MacOperationsTopHeaderBar(
                    store: store,
                    router: router,
                    updater: updater,
                    isViewingSpace: isViewingSpace,
                    isAgendaRailExpanded: $router.isAgendaRailExpanded
                )

                splitAwareDetailContainer
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Compact active-call bar isolated from MacWorkspaceView.body
                MacActiveVoiceBarHost(store: store)
            }
            .background(palette.canvas)
            .onChange(of: store.activeFilePreviewRequest == nil) { _, isClosed in
                if isClosed {
                    isFilePreviewFullWidth = false
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $router.showSettings) {
            MacSettingsSheet(store: store, updater: updater, notificationManager: notificationManager)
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
            "Close Space \(router.closingSpace?.label ?? "")?",
            isPresented: Binding(
                get: { router.closingSpace != nil },
                set: { if !$0 { router.closingSpace = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Close Space", role: .destructive) {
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
            Text("Closes the Space workspace cleanly in Herdr. Active work will prompt before force-closing.")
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

    /// Docked 50/50 resizable split-screen container:
    /// Uses a single always-mounted `GeometryReader` + `ZStack` so `detailContent` stays child #0 with
    /// stable view identity across split open/close, Split <-> Full Width toggles, and Space switches —
    /// keeping Feed scroll position, composer drafts, and SwiftTerm PTY completely intact.
    private var splitAwareDetailContainer: some View {
        let previewRequest = store.activeFilePreviewRequest
        let isFull = previewRequest != nil && isFilePreviewFullWidth

        return GeometryReader { geo in
            let totalW = max(1, geo.size.width)
            let dividerW = MacSplitResizeDivider.hitWidth
            let usableW = max(1, totalW - dividerW)
            let minLeft: CGFloat = totalW >= 710 ? 340 : max(180, usableW * 0.35)
            let minRight: CGFloat = totalW >= 710 ? 360 : max(200, usableW * 0.40)
            let rawLeft = usableW * filePreviewSplitFraction
            let clampedLeft = min(max(minLeft, rawLeft), max(minLeft, usableW - minRight))
            let rightW = max(1, usableW - clampedLeft)

            ZStack(alignment: .leading) {
                // Keep a real width (`clampedLeft`) even in Full Width mode so hidden SwiftTerm never
                // resizes the shared PTY to 0 columns, while disabling focus, hit testing, and accessibility.
                detailContent
                    .frame(width: previewRequest != nil ? clampedLeft : totalW, height: geo.size.height)
                    .clipped()
                    .opacity(isFull ? 0 : 1)
                    .disabled(isFull)
                    .allowsHitTesting(!isFull)
                    .accessibilityHidden(isFull)
                    .deskSurfaceCovered(when: isFull)

                if let previewRequest {
                    if !isFull {
                        MacSplitResizeDivider(
                            totalWidth: totalW,
                            minLeftWidth: minLeft,
                            minRightWidth: minRight,
                            splitFraction: $filePreviewSplitFraction
                        )
                        .frame(height: geo.size.height)
                        .offset(x: clampedLeft)
                    }

                    MacSplitFilePreviewPane(
                        store: store,
                        request: previewRequest,
                        isFullWidth: $isFilePreviewFullWidth,
                        onClose: {
                            isFilePreviewFullWidth = false
                            store.closeFilePreview()
                        }
                    )
                    .frame(width: isFull ? totalW : rightW, height: geo.size.height)
                    .offset(x: isFull ? 0 : clampedLeft + dividerW)
                }
            }
            .frame(width: totalW, height: geo.size.height, alignment: .leading)
            .coordinateSpace(name: "macSplitContainer")
        }
        .onChange(of: isFilePreviewFullWidth) { _, expanded in
            if expanded {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
    }

    private var isViewingSpace: Bool {
        switch router.destination {
        case .space, .none:
            return true
        case .roadmap:
            return false
        }
    }

    private var isFeedActive: Bool {
        let isFilePreviewCoveringFeed = store.activeFilePreviewRequest != nil && isFilePreviewFullWidth
        return isViewingSpace && store.selectedTab == .feed && !isFilePreviewCoveringFeed
    }

    @ViewBuilder
    private var detailContent: some View {
        ZStack {
            // Keep the feed and rail mounted across Roadmap switches so Feed scroll position and
            // unsent drafts are preserved seamlessly. Hidden chrome keeps the same width.
            HStack(spacing: 0) {
                spaceWorkspaceColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(isViewingSpace ? 1 : 0)
                    .allowsHitTesting(isViewingSpace)
                    .disabled(!isViewingSpace)
                    .accessibilityHidden(!isViewingSpace)
                    .deskSurfaceCovered(when: !isViewingSpace)

                if router.isAgendaRailExpanded {
                    Rectangle()
                        .fill(palette.hairline)
                        .frame(width: 1)
                        .opacity(isViewingSpace ? 1 : 0)
                    MacAgendaRail(store: store, router: router)
                        .frame(width: 304)
                        .opacity(isViewingSpace ? 1 : 0)
                        .allowsHitTesting(isViewingSpace)
                        .disabled(!isViewingSpace)
                        .accessibilityHidden(!isViewingSpace)
                        .deskSurfaceCovered(when: !isViewingSpace)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .zIndex(isViewingSpace ? 1 : 0)

            switch router.destination {
            case .roadmap:
                MacRoadmapView(store: store, router: router)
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

            MacRolloverBannerView(store: store)

            if let err = store.connectionError, !store.isConnected {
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

            // Keep MacFeedView mounted across Feed <-> Terminal <-> Files and top-nav switches so
            // ScrollView scroll offset stays intact; when `isActive == false`, MacFeedView freezes its
            // render state and unsubscribes from `SpaceFeedSlice` / `DeskStore` so hidden CPU is 0%
            // (composer drafts remain persisted in `store.composerDrafts`).
            // Keep MacTerminalView conditional so its WebSocket disconnects cleanly when inactive.
            ZStack {
                MacFeedView(
                    store: store,
                    router: router,
                    isActive: isFeedActive
                )
                .equatable()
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

                if isViewingSpace && store.selectedTab == .files {
                    MacFilesView(store: store, selectedArtifactId: $router.selectedArtifactId)
                        .zIndex(2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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

/// Isolated rollover status banner so `MacWorkspaceView.body` never observes `store.currentSpace`.
private struct MacRolloverBannerView: View {
    let store: DeskStore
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
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacOperationsTopHeaderBar")
        // Stored chrome facts only (never `store.snapshot`): Space feed updates do not re-run this bar.
        let chrome = store.chrome
        let waitingSpaces = chrome.waitingSpaces

        HStack(spacing: 8) {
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

                // Lanes-Only Roadmap remains a top-level destination.
                topNavItem(
                    title: "Roadmap",
                    icon: "calendar.day.timeline.left",
                    badgeCount: 0,
                    statusDot: nil,
                    isSelected: router.destination == .roadmap,
                    tooltip: "Roadmap (⌘⇧R)"
                ) {
                    router.destination = .roadmap
                }

            }
            .padding(2.5)
            .background(palette.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )

            MacTelemetryHeaderStrip(store: store)
                .frame(maxWidth: .infinity)

            Spacer(minLength: 8)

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

                if chrome.queue.badgeCount > 0 {
                    Button {
                        router.isAgendaRailExpanded = true
                        router.isAgendaNeedsYouExpanded = true
                        if !isViewingSpace, let target = chrome.currentSpace ?? chrome.sortedSpaces.first {
                            router.selectSpace(byKey: target.spaceKey, store: store, tab: .feed)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Needs \(chrome.queue.badgeCount)")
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
                        withAnimation(.easeOut(duration: 0.16)) {
                            isAgendaRailExpanded.toggle()
                        }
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
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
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

// MARK: - Desk 1.5.0 Header Telemetry Strip

/// Glanceable telemetry for the controller header. It intentionally owns its observation of the
/// volatile telemetry snapshot so feed entries never make the feed list body run again.
private struct MacTelemetryHeaderStrip: View {
    let store: DeskStore

    @Environment(\.deskPalette) private var palette
    @State private var showMinis = false
    @State private var showQuotas = false

    private let miniNames = ["office-mini-jn", "office-mini-cg", "office-mini-iv"]

    var body: some View {
        let telemetry = store.telemetrySnapshot
        let cards = FleetDashboardFormatter.providerReviewCards(from: telemetry)
        let primaryCards = cards.filter {
            switch $0.summary.kind {
            case .antigravity, .claude, .codex: return true
            case nil: return false
            }
        }
        let metrics = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: 7)
        let machines = miniNames.map { name in
            telemetry.machines.first(where: { $0.label.caseInsensitiveCompare(name) == .orderedSame })
        }

        HStack(spacing: 6) {
            Button { showMinis.toggle() } label: {
                HStack(spacing: 5) {
                    ForEach(Array(machines.enumerated()), id: \.offset) { _, machine in
                        Circle()
                            .fill(machine.map(miniColor) ?? palette.inkTertiary.opacity(0.55))
                            .frame(width: 6, height: 6)
                    }
                    Text("3 minis")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(palette.surfaceElevated, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showMinis, arrowEdge: .bottom) {
                MacMinisHealthPopover(machines: telemetry.machines)
                    .environment(\.deskPalette, palette)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
            }
            .help("Inspect office-mini-jn, office-mini-cg, and office-mini-iv")

            Button { showQuotas.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "gauge.with.dots.needle.67percent")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text("A/C/C")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                    Text(availableQuotaText(cards))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(quotaColor(cards))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(palette.surfaceElevated, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showQuotas, arrowEdge: .bottom) {
                MacHeaderQuotaPopover(cards: primaryCards)
                    .environment(\.deskPalette, palette)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
            }
            .help("Average available quota for Antigravity, Claude, and Codex")

            HStack(spacing: 5) {
                Text("TOK")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                MacHeaderTokenBars(days: metrics.days, palette: palette)
                    .frame(width: 48, height: 18)
                Text(FleetDashboardFormatter.formatCompactTokens(metrics.totalTokens))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(palette.surfaceElevated, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
            .help("Daily token usage, last 7 days")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func miniColor(_ machine: MachineTelemetry) -> Color {
        guard machine.reachable else { return palette.blocked }
        switch machine.health {
        case .ok: return palette.working
        case .busy: return palette.accent
        case .warn: return palette.waiting
        case .idle: return palette.inkTertiary
        }
    }

    private func availableQuotaText(_ cards: [FleetProviderReviewCard]) -> String {
        let values = cards
            .filter(isPrimaryProvider)
            .compactMap { $0.weeklyPct }
            .filter(\.isFinite)
            .map { max(0, min(100, $0)) }
        guard !values.isEmpty else { return "--" }
        let available = max(0, min(100, 100 - values.reduce(0, +) / Double(values.count)))
        return "\(Int(available.rounded()))% free"
    }

    private func quotaColor(_ cards: [FleetProviderReviewCard]) -> Color {
        let values = cards
            .filter(isPrimaryProvider)
            .compactMap { $0.weeklyPct }
            .filter(\.isFinite)
            .map { max(0, min(100, $0)) }
        guard let usage = values.max() else {
            return palette.inkTertiary
        }
        return usage >= 85 ? palette.blocked : usage >= 65 ? palette.waiting : palette.working
    }

    private func isPrimaryProvider(_ card: FleetProviderReviewCard) -> Bool {
        switch card.summary.kind {
        case .antigravity, .claude, .codex: return true
        case nil: return false
        }
    }
}

private struct MacHeaderTokenBars: View {
    let days: [TokenDayTelemetry]
    let palette: DeskPalette

    var body: some View {
        let recent = Array(days.sorted { $0.day < $1.day }.suffix(7))
        let values = recent.map { max(0, $0.totalTokens ?? (($0.claudeTokens ?? 0) + ($0.codexTokens ?? 0) + ($0.agyTokens ?? 0))) }
        let peak = max(values.max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(palette.accent.opacity(value > 0 ? 0.9 : 0.22))
                    .frame(height: max(2, 16 * value / peak))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

private struct MacHeaderQuotaPopover: View {
    let cards: [FleetProviderReviewCard]
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Available quota")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            ForEach(cards.prefix(3)) { card in
                let usage = card.weeklyPct.map { max(0, min(100, $0)) }
                HStack(spacing: 8) {
                    Circle().fill(providerColor(card.summary.kind)).frame(width: 6, height: 6)
                    Text(card.summary.displayName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                    Spacer()
                    Text(usage.map { "\(Int((100 - $0).rounded()))% free" } ?? "--")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(usage.map(quotaColor) ?? palette.inkTertiary)
                }
            }
            if cards.isEmpty {
                Text("Waiting for provider telemetry...")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .padding(14)
        .frame(width: 250)
        .background(palette.surface)
    }

    private func providerColor(_ kind: ConsolidatedLicenseProviderKind?) -> Color {
        switch kind {
        case .antigravity: return palette.voiceActive
        case .claude: return palette.accent
        case .codex: return palette.working
        case nil: return palette.inkSecondary
        }
    }

    private func quotaColor(_ usage: Double) -> Color {
        usage >= 85 ? palette.blocked : usage >= 65 ? palette.waiting : palette.working
    }
}

// MARK: - Desk 1.5.0 Right-Hand Telemetry + Agenda Rail

private struct MacAgendaRail: View {
    let store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette

    @State private var filter = ""
    @State private var isLiveExpanded = true
    @State private var isAgendaExpanded = true
    @State private var inFlightActionIDs: Set<String> = []
    @State private var responseDrafts: [String: String] = [:]
    @State private var newTaskTitle = ""

    private struct RailSpace: Identifiable, Sendable {
        let spaceKey: String
        let label: String
        let status: PaneStatus
        let lastLine: String?
        let ctxPct: Double?
        let isBlocked: Bool
        let isActivelyWorking: Bool
        let attention: SpaceAttentionKind?

        var id: String { spaceKey }
    }

    @MainActor
    private enum Row: Identifiable {
        case permission(PermissionPrompt)
        case decision(DecisionCard)
        case review(ReviewQueueItem)
        case space(RailSpace)

        var id: String {
            switch self {
            case .permission(let value): return "permission:\(value.id)"
            case .decision(let value): return "decision:\(value.id)"
            case .review(let value): return "review:\(value.id)"
            case .space(let value): return "space:\(value.id)"
            }
        }

        var searchableText: String {
            switch self {
            case .permission(let value): return "\(value.spaceLabel) \(value.promptText)"
            case .decision(let value): return "\(value.space) \(value.question) \(value.text)"
            case .review(let value): return "\(value.title) \(value.subtitle ?? "") \(value.spaceLabel ?? "")"
            case .space(let value): return "\(value.label) \(value.lastLine ?? "")"
            }
        }
    }

    private var needsRows: [Row] {
        let permissions = store.visiblePermissions.map(Row.permission)
        let decisions = store.openDecisions.map(Row.decision)
        let review = store.deduplicatedOpenReviewQueueItems.filter { $0.priority == .high }.map(Row.review)
        return (permissions + decisions + review).filter(matchesFilter)
    }

    private var liveRows: [Row] {
        store.chrome.sortedSpaces
            .filter { $0.isActivelyWorking || $0.isBlocked || $0.attention != nil }
            .map { summary in
                Row.space(RailSpace(
                    spaceKey: summary.spaceKey,
                    label: summary.label,
                    status: summary.status,
                    lastLine: summary.lastLine,
                    ctxPct: summary.ctxPct,
                    isBlocked: summary.isBlocked,
                    isActivelyWorking: summary.isActivelyWorking,
                    attention: summary.attention
                ))
            }
            .filter(matchesFilter)
    }

    private var agendaRows: [Row] {
        store.deduplicatedOpenReviewQueueItems
            .filter { $0.priority != .high }
            .map(Row.review)
            .filter(matchesFilter)
    }

    var body: some View {
        let needs = needsRows
        let live = liveRows
        let agenda = agendaRows

        VStack(spacing: 0) {
            railHeader
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    MacRailTelemetryCard(telemetry: store.telemetrySnapshot)
                    TextField("Filter agenda", text: $filter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

                    HStack(spacing: 6) {
                        TextField("Add to today's agenda", text: $newTaskTitle)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.inkPrimary)
                        Button {
                            let title = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !title.isEmpty else { return }
                            newTaskTitle = ""
                            runAction(id: "create-task") {
                                await store.createReviewTask(title: title)
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.accent)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .disabled(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || inFlightActionIDs.contains("create-task"))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))

                    railSection(title: "NEEDS YOU", count: needs.count, color: palette.blocked, expanded: $router.isAgendaNeedsYouExpanded) {
                        ForEach(needs) { row in
                            agendaRow(row)
                        }
                    }

                    railSection(title: "LIVE SPACES", count: live.count, color: palette.working, expanded: $isLiveExpanded) {
                        ForEach(live) { row in
                            agendaRow(row)
                        }
                    }

                    railSection(title: "TODAY'S AGENDA", count: agenda.count, color: palette.accent, expanded: $isAgendaExpanded) {
                        ForEach(agenda) { row in
                            agendaRow(row)
                        }
                    }
                }
                .padding(10)
            }
        }
        .background(palette.surface)
        .accessibilityIdentifier("desk.telemetry-agenda-rail")
    }

    private var railHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.accent)
            Text("Telemetry + Agenda")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Spacer()
            if store.voice.isOpen {
                Text("ATHENA LIVE")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.voiceActive)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(palette.voiceActive.opacity(0.14), in: Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.hairline).frame(height: 1) }
    }

    private func railSection<Content: View>(
        title: String,
        count: Int,
        color: Color,
        expanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            Button { expanded.wrappedValue.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(palette.inkTertiary)
                    Circle().fill(color).frame(width: 6, height: 6)
                    Text(title)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                    Text("\(count)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(color)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded.wrappedValue { content() }
        }
        .background(palette.surfaceElevated.opacity(0.42), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
    }

    @ViewBuilder
    private func agendaRow(_ row: Row) -> some View {
        switch row {
        case .permission(let prompt):
            HStack(alignment: .top, spacing: 7) {
                Text("△").foregroundStyle(palette.blocked)
                VStack(alignment: .leading, spacing: 3) {
                    Text(prompt.promptText).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.inkPrimary).lineLimit(2)
                    Text("\(prompt.spaceLabel) · \(prompt.agent.rawValue.uppercased())")
                        .font(.system(size: 9.5, design: .monospaced)).foregroundStyle(palette.inkTertiary).lineLimit(1)
                    if prompt.kind == .approval {
                        HStack(spacing: 5) {
                            Button("Allow") {
                                runAction(id: "permission:\(prompt.id)") {
                                    await store.respondToPermission(prompt, responseText: "allow_once")
                                }
                            }
                                .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.working)
                                .disabled(inFlightActionIDs.contains("permission:\(prompt.id)"))
                            Button("Deny") {
                                runAction(id: "permission:\(prompt.id)") {
                                    await store.respondToPermission(prompt, responseText: "deny")
                                }
                            }
                                .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.blocked)
                                .disabled(inFlightActionIDs.contains("permission:\(prompt.id)"))
                            Button("Open") { openSpace(prompt.spaceKey) }
                                .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.inkSecondary)
                        }
                    } else {
                        HStack(spacing: 5) {
                            TextField("Reply", text: responseBinding(for: "permission:\(prompt.id)"))
                                .textFieldStyle(.plain)
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.inkPrimary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            Button("Send") {
                                let response = responseDrafts["permission:\(prompt.id)"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                                guard !response.isEmpty else { return }
                                runAction(id: "permission:\(prompt.id)") {
                                    await store.respondToPermission(prompt, responseText: response)
                                }
                            }
                            .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.accent)
                            .disabled(responseDrafts["permission:\(prompt.id)"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false || inFlightActionIDs.contains("permission:\(prompt.id)"))
                            Button("Open") { openSpace(prompt.spaceKey) }
                                .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.inkSecondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .help(prompt.promptText)
        case .decision(let card):
            HStack(alignment: .top, spacing: 7) {
                Text("?").foregroundStyle(palette.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.question).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.inkPrimary).lineLimit(2)
                    if !card.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(card.text)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(3)
                    }
                    Text(card.space).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(palette.inkTertiary).lineLimit(1)
                    let canAnswer = card.status == .open && !(card.local && !store.isLocalLoopbackSession)
                    let canApprove = canAnswer && !(card.yesDefault?.isEmpty ?? true)
                    HStack(spacing: 5) {
                        Button("Approve: \(card.yesDefault ?? "Yes")") {
                            runAction(id: "decision:\(card.id)") {
                                await store.answerDecision(card, yes: true)
                            }
                        }
                            .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.accent)
                            .disabled(!canApprove || inFlightActionIDs.contains("decision:\(card.id)"))
                        Button("Deny") {
                            runAction(id: "decision:\(card.id)") {
                                await store.answerDecision(card, yes: false, customAnswer: "No")
                            }
                        }
                            .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.blocked)
                            .disabled(!canAnswer || inFlightActionIDs.contains("decision:\(card.id)"))
                        Button("Open") { openSpace(card.spaceKey) }
                            .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.inkSecondary)
                    }
                    HStack(spacing: 5) {
                        TextField("Written answer", text: responseBinding(for: "decision:\(card.id)"))
                            .textFieldStyle(.plain)
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.inkPrimary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        Button("Send") {
                            let answer = responseDrafts["decision:\(card.id)"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            guard canAnswer, !answer.isEmpty else { return }
                            runAction(id: "decision:\(card.id)") {
                                await store.answerDecision(card, yes: false, customAnswer: answer)
                            }
                        }
                        .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.accent)
                        .disabled(!canAnswer || responseDrafts["decision:\(card.id)"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false || inFlightActionIDs.contains("decision:\(card.id)"))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .help(card.text.isEmpty ? card.question : "\(card.question)\n\n\(card.text)")
        case .review(let item):
            HStack(alignment: .top, spacing: 7) {
                Button {
                    runAction(id: "review:\(item.id)") {
                        await store.setReviewItemStatus(id: item.id, status: .done)
                    }
                } label: {
                    Image(systemName: "circle")
                        .font(.system(size: 12))
                        .foregroundStyle(item.priority == .high ? palette.blocked : palette.accent)
                }
                .buttonStyle(.plain)
                .disabled(inFlightActionIDs.contains("review:\(item.id)"))

                Button {
                    if let spaceKey = item.spaceId { openSpace(spaceKey) }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.inkPrimary).lineLimit(2)
                        Text(item.subtitle ?? item.spaceLabel ?? "Daily task")
                            .font(.system(size: 9.5, design: .monospaced)).foregroundStyle(palette.inkTertiary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            .padding(8)
        case .space(let summary):
            Button { openSpace(summary.spaceKey) } label: {
                HStack(spacing: 7) {
                    Circle().fill(summary.isBlocked ? palette.blocked : palette.working).frame(width: 6, height: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.label).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.inkPrimary).lineLimit(1)
                        Text(summary.lastLine ?? summary.status.rawValue.capitalized)
                            .font(.system(size: 9.5)).foregroundStyle(palette.inkTertiary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let ctx = summary.ctxPct { Text("\(Int(ctx.rounded()))%") .font(.system(size: 9.5, design: .monospaced)).foregroundStyle(palette.inkTertiary) }
                }
                .padding(8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func matchesFilter(_ row: Row) -> Bool {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return query.isEmpty || row.searchableText.lowercased().contains(query)
    }

    private func openSpace(_ key: String) {
        router.selectSpace(byKey: key, store: store, tab: .feed)
    }

    private func responseBinding(for id: String) -> Binding<String> {
        Binding(
            get: { responseDrafts[id] ?? "" },
            set: { responseDrafts[id] = $0 }
        )
    }

    private func runAction(id: String, operation: @escaping () async -> Bool) {
        guard !inFlightActionIDs.contains(id) else { return }
        inFlightActionIDs.insert(id)
        Task { @MainActor in
            let succeeded = await operation()
            if !succeeded {
                store.showToast("Could not complete that agenda action.", isError: true)
            }
            inFlightActionIDs.remove(id)
        }
    }
}

private struct MacRailTelemetryCard: View {
    let telemetry: FleetTelemetry
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let metrics = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: 7)
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("7 DAYS")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.accent)
                Spacer()
                Text(FleetDashboardFormatter.formatCompactTokens(metrics.totalTokens) + " tokens")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)
            }
            HStack(alignment: .bottom, spacing: 3) {
                let days = Array(metrics.days.sorted { $0.day < $1.day }.suffix(7))
                let values = days.map { max(0, $0.totalTokens ?? (($0.claudeTokens ?? 0) + ($0.codexTokens ?? 0) + ($0.agyTokens ?? 0))) }
                let peak = max(values.max() ?? 0, 1)
                ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(palette.accent.opacity(value > 0 ? 0.85 : 0.2))
                        .frame(maxWidth: .infinity, minHeight: 3, maxHeight: 28)
                        .frame(height: max(3, 24 * value / peak))
                }
            }
            .frame(height: 28, alignment: .bottom)
        }
        .padding(9)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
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

                    if space.isPrivateLocal {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.inkTertiary)
                            .help("Private local Space (Live Voice disabled)")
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

            // Center/Right: Compact segmented tab bar (Feed | Terminal | Files)
            compactHeaderTabBar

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
                    .help("Roll over \(space.label): \(candidate.reason)")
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
                                Label("Close Space...", systemImage: "xmark.circle")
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

/// Pure Spaces-only left sidebar (all approvals, decisions, and review items live in top-bar `Queue`).
private struct MacSidebarView: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette
    @State private var dropTargetWorkspaceId: String?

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

                Button {
                    router.showQuickJump = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5))
                        Text("⌘K")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                    }
                    .foregroundStyle(palette.inkTertiary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("Quick Jump (⌘K)")
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("SPACES")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(1.0)
                            .foregroundStyle(palette.inkTertiary)
                        Spacer()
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
                    .padding(.horizontal, 10)
                    .padding(.bottom, 5)

                    let orderedSpaces = store.chrome.sortedSpaces
                    if orderedSpaces.isEmpty {
                        Text(store.isConnected ? "No active Spaces" : "Connecting...")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.inkTertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    } else {
                        // Each row observes only its own Space summary: a change in one Space
                        // re-runs that row alone, and feed-only updates re-run none.
                        ForEach(Array(orderedSpaces.enumerated()), id: \.element.spaceKey) { index, summary in
                            MacSidebarSpaceRow(
                                store: store,
                                router: router,
                                space: summary,
                                index: index,
                                totalCount: orderedSpaces.count,
                                shortcutIndex: index < 9 ? index + 1 : nil,
                                isDropTarget: dropTargetWorkspaceId == summary.workspaceId,
                                setDropTarget: { workspaceId, targeted in
                                    if targeted {
                                        dropTargetWorkspaceId = workspaceId
                                    } else if dropTargetWorkspaceId == workspaceId {
                                        dropTargetWorkspaceId = nil
                                    }
                                }
                            )
                            .equatable()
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
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .background(palette.sidebarBG)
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
    let shortcutIndex: Int?
    let isDropTarget: Bool
    let setDropTarget: (_ workspaceId: String, _ targeted: Bool) -> Void
    @Environment(\.deskPalette) private var palette

    nonisolated static func == (lhs: MacSidebarSpaceRow, rhs: MacSidebarSpaceRow) -> Bool {
        lhs.space === rhs.space
            && lhs.index == rhs.index
            && lhs.totalCount == rhs.totalCount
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
        let attention = space.attention
        let hasCue = attention != nil || space.openDecisionCount > 0
        let showPreview = store.showSpacePreviewAndBranch
        let meta = space.primaryPaneMetadata
        let cleanBranch = showPreview ? meta.gitBranch : nil
        let cleanLastLine = showPreview ? space.lastLine?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let hasSidebarMetaRow = meta.primaryModelHeadline != nil || meta.contextCompactLabel != nil || (cleanBranch?.isEmpty == false)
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

                    if space.isPrivateLocal {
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

                    if attention == .blocked {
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
        .draggable(space.workspaceId) {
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
        }
        .dropDestination(for: String.self) { items, _ in
            setDropTarget(space.workspaceId, false)
            guard let sourceWorkspaceId = items.first, sourceWorkspaceId != space.workspaceId else {
                return false
            }
            Task {
                await store.moveSpace(workspaceId: sourceWorkspaceId, to: space.workspaceId)
            }
            return true
        } isTargeted: { targeted in
            setDropTarget(space.workspaceId, targeted)
        }
        .contextMenu {
            if totalCount > 1 {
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
            if !space.isPrivateLocal {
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
                Button("Close Space...", role: .destructive) {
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
