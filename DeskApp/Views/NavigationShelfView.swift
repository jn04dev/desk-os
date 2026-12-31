import DeskCore
import SwiftUI

enum NavigationShelfSection: String, CaseIterable, Identifiable {
    case spaces = "Spaces"
    case queue = "Queue"

    var displayTitle: String { self == .queue ? "Agenda" : rawValue }
    case roadmap = "Roadmap"
    case files = "File Map"
    case fleet = "Fleet"

    var id: String { rawValue }
}

/// Whether the shelf is open and on which section. Its own observable object, so opening the shelf or
/// switching its section does not run `MainWorkspaceView.body` and the Feed behind it.
@MainActor
@Observable
final class NavigationShelfState {
    var isOpen = false
    var section: NavigationShelfSection = .spaces
}

/// Lean 5-destination left slide-out navigation shelf (`Spaces`, `Queue`, `Roadmap`, `File Map`, `Fleet`)
/// with anchored Settings, Bookmarks, and Theme controls.
struct NavigationShelfView: View {
    @Bindable var store: DeskStore
    let shelf: NavigationShelfState
    let onDismiss: () -> Void
    let onSelectSpace: (Space) -> Void
    let onCreateSpace: () -> Void
    let onRenameSpace: (Space) -> Void
    let onCloseSpace: (Space) -> Void
    let onRollover: (Space) -> Void
    let onOpenBookmarks: () -> Void
    let onOpenSettings: () -> Void
    var onInspectRoadmap: (LinearRoadmapInspectTarget) -> Void = { _ in }

    @Environment(\.deskPalette) private var palette
    @State private var isReorderingSpaces = false
    @State private var dropTargetWorkspaceId: String?
    @State private var groupPrompt: SpaceGroupPrompt?

    private var selectedSection: NavigationShelfSection {
        get { shelf.section }
        nonmutating set { shelf.section = newValue }
    }

    // Stored chrome facts (never `store.snapshot`): Space feed updates do not re-run the shelf.
    private var openDecisionCount: Int { store.chrome.queue.openDecisionCount }
    private var waitingPermissionCount: Int { store.chrome.queue.visiblePermissionCount }
    private var needsApprovalCount: Int { store.chrome.queue.needsApprovalCount }
    private var queueBadgeCount: Int { store.chrome.queue.badgeCount }
    private var isPermissionOnlyAttention: Bool { store.chrome.queue.isPermissionOnly }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("NavigationShelfView")
        VStack(spacing: 0) {
            shelfHeader
            sectionSwitcher
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)

            // Active Shelf Body: Spaces | Queue | Roadmap | Files | Fleet
            Group {
                switch selectedSection {
                case .spaces:
                    spacesContent
                case .queue:
                    DecisionQueueContentView(
                        store: store,
                        onSelectSpace: onSelectSpace,
                        onDismissShelf: onDismiss
                    )
                case .roadmap:
                    RoadmapContentView(
                        store: store,
                        onInspect: onInspectRoadmap
                    )
                    .equatable()
                case .files:
                    MasterFilesContentView(store: store)
                        .equatable()
                case .fleet:
                    TelemetryContentView(
                        store: store,
                        onSelectSpace: onSelectSpace,
                        onRollover: onRollover
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            anchoredFooter
        }
        .background(palette.surface)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(palette.hairlineStrong)
                .frame(width: 1)
                .ignoresSafeArea()
        }
        .modifier(SpaceGroupPrompts(store: store, prompt: $groupPrompt))
    }

    // MARK: - Top Brand & Contextual Action Header

