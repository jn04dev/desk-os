import DeskCore
import SwiftUI

// MARK: - Groups in the rail (JND-182)

/// What the person is asked for: a name, or whether to delete.
enum SpaceGroupPrompt: Equatable {
    case create(spaceKey: String?)
    case rename(id: String, name: String)
    case delete(id: String, name: String)
}

/// What the rail can do with groups. A server without groups gives none of this.
struct SpaceGroupActions {
    let drop: (RailDragItem, RailDropTarget) -> Bool
    /// One place up (-1) or down (1).
    let move: (_ id: String, _ step: Int) -> Void
    let ask: (SpaceGroupPrompt) -> Void
}

extension SpaceGroupActions {
    @MainActor
    init?(store: DeskStore, ask: @escaping (SpaceGroupPrompt) -> Void) {
        guard store.hasSpaceGroups else { return nil }
        self.init(
            drop: { store.dropOnRail($0, on: $1) },
            move: { id, step in Task { await store.moveGroup(id: id, by: step) } },
            ask: ask
        )
    }
}

/// A part of the rail that takes a dropped Space or group as a whole. Without `onDrop` it adds nothing.
struct RailDropArea<Content: View>: View {
    let target: RailDropTarget
    let onDrop: ((RailDragItem, RailDropTarget) -> Bool)?
    @ViewBuilder let content: (_ isTargeted: Bool) -> Content

    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale
    @State private var isTargeted = false

    var body: some View {
        if let onDrop {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            VStack(alignment: .leading, spacing: scale.spacing(SharedMetrics.rowSpacing)) { content(isTargeted) }
                .background(palette.accent.opacity(isTargeted ? 0.10 : 0), in: shape)
                .overlay { shape.strokeBorder(palette.accent.opacity(isTargeted ? 0.75 : 0), lineWidth: 1.5).allowsHitTesting(false) }
                .contentShape(Rectangle())
                .dropDestination(for: String.self) { payloads, _ in
                    isTargeted = false
                    return payloads.first.map { onDrop(RailDragItem(payload: $0), target) } ?? false
                } isTargeted: { isTargeted = $0 }
        } else {
            content(false)
        }
    }
}

/// Lets a view be dragged, with nil not at all.
struct RailDrag<Preview: View>: ViewModifier {
    let item: RailDragItem?
    @ViewBuilder let preview: () -> Preview

    func body(content: Content) -> some View {
        if let item { content.draggable(item.payload, preview: preview) } else { content }
    }
}

/// Reordering in the flat list: takes another Space on this row. Where it is off, the area behind takes the drop.
struct SpaceReorderDrop: ViewModifier {
    let isEnabled: Bool
    let onDrop: (_ workspaceId: String) -> Bool
    let onTargeted: (Bool) -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.dropDestination(for: String.self) { items, _ in
                items.first.map(onDrop) ?? false
            } isTargeted: { onTargeted($0) }
        } else {
            content
        }
    }
}

