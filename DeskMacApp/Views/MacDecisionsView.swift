import AppKit
import DeskCore
import SwiftUI

typealias MacQueueView = MacDecisionsView

private enum MacUnifiedQueueItem: Identifiable {
    case permission(PermissionPrompt)
    case decision(DecisionCard)
    case reviewItem(ReviewQueueItem)

    var id: String {
        switch self {
        case .permission(let perm): return "perm:\(perm.id)"
        case .decision(let card): return card.status == .open ? "dec:\(card.id)" : "hist-dec:\(card.id)"
        case .reviewItem(let item): return item.status == .open ? "rev:\(item.id)" : "hist-rev:\(item.id)"
        }
    }

    var isActionableOpen: Bool {
        switch self {
        case .permission:
            return true
        case .decision(let card):
            return card.status == .open
        case .reviewItem(let item):
            return item.status == .open
        }
    }
}

private enum PendingHotkeyTarget: Equatable {
    case decision(card: DecisionCard, yes: Bool, customAnswer: String?)
    case permission(prompt: PermissionPrompt, responseText: String)

    var itemId: String {
        switch self {
        case .decision(let card, _, _): return "dec:\(card.id)"
        case .permission(let prompt, _): return "perm:\(prompt.id)"
        }
    }

    var isPositive: Bool {
        switch self {
        case .decision(_, let yes, _): return yes
        case .permission(_, let responseText): return responseText != "deny"
        }
    }

    var toastMessage: String {
        switch self {
        case .decision(let card, let yes, _):
            return "\(yes ? "Approving" : "Denying") \(card.space) decision..."
        case .permission(let prompt, let responseText):
            let verb = responseText == "deny" ? "Denying" : "Allowing once"
            return "\(verb) \(prompt.spaceLabel) permission..."
        }
    }
}

private struct PendingHotkeyAction: Equatable {
    let id: UUID
    let target: PendingHotkeyTarget
}

