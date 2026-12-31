import DeskCore
import SwiftUI

// MARK: - Inbox rail (JND-145)
//
// Views in `DeskShared` are compiled into both apps. They use only what both themes offer.

extension DeskPalette {
    /// Finished green, paused yellow, dropped red.
    func color(for outcome: SpaceOutcome) -> Color {
        switch outcome {
        case .finished: return working
        case .paused: return waiting
        case .dropped: return blocked
        }
    }
}

/// Text sizes of the shared views: a phone needs larger ones than a Mac.
enum SharedMetrics {
    #if os(macOS)
    static let caption: CGFloat = 10
    static let body: CGFloat = 11.5
    static let touchHeight: CGFloat = 22
    static let rowSpacing: CGFloat = 3
    #else
    static let caption: CGFloat = 11.5
    static let body: CGFloat = 13.5
    static let touchHeight: CGFloat = 32
    static let rowSpacing: CGFloat = 4
    #endif
}

/// The Spaces in their sections. `row` draws one Space by its key.
struct SpaceInboxSectionsView<Row: View>: View {
    let sections: SpaceInboxSections
    let preferences: SpaceRailPreferences
    let onChangePreferences: (SpaceRailPreferences) -> Void
    /// Nil when the server has no groups.
    var groupActions: SpaceGroupActions?
    @ViewBuilder let row: (_ spaceKey: String) -> Row

    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        if !sections.pinned.isEmpty {
            header("PINNED", count: sections.pinned.count)
            rows(sections.pinned)
        }

        RailDropArea(target: .needsYou, onDrop: groupActions?.drop) { isTargeted in
            header("NEEDS YOU / READY", count: sections.needsYou.count, isTargeted: isTargeted)
            if sections.needsYou.isEmpty {
                Text("Nothing waits for you")
                    .font(.system(size: scale.size(SharedMetrics.body)))
                    .foregroundStyle(palette.inkTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, scale.spacing(10))
                    .padding(.vertical, scale.spacing(4))
            } else {
                rows(sections.needsYou)
            }
        }

        if let groups = sections.groups {
            ForEach(groups) { group in
                SpaceGroupSectionView(
                    group: group,
                    isFirst: group.id == groups.first?.id,
                    isLast: group.id == groups.last?.id,
                    isCollapsed: preferences.collapsedGroupIds.contains(group.id),
                    actions: groupActions,
                    onToggle: { onChangePreferences(preferences.togglingGroup(group.id)) },
                    row: row
                )
            }
        }

        if !sections.working.isEmpty {
            RailDropArea(target: .working, onDrop: groupActions?.drop) { isTargeted in
                header("WORKING", count: sections.working.count, isCollapsed: preferences.isWorkingCollapsed, isTargeted: isTargeted) {
                    var next = preferences
                    next.isWorkingCollapsed.toggle()
                    onChangePreferences(next)
                }
                if !preferences.isWorkingCollapsed { rows(sections.working) }
            }
        }

        if !sections.settled.isEmpty {
            header("SETTLED", count: sections.settled.count, isCollapsed: preferences.isSettledCollapsed) {
                var next = preferences
                next.isSettledCollapsed.toggle()
                onChangePreferences(next)
            }
            if !preferences.isSettledCollapsed { rows(sections.settled.map(\.spaceKey)) }
        }
    }

    private func rows(_ keys: [String]) -> some View {
        ForEach(keys, id: \.self) { row($0) }
    }

    private func header(_ title: String, count: Int, isTargeted: Bool = false) -> some View {
        headerLabel(title, count: count, symbol: nil, isTargeted: isTargeted)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
    }

    private func header(
        _ title: String,
        count: Int,
        isCollapsed: Bool,
        isTargeted: Bool = false,
        toggle: @escaping () -> Void
    ) -> some View {
        Button(action: toggle) {
            headerLabel(title, count: count, symbol: isCollapsed ? "chevron.right" : "chevron.down", isTargeted: isTargeted)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title.capitalized), \(count) Spaces")
        .accessibilityHint(isCollapsed ? "Shows them" : "Hides them")
    }

    /// `isTargeted`: a Space is held over a section that is no group, which takes it out of its own.
    private func headerLabel(_ title: String, count: Int, symbol: String?, isTargeted: Bool) -> some View {
        HStack(spacing: scale.spacing(5)) {
            Text(title)
                .font(.system(size: scale.size(SharedMetrics.caption), weight: .semibold))
                .tracking(0.8)
            Text("\(count)")
                .font(.system(size: scale.size(SharedMetrics.caption), weight: .medium).monospacedDigit())
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: scale.size(SharedMetrics.caption - 2), weight: .bold))
            }
            Spacer(minLength: 0)
            if isTargeted {
                Text("Ungroup")
                    .font(.system(size: scale.size(SharedMetrics.caption), weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
        }
        .foregroundStyle(palette.inkTertiary)
        .padding(.horizontal, scale.spacing(10))
        .frame(minHeight: scale.size(SharedMetrics.touchHeight))
        .padding(.top, scale.size(5))
        .contentShape(Rectangle())
    }
}

