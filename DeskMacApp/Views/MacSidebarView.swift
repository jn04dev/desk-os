import DeskCore
import SwiftUI

/// Pure Spaces-only left sidebar (all approvals, decisions, and review items live in top-bar `Agenda`).
struct MacSidebarView: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette
    @State private var dropTargetWorkspaceId: String?
    @State private var groupPrompt: SpaceGroupPrompt?

    private var scale: SidebarFontScale { store.spacesSidebarFontScale }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacSidebarView")
        VStack(spacing: 0) {
            // Subtle Brand Logo + Quick Jump trigger. It lines up with the window's top bar, so it keeps its size.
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
                VStack(alignment: .leading, spacing: scale.spacing(3)) {
                    SidebarLine {
                        // The larger buttons bring their own room.
                        HStack(spacing: scale == .standard ? nil : 0) {
                            listTitle
                            Spacer()
                            listButtons
                        }
                    } stacked: {
                        VStack(alignment: .leading, spacing: 0) {
                            listTitle
                            HStack(spacing: 0) { listButtons }
                        }
                    }
                    .padding(.horizontal, scale.spacing(10))
                    .padding(.bottom, scale.spacing(2))
                    .agendaMark("spaces-header")

                    // Crisp one-line fleet rollup strip in Spaces header
                    let rollup = store.chrome.fleetRollup
                    HStack(spacing: scale.spacing(5)) {
                        Circle()
                            .fill(
                                rollup.blockedCount > 0
                                    ? palette.blocked
                                    : (rollup.doneUnreadCount > 0 ? palette.working : (rollup.workingCount > 0 ? palette.accent : palette.inkTertiary))
                            )
                            .frame(width: scale.size(5.5), height: scale.size(5.5))
                        Text(rollup.formattedText)
                            .font(.system(size: scale.size(10.5), weight: .medium))
                            .foregroundStyle(rollup.isAllQuiet ? palette.inkTertiary : palette.inkSecondary)
                            .lineLimit(scale.lines(1))
                        Spacer(minLength: 2)
                    }
                    .help(rollup.formattedText)
                    .padding(.horizontal, scale.spacing(10))
                    .padding(.bottom, scale.spacing(5))

                    let orderedSpaces = store.chrome.sortedSpaces
                    if orderedSpaces.isEmpty {
                        Text(store.isConnected ? "No active Spaces" : "Connecting...")
                            .font(.system(size: scale.size(12)))
                            .foregroundStyle(palette.inkTertiary)
                            .padding(.horizontal, scale.spacing(10))
                            .padding(.vertical, scale.spacing(8))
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
                .padding(.horizontal, scale.spacing(8))
                .padding(.vertical, scale.spacing(4))
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            // Sidebar Footer: Connection Status + Theme Toggle + Settings
            SidebarLine {
                HStack(spacing: scale.spacing(8)) {
                    connectionStatus
                    Spacer()
                    footerButtons
                }
            } stacked: {
                VStack(alignment: .leading, spacing: scale.spacing(2)) {
                    connectionStatus
                    HStack(spacing: scale.spacing(8)) {
                        Spacer()
                        footerButtons
                    }
                }
            }
            .padding(.horizontal, scale.spacing(12))
            .padding(.vertical, scale.spacing(9))
            .agendaMark("spaces-footer")
        }
        .environment(\.sidebarFontScale, scale)
        .background(palette.sidebarBG)
        .modifier(SpaceGroupPrompts(store: store, prompt: $groupPrompt))
    }

    private var listTitle: some View {
        Text("SPACES")
            .font(.system(size: scale.size(10.5), weight: .semibold))
            .tracking(1.0)
            .foregroundStyle(palette.inkTertiary)
    }

    @ViewBuilder
    private var listButtons: some View {
        if store.hasSpaceGroups, !store.railPreferences.isFlat {
            NewGroupButton(size: scale.size(20)) { groupPrompt = .create(spaceKey: nil) }
                .font(.system(size: scale.size(11), weight: .semibold))
                .buttonStyle(.plain)
        }
        if store.hasSpaceInbox {
            FlatListToggle(store: store, size: scale.size(20))
                .font(.system(size: scale.size(11), weight: .semibold))
                .buttonStyle(.plain)
        }
        Button {
            Task { await store.createTerminal() }
        } label: {
            Image(systemName: "terminal")
                .font(.system(size: scale.size(11), weight: .semibold))
                .foregroundStyle(palette.inkSecondary)
                .frame(width: scale.size(20), height: scale.size(20))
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
                .font(.system(size: scale.size(11), weight: .semibold))
                .foregroundStyle(palette.inkSecondary)
                .frame(width: scale.size(20), height: scale.size(20))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("New Space (⌘N)")
        .tourRegion(.newSpace, isVisible: router.isSidebarExpanded)
    }

    private var connectionStatus: some View {
        HStack(spacing: scale.spacing(6)) {
            Circle()
                .fill(store.isConnected ? palette.working : palette.waiting)
                .frame(width: scale.size(7), height: scale.size(7))
            Text(store.isLocalLoopbackSession ? "Local Mac" : (store.isConnected ? "Tailscale" : "Reconnecting"))
                .font(.system(size: scale.size(11.5), weight: .medium))
                .foregroundStyle(palette.inkSecondary)
                .lineLimit(1)
        }
        .help(store.serverURLString)
    }

    @ViewBuilder
    private var footerButtons: some View {
        Button {
            store.setAppearance(store.appearance == .studioDark ? .warmLight : .studioDark)
        } label: {
            Image(systemName: palette.isDark ? "sun.max" : "moon")
                .font(.system(size: scale.size(12.5)))
                .foregroundStyle(palette.inkSecondary)
                .frame(width: scale.size(26), height: scale.size(26))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Toggle Studio Dark / Warm Light (⌘⇧A)")
        .tourRegion(.appearance, isVisible: router.isSidebarExpanded)

        Button {
            router.showSettings = true
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: scale.size(12.5)))
                .foregroundStyle(palette.inkSecondary)
                .frame(width: scale.size(26), height: scale.size(26))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Settings & Pairing (⌘,)")
        .tourRegion(.settings, isVisible: router.isSidebarExpanded)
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
    @Environment(\.sidebarFontScale) private var scale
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
            VStack(alignment: .leading, spacing: scale.spacing(3)) {
                HStack(spacing: scale.spacing(8)) {
                    ZStack {
                        if let attention {
                            Circle()
                                .stroke(
                                    attention == .blocked ? palette.blocked.opacity(0.55) : palette.working.opacity(0.55),
                                    lineWidth: 1.4
                                )
                                .frame(width: scale.size(11.5), height: scale.size(11.5))
                        }
                        Circle()
                            .fill(attention == .doneUnread ? palette.working : palette.color(for: space.status))
                            .frame(width: scale.size(7), height: scale.size(7))
                    }
                    .frame(width: scale.size(12), height: scale.size(12))

                    Text(space.label)
                        .font(.system(size: scale.size(13), weight: isSelected || space.isAthena || attention != nil ? .semibold : .regular))
                        .foregroundStyle(isSelected || attention != nil ? palette.inkPrimary : palette.inkSecondary)
                        .sidebarNameLines(space.label, scale)

                    if space.isVoiceSealed {
                        Image(systemName: "lock.fill")
                            .font(.system(size: scale.size(9.5)))
                            .foregroundStyle(palette.inkTertiary)
                    }

                    if isVoiceTarget {
                        Image(systemName: "waveform")
                            .font(.system(size: scale.size(10), weight: .semibold))
                            .foregroundStyle(palette.voiceActive)
                    }

                    Spacer(minLength: 4)

                    if showsChips {
                        // The chips lie over the row, as a button inside this button would not get the click.
                        SpaceOutcomeChips(isCompact: true, isBusy: false, onChoose: { _ in }).hidden()
                    } else if let outcome = space.settledOutcome {
                        Image(systemName: outcome.symbolName)
                            .font(.system(size: scale.size(11), weight: .semibold))
                            .foregroundStyle(palette.color(for: outcome))
                            .help("Settled as \(outcome.title)")
                    } else if attention == .blocked {
                        Circle()
                            .fill(palette.blocked)
                            .frame(width: scale.size(6), height: scale.size(6))
                    } else if space.openDecisionCount > 0 {
                        Text("\(space.openDecisionCount)")
                            .font(.system(size: scale.size(10), weight: .bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .padding(.horizontal, scale.spacing(5))
                            .padding(.vertical, scale.spacing(1))
                            .background(palette.accent, in: Capsule())
                    } else if attention == .doneUnread {
                        Text("Done")
                            .font(.system(size: scale.size(9), weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, scale.spacing(5.5))
                            .padding(.vertical, scale.spacing(1.5))
                            .background(palette.working, in: Capsule())
                    } else if !hasCue, let shortcutIndex {
                        Text("⌘\(shortcutIndex)")
                            .font(.system(size: scale.size(10), design: .monospaced))
                            .foregroundStyle(palette.inkTertiary.opacity(0.65))
                    }
                }

                if hasSidebarMetaRow {
                    SidebarLine {
                        HStack(spacing: scale.spacing(5)) {
                            facts(groupTag: groupTag, meta: meta)
                            branchTag(cleanBranch)
                        }
                    } stacked: {
                        VStack(alignment: .leading, spacing: scale.spacing(3)) {
                            HStack(spacing: scale.spacing(5)) { facts(groupTag: groupTag, meta: meta) }
                            branchTag(cleanBranch)
                        }
                    }
                    .padding(.leading, textInset)
                }

                if let cleanLastLine, !cleanLastLine.isEmpty {
                    Text(cleanLastLine)
                        .font(.system(size: scale.size(11)))
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(scale.lines(1))
                        .truncationMode(.tail)
                        .padding(.leading, textInset)
                }
            }
            .padding(.horizontal, scale.spacing(10))
            .padding(.vertical, scale.spacing((hasSidebarMetaRow || (cleanLastLine?.isEmpty == false)) ? 7.5 : 6.5))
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
                        .frame(height: scale.size(2.5))
                        .padding(.horizontal, scale.spacing(6))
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
                .padding(.horizontal, scale.spacing(10))
                .padding(.vertical, scale.spacing((hasSidebarMetaRow || (cleanLastLine?.isEmpty == false)) ? 7.5 : 6.5))
            }
        }
        .agendaMark("space:\(space.spaceKey)")
        .onHover { isHovered = $0 }
        .modifier(RailDrag(item: canReorder || canGroup ? .space(workspaceId: space.workspaceId) : nil) {
            HStack(spacing: scale.spacing(6)) {
                Circle()
                    .fill(palette.color(for: space.status))
                    .frame(width: scale.size(7), height: scale.size(7))
                Text(space.label)
                    .font(.system(size: scale.size(12.5), weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
            }
            .padding(.horizontal, scale.spacing(10))
            .padding(.vertical, scale.spacing(6))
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

    @ViewBuilder
    private func facts(groupTag: String?, meta: SessionMetadataSummary) -> some View {
        if let groupTag {
            SpaceGroupTag(name: groupTag, isWaiting: !space.isPinned && space.settledOutcome == nil)
        }

        if let headline = meta.primaryModelHeadline {
            Text(headline)
                .font(.system(size: scale.size(10), design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
        }

        if let ctxCompact = meta.contextCompactLabel {
            Text(ctxCompact)
                .font(.system(size: scale.size(10), weight: .semibold, design: .monospaced).monospacedDigit())
                .foregroundStyle(sidebarContextColor(for: meta.contextSeverity))
                .fixedSize()
        }
    }

    @ViewBuilder
    private func branchTag(_ cleanBranch: String?) -> some View {
        if let cleanBranch, !cleanBranch.isEmpty {
            HStack(spacing: scale.spacing(2.5)) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: scale.size(8), weight: .semibold))
                Text(cleanBranch)
                    .font(.system(size: scale.size(9.5), weight: .medium, design: .monospaced))
                    .lineLimit(1)
            }
            .foregroundStyle(palette.inkTertiary)
            .padding(.horizontal, scale.spacing(5))
            .padding(.vertical, scale.spacing(1))
            .background(palette.surfaceMuted.opacity(0.85), in: Capsule())
        }
    }

    /// The lines under the name start where the name does: after the dot and the gap beside it.
    private var textInset: CGFloat { scale.size(12) + scale.spacing(8) }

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