    private var shelfHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image("DeskLogo")
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(
                                palette.isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10),
                                lineWidth: 1
                            )
                    )
                    .accessibilityHidden(true)

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("DESK")
                        .font(.system(size: 13.5, weight: .bold))
                        .tracking(1.6)
                        .foregroundStyle(palette.inkPrimary)

                    if let versionBadge = FleetDashboardFormatter.liveAppVersionBadge() {
                        Text(versionBadge)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                            .foregroundStyle(palette.inkTertiary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            if !store.isConnected {
                HStack(spacing: 4) {
                    Circle()
                        .fill(palette.waiting)
                        .frame(width: 6, height: 6)
                    Text("Offline")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.waiting)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(palette.waiting.opacity(0.14), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.waiting.opacity(0.32), lineWidth: 1))
            }

            switch selectedSection {
            case .spaces:
                HStack(spacing: 6) {
                    if store.hasSpaceGroups, !store.railPreferences.isFlat {
                        NewGroupButton(size: 32) {
                            DeskHaptics.light()
                            groupPrompt = .create(spaceKey: nil)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .background(palette.surfaceElevated, in: Circle())
                        .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                        .buttonStyle(ScalePressButtonStyle())
                    }
                    if store.hasSpaceInbox {
                        FlatListToggle(store: store, size: 32)
                            .font(.system(size: 12, weight: .semibold))
                            .background(palette.surfaceElevated, in: Circle())
                            .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                            .buttonStyle(ScalePressButtonStyle())
                            .onChange(of: store.railPreferences.isFlat) { isReorderingSpaces = false }
                    }
                    if store.chrome.sortedSpaces.count > 1, store.railPreferences.isFlat || !store.hasSpaceInbox {
                        Button {
                            DeskHaptics.light()
                            withAnimation(.easeOut(duration: 0.16)) {
                                isReorderingSpaces.toggle()
                            }
                        } label: {
                            if isReorderingSpaces {
                                Text("Done")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(palette.accent, in: Capsule())
                            } else {
                                Image(systemName: "arrow.up.arrow.down")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(palette.inkSecondary)
                                    .frame(width: 32, height: 32)
                                    .background(palette.surfaceElevated, in: Circle())
                                    .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityLabel(isReorderingSpaces ? "Finish reordering Spaces" : "Reorder Spaces")
                    }

                    // Offline it could do nothing, and the badge needs the room.
                    if store.isConnected {
                        Button {
                            DeskHaptics.light()
                            isReorderingSpaces = false
                            onDismiss()
                            Task { await store.createTerminal() }
                        } label: {
                            Image(systemName: "terminal")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .frame(width: 32, height: 32)
                                .background(palette.surfaceElevated, in: Circle())
                                .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(store.isCreatingTerminal)
                        .accessibilityLabel(PlainTerminalCopy.newTerminal)
                    }

                    Button {
                        DeskHaptics.light()
                        isReorderingSpaces = false
                        onDismiss()
                        onCreateSpace()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .frame(width: 32, height: 32)
                            .background(palette.surfaceElevated, in: Circle())
                            .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel("New Space")
                }

            case .queue:
                Button {
                    DeskHaptics.light()
                    Task { await store.refreshNow() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 32, height: 32)
                        .background(palette.surfaceElevated, in: Circle())
                        .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Refresh Queue")

            case .roadmap:
                Button {
                    DeskHaptics.light()
                    Task { await store.refreshLinearRoadmap() }
                } label: {
                    Group {
                        if store.isLoadingRoadmap {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.inkSecondary)
                        }
                    }
                    .frame(width: 32, height: 32)
                    .background(palette.surfaceElevated, in: Circle())
                    .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                }
                .buttonStyle(ScalePressButtonStyle())
                .disabled(store.isLoadingRoadmap)
                .accessibilityLabel("Refresh Linear roadmap")

            case .files:
                MasterFilesRefreshButton(files: store.masterFiles)

            case .fleet:
                Button {
                    DeskHaptics.light()
                    Task { await store.refreshNow() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 32, height: 32)
                        .background(palette.surfaceElevated, in: Circle())
                        .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Refresh Fleet Summary")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }

    // MARK: - Section Switcher (Spaces | Queue | Roadmap | Files | Fleet)

    private var sectionSwitcher: some View {
        HStack(spacing: 3) {
            ForEach(NavigationShelfSection.allCases) { section in
                let isSelected = selectedSection == section
                Button {
                    DeskHaptics.light()
                    withAnimation(.easeOut(duration: 0.15)) {
                        selectedSection = section
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Text(section.displayTitle)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        if section == .queue && queueBadgeCount > 0 {
                            let badgeFill: Color = {
                                if isPermissionOnlyAttention { return palette.blocked }
                                if needsApprovalCount > 0 { return palette.accent }
                                return palette.surfaceMuted
                            }()
                            let badgeText: Color = {
                                if isPermissionOnlyAttention { return .white }
                                if needsApprovalCount > 0 { return .black }
                                return palette.inkPrimary
                            }()
                            Text("\(queueBadgeCount)")
                                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(badgeText)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(badgeFill, in: Capsule())
                        } else if section == .fleet {
                            fleetMicroIndicator
                        }
                    }
                    .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        isSelected ? palette.surfaceElevated : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isSelected ? palette.hairlineStrong : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var fleetMicroIndicator: some View {
        let tone = store.chrome.fleetHealthTone
        if tone != .neutral {
            Circle()
                .fill(palette.color(for: tone))
                .frame(width: 6, height: 6)
        }
    }

    // MARK: - Pure Spaces List

    private var spacesContent: some View {
        let rollup = store.chrome.fleetRollup
        let scale = store.spacesSidebarFontScale

        return ScrollView {
            LazyVStack(spacing: scale.spacing(4)) {
                // Crisp one-line fleet rollup strip in Spaces header
                HStack(spacing: scale.spacing(6)) {
                    Circle()
                        .fill(
                            rollup.blockedCount > 0
                                ? palette.blocked
                                : (rollup.doneUnreadCount > 0 ? palette.working : (rollup.workingCount > 0 ? palette.accent : palette.inkTertiary))
                        )
                        .frame(width: scale.size(6), height: scale.size(6))
                    Text(rollup.formattedText)
                        .font(.system(size: scale.size(11.5), weight: .semibold))
                        .foregroundStyle(rollup.isAllQuiet ? palette.inkTertiary : palette.inkSecondary)
                        .lineLimit(scale.lines(1))
                    Spacer(minLength: 4)
                    if let next = store.chrome.nextWaitingSpace(excluding: store.selectedSpaceKey) {
                        Button {
                            DeskHaptics.light()
                            store.jumpToNextWaitingSpace()
                            onDismiss()
                        } label: {
                            HStack(spacing: scale.spacing(3)) {
                                Text("Next")
                                    .font(.system(size: scale.size(10.5), weight: .bold))
                                    .sidebarPillText(scale)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: scale.size(9), weight: .bold))
                            }
                            .foregroundStyle(next.kind == .blocked ? .white : .black)
                            .padding(.horizontal, scale.spacing(7.5))
                            .padding(.vertical, scale.spacing(3))
                            .background(
                                next.kind == .blocked ? palette.blocked : palette.working,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .accessibilityLabel("Jump to next waiting Space \(next.label)")
                    }
                }
                .padding(.horizontal, scale.spacing(10))
                .padding(.vertical, scale.spacing(7))
                .background(palette.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
                .padding(.bottom, scale.spacing(4))

                if needsApprovalCount > 0 {
                    let bannerAccent = isPermissionOnlyAttention ? palette.blocked : palette.accent
                    Button {
                        DeskHaptics.light()
                        withAnimation(.easeOut(duration: 0.15)) {
                            selectedSection = .queue
                        }
                    } label: {
                        HStack(spacing: scale.spacing(8)) {
                            Image(systemName: isPermissionOnlyAttention ? "exclamationmark.shield.fill" : "bell.badge.fill")
                                .font(.system(size: scale.size(12), weight: .semibold))
                                .foregroundStyle(bannerAccent)
                            Text(attentionCalloutLabel)
                                .font(.system(size: scale.size(12.5), weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(scale.lines(1))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: scale.size(11), weight: .semibold))
                                .foregroundStyle(palette.inkSecondary)
                        }
                        .padding(.horizontal, scale.spacing(12))
                        .padding(.vertical, scale.spacing(9))
                        .background(
                            bannerAccent.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(bannerAccent.opacity(0.32), lineWidth: 1)
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .padding(.bottom, scale.spacing(6))
                }

                let orderedSpaces = store.chrome.sortedSpaces
                if orderedSpaces.isEmpty {
                    VStack(spacing: scale.spacing(8)) {
                        Image(systemName: "square.stack")
                            .font(.system(size: scale.size(24)))
                            .foregroundStyle(palette.inkTertiary)
                        Text("No Spaces available")
                            .font(.system(size: scale.size(13.5), weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, scale.spacing(48))
                } else {
                    // Each row observes only its own Space summary: a change in one Space re-runs
                    // that row alone, and feed-only updates re-run none.
                    let currentKey = store.chrome.currentSpace?.spaceKey
                    if let sections = store.chrome.inboxSections, !store.railPreferences.isFlat {
                        let places = Dictionary(orderedSpaces.enumerated().map { ($1.spaceKey, $0) }, uniquingKeysWith: { first, _ in first })
                        SpaceInboxSectionsView(
                            sections: sections,
                            preferences: store.railPreferences,
                            onChangePreferences: { store.setRailPreferences($0) },
                            groupActions: SpaceGroupActions(store: store) { groupPrompt = $0 }
                        ) { spaceKey in
                            if let summary = store.chrome.summary(for: spaceKey), let index = places[spaceKey] {
                                row(summary, index: index, totalCount: orderedSpaces.count, currentKey: currentKey, canReorder: false)
                            }
                        }
                    } else {
                        ForEach(Array(orderedSpaces.enumerated()), id: \.element.spaceKey) { index, summary in
                            row(summary, index: index, totalCount: orderedSpaces.count, currentKey: currentKey, canReorder: true)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .environment(\.sidebarFontScale, scale)
        }
        .refreshable {
            await store.refreshNow()
        }
    }

    private func row(_ summary: SpaceChromeSummary, index: Int, totalCount: Int, currentKey: String?, canReorder: Bool) -> some View {
        NavigationShelfSpaceRow(
            store: store,
            space: summary,
            index: index,
            totalCount: totalCount,
            canReorder: canReorder,
            canGroup: !canReorder && store.hasSpaceGroups,
            isSelected: currentKey == summary.spaceKey,
            isReorderingSpaces: isReorderingSpaces && canReorder,
            isDropTarget: dropTargetWorkspaceId == summary.workspaceId,
            setDropTarget: { workspaceId, targeted in
                if targeted {
                    dropTargetWorkspaceId = workspaceId
                } else if dropTargetWorkspaceId == workspaceId {
                    dropTargetWorkspaceId = nil
                }
            },
            onGroupPrompt: { groupPrompt = $0 },
            onDismiss: onDismiss,
            onSelectSpace: onSelectSpace,
            onRenameSpace: onRenameSpace,
            onCloseSpace: onCloseSpace,
            onRollover: onRollover
        )
        .equatable()
    }

    // MARK: - Anchored Bottom Footer (Settings / Bookmarks / Theme)

    private var anchoredFooter: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)

            HStack(spacing: 10) {
                Button {
                    DeskHaptics.light()
                    onDismiss()
                    onOpenSettings()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.inkSecondary)
                            .frame(width: 34, height: 34)
                            .background(palette.surfaceElevated, in: Circle())
                            .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))

                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("Settings & Pairing")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .lineLimit(1)
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(store.isConnected ? palette.working : palette.waiting)
                                    .frame(width: 5.5, height: 5.5)
                                Text(pairingSubtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.inkTertiary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Open Settings and Tailscale Pairing")

                Button {
                    DeskHaptics.light()
                    onDismiss()
                    onOpenBookmarks()
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: store.visibleBookmarks.isEmpty ? "bookmark" : "bookmark.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(store.visibleBookmarks.isEmpty ? palette.inkSecondary : palette.accent)
                            .frame(width: 36, height: 36)
                            .background(palette.surfaceElevated, in: Circle())
                            .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))

                        if !store.visibleBookmarks.isEmpty {
                            Text("\(min(store.visibleBookmarks.count, 99))")
                                .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 14, minHeight: 14)
                                .background(palette.accent, in: Capsule())
                                .offset(x: 3, y: -2)
                        }
                    }
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Open Bookmarks (\(store.visibleBookmarks.count))")

                Button {
                    DeskHaptics.light()
                    let next: DeskAppearance = store.appearance == .studioDark ? .warmLight : .studioDark
                    store.setAppearance(next)
                } label: {
                    Image(systemName: themeToggleIcon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .frame(width: 36, height: 36)
                        .background(palette.surfaceElevated, in: Circle())
                        .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 1))
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel(themeToggleAccessibilityLabel)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
        .background(palette.surface)
    }

    private var attentionCalloutLabel: String {
        if openDecisionCount > 0 && waitingPermissionCount > 0 {
            return "\(openDecisionCount) decision\(openDecisionCount == 1 ? "" : "s") · \(waitingPermissionCount) blocked"
        }
        if waitingPermissionCount > 0 {
            return "\(waitingPermissionCount) permission\(waitingPermissionCount == 1 ? "" : "s") waiting"
        }
        return "\(openDecisionCount) decision\(openDecisionCount == 1 ? "" : "s") waiting"
    }

    private var themeToggleIcon: String {
        store.appearance == .studioDark ? "sun.max.fill" : "moon.fill"
    }

    private var themeToggleAccessibilityLabel: String {
        store.appearance == .studioDark ? "Switch to Warm Light theme" : "Switch to Studio Dark theme"
    }

    private var pairingSubtitle: String {
        if let label = store.pairedDevice?.label, !label.isEmpty {
            return store.isConnected ? label : "\(label) (Reconnecting)"
        }
        return store.isConnected ? "Tailscale Connected" : "Reconnecting..."
    }
}

/// One shelf Space row. Reads its own `SpaceChromeSummary` only, so it re-runs when that Space's
/// chrome-facing fields change, never on feed-only updates. Actions resolve the live `Space` at tap
/// time. Equatable on its plain inputs so a parent re-run with the same inputs skips the row.
private struct NavigationShelfSpaceRow: View, Equatable {
    let store: DeskStore
    let space: SpaceChromeSummary
    let index: Int
    let totalCount: Int
    /// Only the flat list has an order of its own to change.
    let canReorder: Bool
    /// In the inbox a Space is dragged into a group instead.
    let canGroup: Bool
    let isSelected: Bool
    let isReorderingSpaces: Bool
    let isDropTarget: Bool
    let setDropTarget: (_ workspaceId: String, _ targeted: Bool) -> Void
    let onGroupPrompt: (SpaceGroupPrompt) -> Void
    let onDismiss: () -> Void
    let onSelectSpace: (Space) -> Void
    let onRenameSpace: (Space) -> Void
    let onCloseSpace: (Space) -> Void
    let onRollover: (Space) -> Void
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    nonisolated static func == (lhs: NavigationShelfSpaceRow, rhs: NavigationShelfSpaceRow) -> Bool {
        lhs.space === rhs.space
            && lhs.index == rhs.index
            && lhs.totalCount == rhs.totalCount
            && lhs.canReorder == rhs.canReorder
            && lhs.canGroup == rhs.canGroup
            && lhs.isSelected == rhs.isSelected
            && lhs.isReorderingSpaces == rhs.isReorderingSpaces
            && lhs.isDropTarget == rhs.isDropTarget
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("NavigationShelfSpaceRow")
        let isVoiceTarget = store.voice.isOpen && store.voice.targetSpaceKey == space.spaceKey
        // A settled Space asks for nothing.
        let attention = space.settledOutcome == nil ? space.attention : nil
        let showPreview = store.showSpacePreviewAndBranch
        let cleanBranch = showPreview ? space.gitBranch?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let cleanLastLine = showPreview ? space.lastLine?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let rowBorderColor: Color = {
            if let attention {
                return attention == .blocked ? palette.blocked.opacity(0.50) : palette.working.opacity(0.45)
            }
            return isSelected ? palette.hairlineStrong : Color.clear
        }()

        // One tap away where the work just ended, or on the Space that is open. The menu has them for all.
        let showsChips = store.hasSpaceInbox && !isReorderingSpaces && space.settledOutcome == nil
            && (attention == .doneUnread || (isSelected && attention == nil && !space.isActivelyWorking))

        return VStack(alignment: .leading, spacing: scale.spacing(8)) {
            mainRow(attention: attention, isVoiceTarget: isVoiceTarget, cleanBranch: cleanBranch, cleanLastLine: cleanLastLine)
            if showsChips {
                SpaceOutcomeChips(isBusy: store.inboxInFlight.contains(space.spaceKey)) { outcome in
                    DeskHaptics.light()
                    Task { await store.settleSpace(space, as: outcome) }
                }
                .padding(.leading, scale.size(14) + scale.spacing(10))
            }
        }
        .padding(.horizontal, scale.spacing(10))
        .padding(.vertical, scale.spacing(9))
        .background(
            isSelected ? palette.surfaceElevated : Color.clear,
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(rowBorderColor, lineWidth: attention != nil ? 1.2 : 1)
        )
        .overlay(alignment: .top) {
            if isReorderingSpaces && isDropTarget {
                Capsule()
                    .fill(palette.accent)
                    .frame(height: scale.size(2.5))
                    .padding(.horizontal, scale.spacing(8))
                    .offset(y: -1.5)
            }
        }
        .modifier(RailDrag(item: canGroup ? .space(workspaceId: space.workspaceId) : nil) {
            Text(space.label)
                .font(.system(size: scale.size(13.5), weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, scale.spacing(12))
                .padding(.vertical, scale.spacing(8))
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        })
        .modifier(SpaceReorderDrop(isEnabled: canReorder) { sourceWorkspaceId in
            setDropTarget(space.workspaceId, false)
            guard isReorderingSpaces, sourceWorkspaceId != space.workspaceId else { return false }
            DeskHaptics.light()
            Task {
                await store.moveSpace(workspaceId: sourceWorkspaceId, to: space.workspaceId)
            }
            return true
        } onTargeted: { targeted in
            setDropTarget(space.workspaceId, targeted && isReorderingSpaces)
        })
    }

    private func mainRow(
        attention: SpaceAttentionKind?,
        isVoiceTarget: Bool,
        cleanBranch: String?,
        cleanLastLine: String?
    ) -> some View {
        let hasMenu = space.canRollOver || !space.isProtectedSystemSpace || totalCount > 1 || store.hasSpaceInbox

        return HStack(spacing: scale.spacing(8)) {
            Button {
                withLiveSpace(onSelectSpace)
            } label: {
                HStack(spacing: scale.spacing(10)) {
                    VStack(spacing: scale.spacing(3)) {
                        ZStack {
                            if let attention {
                                Circle()
                                    .stroke(
                                        attention == .blocked ? palette.blocked.opacity(0.55) : palette.working.opacity(0.55),
                                        lineWidth: 1.5
                                    )
                                    .frame(width: scale.size(13), height: scale.size(13))
                            }
                            Circle()
                                .fill(attention == .doneUnread ? palette.working : palette.color(for: space.status))
                                .frame(width: scale.size(8), height: scale.size(8))
                        }
                        if isVoiceTarget {
                            Image(systemName: "waveform")
                                .font(.system(size: scale.size(9), weight: .bold))
                                .foregroundStyle(palette.voiceActive)
                        }
                    }
                    .frame(width: scale.size(14))

                    VStack(alignment: .leading, spacing: scale.spacing(2.5)) {
                        HStack(spacing: scale.spacing(5)) {
                            Text(space.label)
                                .font(.system(size: scale.size(14), weight: isSelected || attention != nil ? .semibold : .medium))
                                .foregroundStyle(palette.inkPrimary)
                                .sidebarNameLines(space.label, scale)
                            if space.isVoiceSealed {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: scale.size(9.5), weight: .semibold))
                                    .foregroundStyle(palette.inkTertiary)
                            }
                        }

                        if canGroup, let group = space.awayFromGroup {
                            SpaceGroupTag(name: group, isWaiting: !space.isPinned && space.settledOutcome == nil)
                        }

                        let meta = space.primaryPaneMetadata
                        if meta.primaryModelHeadline != nil || meta.contextCompactLabel != nil || (cleanBranch?.isEmpty == false) {
                            SidebarLine {
                                HStack(spacing: scale.spacing(6)) {
                                    facts(meta)
                                    branchTag(cleanBranch)
                                }
                            } stacked: {
                                VStack(alignment: .leading, spacing: scale.spacing(2.5)) {
                                    HStack(spacing: scale.spacing(6)) { facts(meta) }
                                    branchTag(cleanBranch)
                                }
                            }
                        }

                        if let cleanLastLine, !cleanLastLine.isEmpty {
                            Text(cleanLastLine)
                                .font(.system(size: scale.size(11.5)))
                                .foregroundStyle(palette.inkSecondary)
                                .lineLimit(scale.lines(1))
                                .truncationMode(.tail)
                        }
                    }

                    Spacer(minLength: 4)

                    if let outcome = space.settledOutcome {
                        Image(systemName: outcome.symbolName)
                            .font(.system(size: scale.size(13), weight: .semibold))
                            .foregroundStyle(palette.color(for: outcome))
                            .accessibilityLabel("Settled as \(outcome.title)")
                    } else if attention == .doneUnread && space.openDecisionCount == 0 {
                        Text("Done")
                            .font(.system(size: scale.size(9.5), weight: .bold))
                            .sidebarPillText(scale)
                            .foregroundStyle(.black)
                            .padding(.horizontal, scale.spacing(6.5))
                            .padding(.vertical, scale.spacing(2))
                            .background(palette.working, in: Capsule())
                    }

                    if space.openDecisionCount > 0 {
                        Text("\(space.openDecisionCount)")
                            .font(.system(size: scale.size(10), weight: .bold).monospacedDigit())
                            .sidebarPillText(scale)
                            .foregroundStyle(.black)
                            .padding(.horizontal, scale.spacing(6))
                            .padding(.vertical, scale.spacing(2))
                            .background(palette.accent, in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isReorderingSpaces && totalCount > 1 {
                HStack(spacing: scale.spacing(4)) {
                    Button {
                        DeskHaptics.light()
                        moveSpace(delta: -1)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: scale.size(12), weight: .semibold))
                            .foregroundStyle(index > 0 ? palette.inkPrimary : palette.inkTertiary.opacity(0.35))
                            // Three controls in one row: they grow slowly, so that the name keeps its room.
                            .frame(width: scale.spacing(28), height: scale.spacing(28))
                            .background(palette.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)
                    .accessibilityLabel("Move \(space.label) up")

                    Button {
                        DeskHaptics.light()
                        moveSpace(delta: 1)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: scale.size(12), weight: .semibold))
                            .foregroundStyle(index < totalCount - 1 ? palette.inkPrimary : palette.inkTertiary.opacity(0.35))
                            .frame(width: scale.spacing(28), height: scale.spacing(28))
                            .background(palette.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(index >= totalCount - 1)
                    .accessibilityLabel("Move \(space.label) down")

                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: scale.size(13), weight: .medium))
                        .foregroundStyle(palette.inkTertiary)
                        .frame(width: scale.spacing(26), height: scale.spacing(28))
                        .contentShape(Rectangle())
                        .draggable(space.workspaceId)
                        .accessibilityLabel("Drag to reorder \(space.label)")
                }
            } else if hasMenu {
                Menu {
                    SpaceInboxMenuItems(store: store, space: space)
                    SpaceGroupMenuItems(store: store, space: space, ask: onGroupPrompt)
                    if canReorder, totalCount > 1 {
                        if index > 0 {
                            Button {
                                DeskHaptics.light()
                                moveSpace(delta: -1)
                            } label: {
                                Label("Move Up", systemImage: "arrow.up")
                            }
                        }
                        if index < totalCount - 1 {
                            Button {
                                DeskHaptics.light()
                                moveSpace(delta: 1)
                            } label: {
                                Label("Move Down", systemImage: "arrow.down")
                            }
                        }
                        Divider()
                    }
                    if space.canRollOver {
                        Button {
                            withLiveSpace(onRollover)
                        } label: {
                            Label("Roll Over Lead", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(store.isRollingOver)
                    }
                    if !space.isProtectedSystemSpace {
                        Button {
                            onDismiss()
                            withLiveSpace(onRenameSpace)
                        } label: {
                            Label("Rename Space", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            onDismiss()
                            withLiveSpace(onCloseSpace)
                        } label: {
                            Label("Retire Space", systemImage: "archivebox")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: scale.size(13), weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                        .frame(width: scale.size(28), height: scale.size(28))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Actions for \(space.label)")
            }
        }
    }

    @ViewBuilder
    private func facts(_ meta: SessionMetadataSummary) -> some View {
        if let headline = meta.primaryModelHeadline {
            Text(headline)
                .font(.system(size: scale.size(11), design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
                .lineLimit(1)
        }

        if let ctxCompact = meta.contextCompactLabel {
            Text(ctxCompact)
                .font(.system(size: scale.size(10.5), weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(contextColor(for: meta.contextSeverity))
        }
    }

    @ViewBuilder
    private func branchTag(_ cleanBranch: String?) -> some View {
        if let cleanBranch, !cleanBranch.isEmpty {
            HStack(spacing: scale.spacing(2.5)) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: scale.size(8.5), weight: .semibold))
                Text(cleanBranch)
                    .font(.system(size: scale.size(10), weight: .medium, design: .monospaced))
                    .lineLimit(1)
            }
            .foregroundStyle(palette.inkSecondary)
            .padding(.horizontal, scale.spacing(5.5))
            .padding(.vertical, scale.spacing(1.5))
            .background(palette.surfaceMuted, in: Capsule())
        }
    }

    private func withLiveSpace(_ action: (Space) -> Void) {
        guard let live = store.liveSpace(forKey: space.spaceKey) else { return }
        action(live)
    }

    private func moveSpace(delta: Int) {
        guard let live = store.liveSpace(forKey: space.spaceKey) else { return }
        Task { await store.moveSpace(live, delta: delta) }
    }

    private func contextColor(for severity: ContextSeverity) -> Color {
        switch severity {
        case .normal: return palette.inkTertiary
        case .warning: return palette.waiting
        case .critical: return palette.blocked
        }
    }
}