/// Unified macOS Queue Inbox (`Needs Approval / Decisions`, deduplicated `Review Queue`, collapsed `History`).
struct MacDecisionsView: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette

    @State private var isHistoryExpanded = false
    @State private var selectedItemId: String?
    @State private var replyFocusToken: UInt64 = 0
    @State private var pendingHotkeyAction: PendingHotkeyAction?
    @State private var pendingHotkeyTask: Task<Void, Never>?
    @State private var keyMonitor: Any?

    // Inline quick-add manual task state
    @State private var newTaskTitle = ""
    @State private var newTaskHighPriority = false
    @State private var isSubmittingTask = false
    @FocusState private var quickAddFocused: Bool

    private var activePermissions: [PermissionPrompt] {
        store.visiblePermissions
    }

    private var openDecisions: [DecisionCard] {
        store.openDecisions
    }

    private var openReviewItems: [ReviewQueueItem] {
        store.deduplicatedOpenReviewQueueItems
    }

    private var resolvedDecisions: [DecisionCard] {
        store.resolvedDecisions
    }

    private var completedReviewItems: [ReviewQueueItem] {
        store.deduplicatedCompletedReviewQueueItems
    }

    private var historyCount: Int {
        resolvedDecisions.count + completedReviewItems.count
    }

    private var hasAnyOpenItems: Bool {
        !activePermissions.isEmpty || !openDecisions.isEmpty || !openReviewItems.isEmpty
    }

    private var queueItems: [MacUnifiedQueueItem] {
        var result: [MacUnifiedQueueItem] = []
        result.append(contentsOf: activePermissions.map { .permission($0) })
        result.append(contentsOf: openDecisions.map { .decision($0) })
        result.append(contentsOf: openReviewItems.map { .reviewItem($0) })
        if isHistoryExpanded {
            result.append(contentsOf: resolvedDecisions.map { .decision($0) })
            result.append(contentsOf: completedReviewItems.map { .reviewItem($0) })
        }
        return result
    }

    private var selectedItem: MacUnifiedQueueItem? {
        if let id = selectedItemId, let match = queueItems.first(where: { $0.id == id }) {
            return match
        }
        return queueItems.first
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if store.reviewQueueNeedsUnlock {
                sealedNoticeBanner
            }

            if !hasAnyOpenItems && !isHistoryExpanded {
                emptyQueueState
            } else {
                // Clean 2-column Unified Queue Loop: Left Grouped Inbox + Right Active Detail Card
                HSplitView {
                    queueListColumn
                        .frame(minWidth: 270, idealWidth: 320, maxWidth: 400)

                    detailColumn
                        .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let pending = pendingHotkeyAction {
                hotkeyUndoToast(for: pending)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            collapsibleKeyHintBar
        }
        .background(palette.canvas)
        .onAppear {
            syncSelection()
            installKeyMonitor()
        }
        .onDisappear {
            commitPendingHotkeyActionNow()
            removeKeyMonitor()
        }
        .onChange(of: queueItems.map(\.id)) { _, _ in
            syncSelection()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "tray.full")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accent)
                Text("Queue")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
            }

            if !activePermissions.isEmpty {
                Text("\(activePermissions.count) blocked")
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(palette.blocked, in: Capsule())
            }

            if !openDecisions.isEmpty {
                Text("\(openDecisions.count) decision\(openDecisions.count == 1 ? "" : "s")")
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(palette.accent, in: Capsule())
            }

            if !openReviewItems.isEmpty {
                Text("\(openReviewItems.count) review")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(palette.voiceActive)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(palette.voiceActive.opacity(0.14), in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.voiceActive.opacity(0.32), lineWidth: 1))
            }

            Spacer()

            if historyCount > 0 {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isHistoryExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("History (\(historyCount))")
                            .font(.system(size: 11.5, weight: isHistoryExpanded ? .semibold : .medium).monospacedDigit())
                    }
                    .foregroundStyle(isHistoryExpanded ? palette.inkPrimary : palette.inkSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        isHistoryExpanded ? palette.surfaceElevated : palette.canvas.opacity(0.75),
                        in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .strokeBorder(isHistoryExpanded ? palette.hairlineStrong : palette.hairline, lineWidth: 1)
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .help(isHistoryExpanded ? "Collapse resolved history" : "Show resolved decisions and completed items")
            }

            Button {
                quickAddFocused = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("Add Task")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
            }
            .buttonStyle(MacScalePressButtonStyle())
            .help("Add manual daily task to Review Queue")

            Button {
                Task { await store.refreshNow() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: 28, height: 28)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
            }
            .buttonStyle(MacScalePressButtonStyle())
            .help("Refresh (⌘R)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private var sealedNoticeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.shield")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.inkSecondary)
            Text("Sealed on local Mac — handle private local Queue edits directly on the host Mac.")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.inkSecondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(palette.surfaceElevated)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    // MARK: - Empty Queue State (with Inline Quick-Add + History Toggle)

    private var emptyQueueState: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 24)

            VStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(palette.working)
                Text("Queue is clear")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text("All approvals, decisions, and review items are handled.")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.inkSecondary)
            }

            quickAddTaskComposer
                .frame(maxWidth: 420)

            if historyCount > 0 {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        isHistoryExpanded = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Show History (\(historyCount))")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                }
                .buttonStyle(MacScalePressButtonStyle())
            }

            Spacer(minLength: 24)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Left Grouped Queue List

    private var queueListColumn: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                // GROUP 1: Needs Approval / Decisions
                if !activePermissions.isEmpty || !openDecisions.isEmpty {
                    groupSectionHeader(
                        title: "NEEDS APPROVAL",
                        count: store.unifiedQueueNeedsApprovalCount,
                        accent: !activePermissions.isEmpty ? palette.blocked : palette.accent
                    )

                    ForEach(activePermissions) { perm in
                        let itemId = "perm:\(perm.id)"
                        let isSelected = selectedItem?.id == itemId
                        queueRowButton(
                            badge: perm.spaceLabel,
                            badgeBackground: palette.blocked,
                            badgeForeground: .white,
                            secondaryTag: perm.kind == .approval ? "Approval" : "Input",
                            secondaryTagColor: palette.blocked,
                            title: perm.promptText,
                            subtitle: "\(perm.agent.rawValue.uppercased()) · \(perm.paneId)",
                            isHighPriority: true,
                            isLocal: perm.local,
                            isDone: false,
                            isSelected: isSelected
                        ) {
                            selectedItemId = itemId
                        }
                    }

                    ForEach(openDecisions) { card in
                        let itemId = "dec:\(card.id)"
                        let isSelected = selectedItem?.id == itemId
                        queueRowButton(
                            badge: card.space,
                            badgeBackground: palette.accent,
                            badgeForeground: .black,
                            secondaryTag: "Decision",
                            secondaryTagColor: palette.accent,
                            title: card.question,
                            subtitle: card.recommendation.map { "Rec: \($0)" } ?? card.id,
                            isHighPriority: false,
                            isLocal: card.local,
                            isDone: false,
                            isSelected: isSelected
                        ) {
                            selectedItemId = itemId
                        }
                    }
                }

                // GROUP 2: Review Queue (deduplicated against Group 1) + inline quick-add
                groupSectionHeader(
                    title: "REVIEW QUEUE",
                    count: openReviewItems.count,
                    accent: palette.voiceActive
                )
                .padding(.top, (!activePermissions.isEmpty || !openDecisions.isEmpty) ? 8 : 0)

                quickAddTaskComposer
                    .padding(.bottom, 2)

                if openReviewItems.isEmpty {
                    Text("No open review items")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                } else {
                    ForEach(openReviewItems) { item in
                        reviewQueueListRow(item, idPrefix: "rev")
                    }
                }

                // GROUP 3: History (collapsed by default)
                if historyCount > 0 {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            isHistoryExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isHistoryExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(palette.inkTertiary)
                                .frame(width: 10)
                            Text("HISTORY")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.9)
                                .foregroundStyle(palette.inkTertiary)
                            Text("\(historyCount)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced).monospacedDigit())
                                .foregroundStyle(palette.inkTertiary)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1)
                                .background(palette.surfaceElevated, in: Capsule())
                            Spacer()
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isHistoryExpanded {
                        ForEach(resolvedDecisions) { card in
                            let itemId = "hist-dec:\(card.id)"
                            let isSelected = selectedItem?.id == itemId
                            queueRowButton(
                                badge: card.space,
                                badgeBackground: palette.surfaceMuted,
                                badgeForeground: palette.inkSecondary,
                                secondaryTag: card.status == .withdrawn ? "Withdrawn" : "Answered",
                                secondaryTagColor: palette.inkTertiary,
                                title: card.question,
                                subtitle: card.answer.map { "Answered: \($0)" } ?? card.status.rawValue.capitalized,
                                isHighPriority: false,
                                isLocal: card.local,
                                isDone: true,
                                isSelected: isSelected
                            ) {
                                selectedItemId = itemId
                            }
                        }

                        ForEach(completedReviewItems) { item in
                            reviewQueueListRow(item, idPrefix: "hist-rev")
                        }
                    }
                }
            }
            .padding(10)
        }
        .background(palette.surface)
    }

    private func groupSectionHeader(title: String, count: Int, accent: Color) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(palette.inkTertiary)
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(accent)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(accent.opacity(0.14), in: Capsule())
            }
            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    private var quickAddTaskComposer: some View {
        let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 6) {
            Button {
                newTaskHighPriority.toggle()
            } label: {
                Image(systemName: newTaskHighPriority ? "flag.fill" : "flag")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(newTaskHighPriority ? palette.accent : palette.inkTertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(newTaskHighPriority ? "High priority (click for normal)" : "Normal priority (click to mark high)")

            TextField("Add manual task to Queue...", text: $newTaskTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(palette.inkPrimary)
                .focused($quickAddFocused)
                .disabled(isSubmittingTask)
                .onSubmit {
                    submitQuickTask()
                }
                .onKeyPress(.escape) {
                    newTaskTitle = ""
                    newTaskHighPriority = false
                    quickAddFocused = false
                    return .handled
                }

            if isSubmittingTask {
                ProgressView()
                    .controlSize(.mini)
            } else if !trimmed.isEmpty {
                Button("Add") {
                    submitQuickTask()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                .buttonStyle(MacScalePressButtonStyle())
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6.5)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(quickAddFocused ? palette.accent.opacity(0.55) : palette.hairline, lineWidth: 1)
        )
    }

    private func reviewQueueListRow(_ item: ReviewQueueItem, idPrefix: String) -> some View {
        let itemId = "\(idPrefix):\(item.id)"
        let isSelected = selectedItem?.id == itemId
        let isDone = item.status == .done
        let resolvedSpace = store.resolveReviewQueueSpace(for: item)
        let spaceBadge = item.spaceLabel ?? resolvedSpace?.label
        let hasLink = !(item.linkPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let kindColor = reviewKindColor(for: item.kind)

        return HStack(alignment: .top, spacing: 7) {
            Button {
                let nextStatus: ReviewQueueStatus = isDone ? .open : .done
                Task { _ = await store.setReviewItemStatus(id: item.id, status: nextStatus) }
            } label: {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(isDone ? palette.working : (item.priority == .high ? palette.accent : palette.inkTertiary))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
            .help(isDone ? "Reopen item" : "Mark done")

            Button {
                selectedItemId = itemId
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(reviewKindLabel(for: item.kind))
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(kindColor)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(kindColor.opacity(0.14), in: Capsule())

                        if let spaceBadge, !spaceBadge.isEmpty {
                            Text(spaceBadge)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(palette.inkSecondary)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(palette.surfaceMuted, in: Capsule())
                                .lineLimit(1)
                        }

                        if item.priority == .high && !isDone {
                            Image(systemName: "flag.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(palette.accent)
                        }

                        if hasLink {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(palette.accent.opacity(0.85))
                        }

                        if item.local {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8.5))
                                .foregroundStyle(palette.inkTertiary)
                        }

                        Spacer(minLength: 2)
                    }

                    Text(item.title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isDone ? palette.inkTertiary : palette.inkPrimary)
                        .strikethrough(isDone, color: palette.inkTertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let subtitle = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.inkTertiary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 8.5)
        .background(
            isSelected ? palette.surfaceElevated : Color.clear,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? palette.accent.opacity(0.5) : palette.hairline.opacity(0.6), lineWidth: 1)
        )
        .contextMenu {
            if let space = resolvedSpace {
                Button {
                    router.selectSpace(space, store: store)
                    store.selectedTab = .feed
                } label: {
                    Label("Open Space \(space.label)", systemImage: "arrow.right.circle")
                }
            }
            if let linkPath = item.linkPath?.trimmingCharacters(in: .whitespacesAndNewlines), !linkPath.isEmpty {
                Button {
                    _ = store.openReviewQueueLink(linkPath)
                } label: {
                    Label("Open File Link", systemImage: "doc.text.magnifyingglass")
                }
            }
            if resolvedSpace != nil || hasLink {
                Divider()
            }
            Button {
                let nextStatus: ReviewQueueStatus = isDone ? .open : .done
                Task { _ = await store.setReviewItemStatus(id: item.id, status: nextStatus) }
            } label: {
                Label(isDone ? "Reopen" : "Mark Done", systemImage: isDone ? "arrow.uturn.backward.circle" : "checkmark.circle")
            }
            if item.status != .dismissed {
                Button {
                    Task { _ = await store.setReviewItemStatus(id: item.id, status: .dismissed) }
                } label: {
                    Label("Dismiss", systemImage: "eye.slash")
                }
            }
            Divider()
            Button(role: .destructive) {
                Task { _ = await store.deleteReviewItem(id: item.id) }
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func queueRowButton(
        badge: String,
        badgeBackground: Color,
        badgeForeground: Color,
        secondaryTag: String?,
        secondaryTagColor: Color,
        title: String,
        subtitle: String,
        isHighPriority: Bool,
        isLocal: Bool,
        isDone: Bool,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(badge)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(badgeForeground)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(badgeBackground, in: Capsule())
                        .lineLimit(1)

                    if let secondaryTag {
                        Text(secondaryTag)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(secondaryTagColor)
                    }

                    if isLocal {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(palette.inkTertiary)
                    }

                    Spacer(minLength: 4)

                    if isDone {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.working)
                    } else if isHighPriority {
                        Circle()
                            .fill(palette.blocked)
                            .frame(width: 6, height: 6)
                    }
                }

                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isDone ? palette.inkTertiary : palette.inkPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? palette.surfaceElevated : Color.clear,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? palette.accent.opacity(0.5) : palette.hairline.opacity(0.6), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Right Active Detail Column

    private var detailColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let selectedItem {
                    switch selectedItem {
                    case .permission(let perm):
                        MacPermissionAlertCard(
                            prompt: perm,
                            showSpaceBadge: true,
                            showAgentOptionButtons: store.showAgentOptionButtons,
                            replyFocusToken: replyFocusToken,
                            onSelectSpace: {
                                if let space = store.snapshot.spaces.first(where: { $0.spaceKey == perm.spaceKey }) {
                                    router.selectSpace(space, store: store)
                                }
                            },
                            onRespond: { reply in
                                if pendingHotkeyAction?.target.itemId == selectedItem.id {
                                    cancelPendingHotkeyAction()
                                }
                                let ok = await store.respondToPermission(perm, responseText: reply)
                                if ok { advanceAfterAnswering(answeredId: selectedItem.id) }
                                return ok
                            },
                            onSelectOption: { option in
                                if pendingHotkeyAction?.target.itemId == selectedItem.id {
                                    cancelPendingHotkeyAction()
                                }
                                let ok = await store.respondToPermissionOption(perm, option: option)
                                if ok { advanceAfterAnswering(answeredId: selectedItem.id) }
                                return ok
                            },
                            onOpenTerminal: {
                                store.openTerminal(forPaneId: perm.paneId, inSpaceKey: perm.spaceKey)
                                router.destination = .space(perm.spaceKey)
                            }
                        )
                        .id(perm.id)

                    case .decision(let card):
                        MacDecisionDetailCard(
                            store: store,
                            router: router,
                            card: card,
                            replyFocusToken: replyFocusToken,
                            onBeforeDirectSubmit: {
                                if pendingHotkeyAction?.target.itemId == selectedItem.id {
                                    cancelPendingHotkeyAction()
                                }
                            },
                            onAnswered: {
                                advanceAfterAnswering(answeredId: selectedItem.id)
                            }
                        )
                        .id(card.id)

                    case .reviewItem(let item):
                        MacReviewQueueDetailCard(
                            store: store,
                            router: router,
                            item: item,
                            onMutated: {
                                advanceAfterAnswering(answeredId: selectedItem.id)
                            }
                        )
                        .id(item.id)
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 26))
                            .foregroundStyle(palette.inkTertiary)
                        Text("Select a Queue item")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("Choose an approval, decision, review item, or history entry on the left.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.inkSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 96)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .background(palette.canvas)
    }

    // MARK: - Hotkey Undo Toast (2.5s Undo Window for A / R)

    private func hotkeyUndoToast(for pending: PendingHotkeyAction) -> some View {
        HStack(spacing: 10) {
            Image(systemName: pending.target.isPositive ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(pending.target.isPositive ? palette.working : palette.blocked)

            Text(pending.target.toastMessage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button {
                commitPendingHotkeyActionNow()
            } label: {
                Text("Send Now")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                    )
            }
            .buttonStyle(MacScalePressButtonStyle())

            Button {
                cancelPendingHotkeyAction()
            } label: {
                HStack(spacing: 4) {
                    Text("Undo")
                    Text("Esc")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                }
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(MacScalePressButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surfaceElevated)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.accent.opacity(0.45)).frame(height: 1)
        }
    }

    private func scheduleHotkeyAction(_ target: PendingHotkeyTarget) {
        if let existing = pendingHotkeyAction, existing.target.itemId != target.itemId {
            commitPendingHotkeyActionNow()
        } else {
            cancelPendingHotkeyAction()
        }
        let pending = PendingHotkeyAction(id: UUID(), target: target)
        withAnimation(.easeOut(duration: 0.14)) {
            pendingHotkeyAction = pending
        }
        pendingHotkeyTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, pendingHotkeyAction?.id == pending.id else { return }
            await commitPendingHotkeyAction(pending)
        }
    }

    private func cancelPendingHotkeyAction() {
        pendingHotkeyTask?.cancel()
        pendingHotkeyTask = nil
        if pendingHotkeyAction != nil {
            withAnimation(.easeOut(duration: 0.12)) {
                pendingHotkeyAction = nil
            }
        }
    }

    private func commitPendingHotkeyActionNow() {
        guard let pending = pendingHotkeyAction else { return }
        pendingHotkeyTask?.cancel()
        pendingHotkeyTask = nil
        withAnimation(.easeOut(duration: 0.12)) {
            pendingHotkeyAction = nil
        }
        Task { @MainActor in
            await submitCommittedHotkeyAction(pending)
        }
    }

    private func commitPendingHotkeyAction(_ pending: PendingHotkeyAction) async {
        guard pendingHotkeyAction?.id == pending.id else { return }
        withAnimation(.easeOut(duration: 0.12)) {
            pendingHotkeyAction = nil
        }
        pendingHotkeyTask = nil
        await submitCommittedHotkeyAction(pending)
    }

    private func submitCommittedHotkeyAction(_ pending: PendingHotkeyAction) async {
        switch pending.target {
        case .decision(let card, let yes, let customAnswer):
            let ok = await store.answerDecision(card, yes: yes, customAnswer: customAnswer)
            if ok {
                advanceAfterAnswering(answeredId: "dec:\(card.id)")
            }
        case .permission(let prompt, let responseText):
            let ok = await store.respondToPermission(prompt, responseText: responseText)
            if ok {
                advanceAfterAnswering(answeredId: "perm:\(prompt.id)")
            }
        }
    }

    // MARK: - Collapsible Key-Hint Bar

    private var collapsibleKeyHintBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(palette.hairline).frame(height: 1)

            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        store.setDecisionKeyHintsExpanded(!store.decisionKeyHintsExpanded)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: store.decisionKeyHintsExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                        Image(systemName: "keyboard")
                            .font(.system(size: 10.5))
                        Text("Keys")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(palette.inkSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if store.decisionKeyHintsExpanded {
                    HStack(spacing: 12) {
                        keyHintChip("J / K", label: "Next / Prev")
                        keyHintChip("A", label: "Approve / Allow Once")
                        keyHintChip("R", label: "Reject / Deny")
                        keyHintChip("D", label: "Custom Reply")
                        keyHintChip("Esc", label: "Undo")
                    }
                    .transition(.opacity)
                }

                Spacer()

                if !queueItems.isEmpty, let current = selectedItem,
                   let idx = queueItems.firstIndex(where: { $0.id == current.id })
                {
                    Text("\(idx + 1) / \(queueItems.count)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced).monospacedDigit())
                        .foregroundStyle(palette.inkTertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, store.decisionKeyHintsExpanded ? 7 : 5)
            .background(palette.surface)
        }
    }

    private func keyHintChip(_ key: String, label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                )
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(palette.inkSecondary)
        }
    }

    // MARK: - Helpers & Actions

    private func submitQuickTask() {
        let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSubmittingTask else { return }
        let priority: ReviewQueuePriority = newTaskHighPriority ? .high : .normal
        isSubmittingTask = true
        Task {
            let ok = await store.createReviewTask(title: trimmed, priority: priority)
            isSubmittingTask = false
            if ok {
                newTaskTitle = ""
                newTaskHighPriority = false
            }
        }
    }

    private func reviewKindLabel(for kind: ReviewQueueKind) -> String {
        switch kind {
        case .review: return "Review"
        case .decision: return "Decision"
        case .blocker: return "Blocker"
        case .task: return "Task"
        }
    }

    private func reviewKindColor(for kind: ReviewQueueKind) -> Color {
        switch kind {
        case .review: return palette.voiceActive
        case .decision: return palette.accent
        case .blocker: return palette.blocked
        case .task: return palette.inkSecondary
        }
    }

    // MARK: - Selection, Auto-Advance & Single-Key Shortcuts

    private func syncSelection() {
        if let id = selectedItemId, queueItems.contains(where: { $0.id == id }) {
            return
        }
        selectedItemId = queueItems.first?.id
    }

    private func advanceAfterAnswering(answeredId: String) {
        let items = queueItems
        if let idx = items.firstIndex(where: { $0.id == answeredId }) {
            let remaining = items.filter { $0.id != answeredId }
            if let nextOpen = remaining.dropFirst(min(idx, remaining.count)).first(where: \.isActionableOpen)
                ?? remaining.first(where: \.isActionableOpen)
                ?? remaining.first
            {
                selectedItemId = nextOpen.id
            } else {
                selectedItemId = nil
            }
        } else {
            selectedItemId = items.first(where: \.isActionableOpen)?.id ?? items.first?.id
        }
    }

    private func stepSelection(delta: Int) {
        let items = queueItems
        guard !items.isEmpty else { return }
        let currentIndex = selectedItem.flatMap { sel in items.firstIndex(where: { $0.id == sel.id }) } ?? 0
        let nextIndex = (currentIndex + delta + items.count) % items.count
        selectedItemId = items[nextIndex].id
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard router.destination == .queue,
                  !router.showQuickJump,
                  !router.showSettings,
                  !router.showBookmarks,
                  !router.showCreateSpace,
                  router.renamingSpace == nil,
                  NSApp.keyWindow?.attachedSheet == nil
            else {
                return event
            }

            // Never hijack typing inside any NSText / NSTextField / NSTextView.
            if let responder = NSApp.keyWindow?.firstResponder, responder is NSText {
                return event
            }

            // Allow Esc to cancel an in-flight A/R hotkey undo window immediately.
            if event.keyCode == 53, pendingHotkeyAction != nil {
                cancelPendingHotkeyAction()
                return nil
            }

            let disallowedMods: NSEvent.ModifierFlags = [.command, .control, .option]
            guard event.modifierFlags.intersection(disallowedMods).isEmpty else {
                return event
            }

            guard let chars = event.charactersIgnoringModifiers?.lowercased(), chars.count == 1 else {
                return event
            }

            switch chars {
            case "j":
                stepSelection(delta: 1)
                return nil
            case "k":
                stepSelection(delta: -1)
                return nil
            case "a":
                switch selectedItem {
                case .decision(let card)
                    where card.status == .open
                        && !(card.local && !store.isLocalLoopbackSession)
                        && !(card.yesDefault?.isEmpty ?? true):
                    scheduleHotkeyAction(.decision(card: card, yes: true, customAnswer: nil))
                    return nil
                case .permission(let perm) where perm.kind == .approval:
                    scheduleHotkeyAction(.permission(prompt: perm, responseText: "allow_once"))
                    return nil
                default:
                    return event
                }
            case "r":
                switch selectedItem {
                case .decision(let card)
                    where card.status == .open
                        && !(card.local && !store.isLocalLoopbackSession):
                    scheduleHotkeyAction(.decision(card: card, yes: false, customAnswer: "No"))
                    return nil
                case .permission(let perm) where perm.kind == .approval:
                    scheduleHotkeyAction(.permission(prompt: perm, responseText: "deny"))
                    return nil
                default:
                    return event
                }
            case "d":
                switch selectedItem {
                case .decision(let card)
                    where card.status == .open
                        && !(card.local && !store.isLocalLoopbackSession):
                    if pendingHotkeyAction?.target.itemId == "dec:\(card.id)" {
                        cancelPendingHotkeyAction()
                    }
                    replyFocusToken &+= 1
                    return nil
                case .permission(let perm):
                    if pendingHotkeyAction?.target.itemId == "perm:\(perm.id)" {
                        cancelPendingHotkeyAction()
                    }
                    replyFocusToken &+= 1
                    return nil
                default:
                    return event
                }
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}

// MARK: - Decision Detail Card

private struct MacDecisionDetailCard: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    let card: DecisionCard
    let replyFocusToken: UInt64
    let onBeforeDirectSubmit: () -> Void
    let onAnswered: () -> Void
    @Environment(\.deskPalette) private var palette

    @State private var customReply: String = ""
    @State private var showCustomInput: Bool = false
    @State private var isSubmitting: Bool = false
    @FocusState private var replyFieldFocused: Bool

    private var matchedSpace: Space? {
        store.snapshot.spaces.first(where: { $0.spaceKey == card.spaceKey })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button {
                    if let space = matchedSpace {
                        router.selectSpace(space, store: store)
                    }
                } label: {
                    Text(card.space)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Jump to Space \(card.space)")

                if let boundary = card.boundary, !boundary.isEmpty {
                    Text(boundary.uppercased())
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                }

                Spacer()

                if card.local {
                    Label("Local", systemImage: "lock.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                }

                if let space = matchedSpace {
                    Button {
                        router.selectSpace(space, store: store)
                        store.selectedTab = .feed
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.right.circle")
                                .font(.system(size: 10.5))
                            Text("Jump to Space")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                }

                if let paneId = card.paneId ?? matchedSpace?.primaryPaneId, !paneId.isEmpty {
                    Button {
                        store.openTerminal(forPaneId: paneId, inSpaceKey: card.spaceKey)
                        router.destination = .space(card.spaceKey)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "terminal")
                                .font(.system(size: 10.5))
                            Text("Terminal")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(palette.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                }

                Text(card.id)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
            }

            Text(card.question)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .textSelection(.enabled)

            if let rec = card.recommendation, !rec.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("Recommended:")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.working)
                    Text(rec)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.inkSecondary)
                        .textSelection(.enabled)
                }
            }

            if let reason = card.reason, !reason.isEmpty {
                Text(reason)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkSecondary)
                    .textSelection(.enabled)
            }

            if let ifYes = card.ifYes, !ifYes.isEmpty {
                Text("If yes: \(ifYes)")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkTertiary)
            }
            if let ifNo = card.ifNo, !ifNo.isEmpty {
                Text("If no: \(ifNo)")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.inkTertiary)
            }

            if card.status == .open {
                if card.local && !store.isLocalLoopbackSession {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 11.5))
                        Text("Sealed on local Mac — answer this private decision directly on the host Mac.")
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.top, 2)
                } else {
                    HStack(spacing: 8) {
                        if let yesDefault = card.yesDefault, !yesDefault.isEmpty {
                            Button {
                                Task { await submit(yes: true, custom: nil) }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "checkmark")
                                    Text("Approve")
                                    Text("A")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 4.5)
                                        .padding(.vertical, 1)
                                        .background(Color.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7.5)
                                .background(palette.working, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(MacScalePressButtonStyle())
                            .disabled(isSubmitting)
                        }

                        Button {
                            withAnimation(.easeOut(duration: 0.14)) {
                                showCustomInput = true
                            }
                            replyFieldFocused = true
                        } label: {
                            HStack(spacing: 5) {
                                Text("Reply")
                                Text("D")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(palette.inkTertiary)
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7.5)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                            )
                        }
                        .buttonStyle(MacScalePressButtonStyle())

                        Button {
                            Task { await submit(yes: false, custom: "No") }
                        } label: {
                            HStack(spacing: 5) {
                                Text("Deny")
                                Text("R")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(palette.blocked.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.blocked)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7.5)
                            .background(palette.blocked.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(MacScalePressButtonStyle())
                        .disabled(isSubmitting)
                    }
                    .padding(.top, 4)

                    if showCustomInput {
                        HStack(spacing: 8) {
                            TextField("Type your decision...", text: $customReply)
                                .textFieldStyle(.plain)
                                .focused($replyFieldFocused)
                                .font(.system(size: 12.5))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7.5)
                                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(replyFieldFocused ? palette.accent.opacity(0.6) : palette.hairline, lineWidth: 1)
                                )
                                .onSubmit {
                                    if !isSubmitting && !customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Task { await submit(yes: false, custom: customReply) }
                                    }
                                }
                            Button("Send") {
                                Task { await submit(yes: false, custom: customReply) }
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7.5)
                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .buttonStyle(MacScalePressButtonStyle())
                            .disabled(isSubmitting || customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            } else if let ans = card.answer {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.working)
                    Text("Answered: \(ans)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                }
            }
        }
        .padding(18)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(card.status == .open ? palette.accent.opacity(0.35) : palette.hairline, lineWidth: 1)
        )
        .onChange(of: replyFocusToken) { _, _ in
            showCustomInput = true
            replyFieldFocused = true
        }
    }

    private func submit(yes: Bool, custom: String?) async {
        guard !isSubmitting else { return }
        onBeforeDirectSubmit()
        isSubmitting = true
        defer { isSubmitting = false }
        let ok = await store.answerDecision(card, yes: yes, customAnswer: custom)
        if ok {
            customReply = ""
            showCustomInput = false
            replyFieldFocused = false
            onAnswered()
        }
    }
}

