import DeskCore
import SwiftUI

/// Minimalist `Cmd+K` Quick Jump command palette.
struct MacQuickJumpOverlay: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var searchFocused: Bool

    private enum JumpItem: Identifiable {
        case space(Space)
        case queue(Int)
        case roadmap
        case fleet

        var id: String {
            switch self {
            case .space(let s): return "space:\(s.spaceKey)"
            case .queue: return "nav:queue"
            case .roadmap: return "nav:roadmap"
            case .fleet: return "nav:fleet"
            }
        }

        var title: String {
            switch self {
            case .space(let s): return s.label
            case .queue(let count): return count > 0 ? "Queue (\(count) open)" : "Queue"
            case .roadmap: return "Roadmap"
            case .fleet: return "Fleet Summary"
            }
        }

        var subtitle: String {
            switch self {
            case .space(let s):
                return s.summary.isEmpty ? s.status.rawValue.capitalized : s.summary
            case .queue:
                return "Approvals, open decisions, and daily review items"
            case .roadmap:
                return "Linear Lanes & Nightly Goals"
            case .fleet:
                return "Health strip, active Spaces, and provider quotas"
            }
        }
    }

    private var filteredItems: [JumpItem] {
        var all: [JumpItem] = store.sortedSpaces.map { .space($0) }
        all.append(.queue(store.unifiedQueueBadgeCount))
        all.append(.roadmap)
        all.append(.fleet)

        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { item in
            item.title.lowercased().contains(q) || item.subtitle.lowercased().contains(q)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.inkTertiary)

                    TextField("Jump to Space, Queue, Roadmap, or Fleet Summary...", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.inkPrimary)
                        .focused($searchFocused)
                        .onSubmit {
                            activateSelected()
                        }
                        .onKeyPress(.escape) {
                            dismiss()
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            moveSelection(-1)
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            moveSelection(1)
                            return .handled
                        }

                    Text("ESC")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.surfaceMuted, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Rectangle().fill(palette.hairline).frame(height: 1)

                ScrollView {
                    LazyVStack(spacing: 2) {
                        if filteredItems.isEmpty {
                            Text("No matching destinations")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.inkTertiary)
                                .padding(.vertical, 24)
                        } else {
                            ForEach(Array(filteredItems.enumerated()), id: \.element.id) { idx, item in
                                let isActive = idx == clampedIndex
                                Button {
                                    activate(item)
                                } label: {
                                    HStack(spacing: 10) {
                                        leadingIcon(for: item)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(palette.inkPrimary)
                                                .lineLimit(1)
                                            Text(item.subtitle)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(palette.inkSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if case .space(let s) = item, s.isPrivateLocal {
                                            Image(systemName: "lock.fill")
                                                .font(.system(size: 10))
                                                .foregroundStyle(palette.inkTertiary)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        isActive ? palette.accent.opacity(0.16) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(maxHeight: 320)
            }
            .frame(width: 500)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.hairlineStrong, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
            .padding(.top, 78)
        }
        .onAppear {
            selectedIndex = 0
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
    }

    private func moveSelection(_ delta: Int) {
        let count = filteredItems.count
        guard count > 0 else { return }
        selectedIndex = (clampedIndex + delta + count) % count
    }

    private var clampedIndex: Int {
        guard !filteredItems.isEmpty else { return 0 }
        return min(max(0, selectedIndex), filteredItems.count - 1)
    }

    @ViewBuilder
    private func leadingIcon(for item: JumpItem) -> some View {
        switch item {
        case .space(let s):
            Circle()
                .fill(palette.color(for: s.status))
                .frame(width: 8, height: 8)
                .frame(width: 16)
        case .queue:
            Image(systemName: "tray.full.fill")
                .font(.system(size: 12))
                .foregroundStyle(palette.accent)
                .frame(width: 16)
        case .roadmap:
            Image(systemName: "calendar.day.timeline.left")
                .font(.system(size: 12))
                .foregroundStyle(palette.accent)
                .frame(width: 16)
        case .fleet:
            Image(systemName: "server.rack")
                .font(.system(size: 12))
                .foregroundStyle(palette.inkSecondary)
                .frame(width: 16)
        }
    }

    private func activateSelected() {
        let items = filteredItems
        guard !items.isEmpty else { return }
        activate(items[clampedIndex])
    }

    private func activate(_ item: JumpItem) {
        switch item {
        case .space(let s):
            router.selectSpace(s, store: store)
        case .queue:
            router.destination = .queue
        case .roadmap:
            router.destination = .roadmap
        case .fleet:
            router.destination = .fleet
        }
        dismiss()
    }

    private func dismiss() {
        router.showQuickJump = false
    }
}