/// Switches between the inbox and the flat list of all Spaces.
struct FlatListToggle: View {
    let store: DeskStore
    /// Width and height of the area that takes the tap.
    let size: CGFloat
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let isFlat = store.railPreferences.isFlat
        Button {
            var next = store.railPreferences
            next.isFlat.toggle()
            store.setRailPreferences(next)
        } label: {
            Image(systemName: isFlat ? "tray" : "list.bullet")
                .foregroundStyle(palette.inkSecondary)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .help(isFlat ? "Show the inbox" : "Show all Spaces in one flat list")
        .accessibilityLabel(isFlat ? "Show the inbox" : "Show the flat list")
    }
}

/// One tap settles the Space with that outcome.
struct SpaceOutcomeChips: View {
    /// Symbols only, for a row that has little room.
    var isCompact = false
    let isBusy: Bool
    let onChoose: (SpaceOutcome) -> Void
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        SidebarLine {
            chips(hasTitles: !isCompact)
        } stacked: {
            // Three symbols say more than three titles cut down to a letter.
            chips(hasTitles: false)
        }
        .disabled(isBusy)
        .opacity(isBusy ? 0.4 : 1)
    }

    private func chips(hasTitles: Bool) -> some View {
        HStack(spacing: scale.spacing(isCompact ? 3 : 6)) {
            ForEach(SpaceOutcome.allCases) { outcome in
                let tint = palette.color(for: outcome)
                Button { onChoose(outcome) } label: {
                    HStack(spacing: scale.spacing(4)) {
                        Image(systemName: outcome.symbolName)
                        if hasTitles { Text(outcome.title).lineLimit(1) }
                    }
                    .font(.system(size: scale.size(isCompact ? 12 : SharedMetrics.caption), weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, scale.spacing(isCompact ? 1 : 9))
                    .frame(minHeight: scale.size(isCompact ? 14 : SharedMetrics.touchHeight - 4))
                    .background(tint.opacity(isCompact ? 0 : 0.14), in: Capsule())
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Settle as \(outcome.title): \(outcome.help). The agent keeps running.")
                .accessibilityLabel("Settle as \(outcome.title)")
            }
        }
    }
}

/// The inbox part of a Space's menu. Empty when the server has no inbox.
struct SpaceInboxMenuItems: View {
    let store: DeskStore
    let space: SpaceChromeSummary

    var body: some View {
        if store.hasSpaceInbox {
            if space.settledOutcome != nil {
                Button { Task { await store.wakeSpace(space) } } label: {
                    Label("Bring Back to Inbox", systemImage: "tray.and.arrow.up")
                }
            } else {
                Button { Task { await store.setPinned(space, !space.isPinned) } } label: {
                    Label(space.isPinned ? "Unpin" : "Pin", systemImage: space.isPinned ? "pin.slash" : "pin")
                }
            }
            Menu {
                ForEach(SpaceOutcome.allCases) { outcome in
                    Button { Task { await store.settleSpace(space, as: outcome) } } label: {
                        Label("\(outcome.title): \(outcome.help)", systemImage: outcome.symbolName)
                    }
                }
            } label: {
                Label(space.settledOutcome == nil ? "Settle" : "Change Outcome", systemImage: "tray.and.arrow.down")
            }
            Divider()
        }
    }
}