/// One group with its Spaces. The whole area takes a drop.
struct SpaceGroupSectionView<Row: View>: View {
    let group: SpaceInboxSections.GroupSection
    let isFirst: Bool
    let isLast: Bool
    let isCollapsed: Bool
    let actions: SpaceGroupActions?
    let onToggle: () -> Void
    @ViewBuilder let row: (_ spaceKey: String) -> Row

    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        RailDropArea(target: .group(id: group.id), onDrop: actions?.drop) { _ in
            header
            if !isCollapsed {
                if group.spaceKeys.isEmpty {
                    Text("Move a Space here")
                        .font(.system(size: scale.size(SharedMetrics.body)))
                        .foregroundStyle(palette.inkTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, scale.spacing(10))
                        .padding(.vertical, scale.spacing(4))
                } else {
                    ForEach(group.spaceKeys, id: \.self) { row($0) }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) { label }
                .buttonStyle(.plain)
                .accessibilityLabel("\(group.name), \(group.spaceKeys.count) Spaces\(group.unreadCount > 0 ? ", \(group.unreadCount) done" : "")")
                .accessibilityHint(isCollapsed ? "Shows them" : "Hides them")
            #if os(iOS)
            if actions != nil {
                Menu { menuItems } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: scale.size(13), weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                        .frame(width: scale.size(44), height: scale.size(SharedMetrics.touchHeight))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Actions for \(group.name)")
            }
            #endif
        }
        .padding(.top, scale.size(5))
        .modifier(RailDrag(item: actions == nil ? nil : .group(id: group.id)) {
            Text(group.name)
                .font(.system(size: scale.size(SharedMetrics.body), weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, scale.spacing(10))
                .padding(.vertical, scale.spacing(6))
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        })
        #if os(macOS)
        .contextMenu { if actions != nil { menuItems } }
        #endif
    }

    private var label: some View {
        HStack(spacing: scale.spacing(5)) {
            Text(group.name)
                .font(.system(size: scale.size(SharedMetrics.caption + 0.5), weight: .semibold))
                .foregroundStyle(palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Text("\(group.spaceKeys.count)")
                .font(.system(size: scale.size(SharedMetrics.caption), weight: .medium).monospacedDigit())
            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: scale.size(SharedMetrics.caption - 2), weight: .bold))
            if isCollapsed, group.unreadCount > 0 {
                Circle().fill(palette.working).frame(width: scale.size(6), height: scale.size(6))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.inkTertiary)
        .padding(.horizontal, scale.spacing(10))
        .frame(minHeight: scale.size(SharedMetrics.touchHeight))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var menuItems: some View {
        if let actions {
            Button { actions.ask(.rename(id: group.id, name: group.name)) } label: { Label("Rename", systemImage: "pencil") }
            if !isFirst {
                Button { actions.move(group.id, -1) } label: { Label("Move Up", systemImage: "arrow.up") }
            }
            if !isLast {
                Button { actions.move(group.id, 1) } label: { Label("Move Down", systemImage: "arrow.down") }
            }
            Divider()
            Button(role: .destructive) { actions.ask(.delete(id: group.id, name: group.name)) } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

/// The group part of a Space's menu, for whoever does not drag. Empty when the server has no groups.
struct SpaceGroupMenuItems: View {
    let store: DeskStore
    let space: SpaceChromeSummary
    let ask: (SpaceGroupPrompt) -> Void

    var body: some View {
        if let groups = store.chrome.inboxSections?.groups {
            Menu {
                ForEach(groups) { group in
                    Button { Task { await store.moveSpace(space, toGroup: group.id) } } label: {
                        if space.groupId == group.id {
                            Label(group.name, systemImage: "checkmark")
                        } else {
                            Text(group.name)
                        }
                    }
                }
                if !groups.isEmpty { Divider() }
                Button { ask(.create(spaceKey: space.spaceKey)) } label: { Label("New Group…", systemImage: "folder.badge.plus") }
                if space.groupId != nil {
                    Button { Task { await store.moveSpace(space, toGroup: nil) } } label: { Label("Ungroup", systemImage: "folder.badge.minus") }
                }
            } label: {
                Label("Move to Group", systemImage: "folder")
            }
            if space.isPlacedByPerson {
                Button { Task { await store.resetGroup(of: space) } } label: { Label("Reset to Auto", systemImage: "wand.and.stars") }
                    .help("Lets Desk choose the group for this Space again.")
            }
            Divider()
        }
    }
}

/// Makes an empty group.
struct NewGroupButton: View {
    /// Width and height of the area that takes the tap.
    let size: CGFloat
    let action: () -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        Button(action: action) {
            Image(systemName: "folder.badge.plus")
                .foregroundStyle(palette.inkSecondary)
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .help("New Group")
        .accessibilityLabel("New Group")
    }
}

/// The group of a Space that stands in another section for now.
struct SpaceGroupTag: View {
    let name: String
    /// It is there because it needs the person, and not because it is pinned or settled.
    let isWaiting: Bool
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        HStack(spacing: scale.spacing(3)) {
            Image(systemName: "folder")
                .font(.system(size: scale.size(SharedMetrics.caption - 2), weight: .semibold))
            Text(name)
                .font(.system(size: scale.size(SharedMetrics.caption), weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(palette.inkTertiary)
        .help(isWaiting ? "Waits here until you handle it, then goes back to \(name)." : name)
        .accessibilityElement(children: .combine)
    }
}

/// Asks for the name of a group, and before a group is deleted.
struct SpaceGroupPrompts: ViewModifier {
    let store: DeskStore
    @Binding var prompt: SpaceGroupPrompt?
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: prompt) { _, next in
                if case .rename(_, let current) = next { name = current } else if next != nil { name = "" }
            }
            // The name in the question may belong to private Spaces.
            .onChange(of: store.canAccessLocalSpaces) {
                prompt = nil
                name = ""
            }
            .alert(isRenaming ? "Rename" : "New Group", isPresented: isShown { !$0.isDelete }, presenting: prompt) { asked in
                TextField("Group name", text: $name)
                Button(isRenaming ? "Rename" : "Create") { submit(asked) }
                Button("Cancel", role: .cancel) {}
            }
            .alert(deleteTitle, isPresented: isShown(\.isDelete), presenting: prompt) { asked in
                Button("Delete", role: .destructive) { submit(asked) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Its Spaces stay open and go back to the ungrouped sections. Their agents and terminals keep running.")
            }
    }

    private var isRenaming: Bool {
        if case .rename = prompt { return true }
        return false
    }

    private var deleteTitle: String {
        if case .delete(_, let name) = prompt { return "Delete the group \(name)?" }
        return "Delete"
    }

    private func isShown(_ matches: @escaping (SpaceGroupPrompt) -> Bool) -> Binding<Bool> {
        Binding(get: { prompt.map(matches) ?? false }, set: { if !$0 { prompt = nil } })
    }

    private func submit(_ asked: SpaceGroupPrompt) {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch asked {
        case .create(let spaceKey):
            guard !typed.isEmpty else { return }
            let space = store.chrome.summary(for: spaceKey)
            // The Space was closed meanwhile: a group for it makes no sense any more.
            guard spaceKey == nil || space != nil else { return }
            Task { await store.createGroup(named: typed, with: space) }
        case .rename(let id, let current):
            guard !typed.isEmpty, typed != current else { return }
            Task { await store.renameGroup(id: id, to: typed) }
        case .delete(let id, _):
            Task { await store.deleteGroup(id: id) }
        }
    }
}

private extension SpaceGroupPrompt {
    var isDelete: Bool {
        if case .delete = self { return true }
        return false
    }
}