// MARK: - Review Queue Detail Card

private struct MacReviewQueueDetailCard: View {
    @Bindable var store: DeskStore
    @Bindable var router: DeskMacRouter
    let item: ReviewQueueItem
    let onMutated: () -> Void
    @Environment(\.deskPalette) private var palette
    @State private var isWorking = false
    @State private var confirmDelete = false

    private var isDone: Bool { item.status == .done }
    private var resolvedSpace: Space? { store.resolveReviewQueueSpace(for: item) }
    private var cleanLinkPath: String? {
        guard let raw = item.linkPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var body: some View {
        let kindColor = badgeColor(for: item.kind)

        VStack(alignment: .leading, spacing: 14) {
            // Badges header
            HStack(spacing: 7) {
                Text(kindLabel(for: item.kind))
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(kindColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(kindColor.opacity(0.15), in: Capsule())

                if let source = formattedSource(item.source) {
                    Text(source)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(palette.surfaceElevated, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                }

                if item.priority == .high {
                    Label("High Priority", systemImage: "flag.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                }

                if let spaceLabel = item.spaceLabel ?? resolvedSpace?.label, !spaceLabel.isEmpty {
                    if let space = resolvedSpace {
                        Button {
                            router.selectSpace(space, store: store)
                            store.selectedTab = .feed
                        } label: {
                            Text(spaceLabel)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(palette.surfaceElevated, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.hairlineStrong, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help("Open Space \(space.label)")
                    } else {
                        Text(spaceLabel)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(palette.surfaceMuted, in: Capsule())
                    }
                }

                Spacer()

                if isDone {
                    Label("Done", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.working)
                }

                if item.local {
                    Label("Local", systemImage: "lock.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                }
            }

            // Title & subtitle
            Text(item.title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isDone ? palette.inkSecondary : palette.inkPrimary)
                .strikethrough(isDone, color: palette.inkTertiary)
                .textSelection(.enabled)

            if let subtitle = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.inkSecondary)
                    .textSelection(.enabled)
            }

            if let linkPath = cleanLinkPath {
                HStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.accent)
                    Text(URL(fileURLWithPath: linkPath).lastPathComponent)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                    Text(linkPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
                .help(linkPath)
            }

            // Direct actions
            HStack(spacing: 8) {
                if let linkPath = cleanLinkPath {
                    Button {
                        _ = store.openReviewQueueLink(linkPath)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("Open File Link")
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                }

                if let space = resolvedSpace {
                    Button {
                        router.selectSpace(space, store: store)
                        store.selectedTab = .feed
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.right.circle.fill")
                                .font(.system(size: 11.5))
                            Text("Open Space")
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                        )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                }

                Button {
                    updateStatus(isDone ? .open : .done)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isDone ? "arrow.uturn.backward.circle" : "checkmark")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(isDone ? "Reopen" : "Mark Done")
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isDone ? palette.inkPrimary : .black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(isDone ? palette.surfaceElevated : palette.working, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isDone ? palette.hairlineStrong : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .disabled(isWorking)

                if item.status == .open {
                    Button {
                        updateStatus(.dismissed)
                    } label: {
                        Text("Dismiss")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                    }
                    .buttonStyle(MacScalePressButtonStyle())
                    .disabled(isWorking)
                }

                Spacer()

                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                        Text("Delete")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.blocked)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(palette.blocked.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(MacScalePressButtonStyle())
                .disabled(isWorking)
            }
            .padding(.top, 4)
        }
        .padding(18)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(item.priority == .high && !isDone ? palette.accent.opacity(0.35) : palette.hairline, lineWidth: 1)
        )
        .confirmationDialog(
            "Delete this queue item?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Item", role: .destructive) {
                deleteItem()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(item.title)
        }
    }

    private func updateStatus(_ status: ReviewQueueStatus) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            let ok = await store.setReviewItemStatus(id: item.id, status: status)
            isWorking = false
            if ok {
                onMutated()
            }
        }
    }

    private func deleteItem() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            let ok = await store.deleteReviewItem(id: item.id)
            isWorking = false
            if ok {
                onMutated()
            }
        }
    }

    private func kindLabel(for kind: ReviewQueueKind) -> String {
        switch kind {
        case .review: return "Review"
        case .decision: return "Decision"
        case .blocker: return "Blocker"
        case .task: return "Task"
        }
    }

    private func badgeColor(for kind: ReviewQueueKind) -> Color {
        switch kind {
        case .review: return palette.voiceActive
        case .decision: return palette.accent
        case .blocker: return palette.blocked
        case .task: return palette.inkSecondary
        }
    }

    private func formattedSource(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        switch trimmed.lowercased() {
        case "manual": return "Manual"
        case "auto_artifact": return "Artifact"
        case "auto_linear": return "Linear"
        case "auto_blocker": return "Alert"
        default: return trimmed.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
