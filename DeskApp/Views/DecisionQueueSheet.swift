import DeskCore
import SwiftUI

/// Unified mobile Queue inbox embedded directly inside the left slide-out navigation shelf.
/// Grouped in strict priority order:
/// 1. Needs Approval / Decisions (active permissions + open decision cards)
/// 2. Review Queue (deduplicated open review items + inline quick-add task input)
/// 3. History (collapsed by default: resolved decisions + completed review items)
struct DecisionQueueContentView: View {
    @Bindable var store: DeskStore
    let onSelectSpace: (Space) -> Void
    var onDismissShelf: () -> Void = {}

    @Environment(\.deskPalette) private var palette
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility

    @State private var hiddenContent = HiddenContentCache<ShelfAgendaContent>()
    @State private var showHistory = false
    @State private var newTaskTitle = ""
    @State private var newTaskHighPriority = false
    @State private var isSubmittingTask = false
    @FocusState private var quickAddFocused: Bool

    var body: some View {
        let _ = DeskBodyRunCounter.tick("DecisionQueueContentView")
        // The closed shelf stays mounted: it keeps this content and stops following the store.
        let content = hiddenContent.content(isShown: surfaceVisibility.isOnScreen, store: store) {
            ShelfAgendaContent(store: store)
        }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if content.isClear {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(palette.working)
                        Text("Queue is clear")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("No approvals, decisions, or review items waiting.")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.inkSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .padding(.horizontal, 12)
                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
                }

                // MARK: Group 1 — Needs Approval / Decisions
                if !content.permissions.isEmpty || !content.openDecisions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        groupHeader(
                            title: "NEEDS APPROVAL / DECISIONS",
                            count: content.needsApprovalCount,
                            tint: content.permissions.isEmpty ? palette.accent : palette.blocked
                        )

                        ForEach(content.permissions) { perm in
                            PermissionAlertCard(
                                prompt: perm,
                                showSpaceBadge: true,
                                compact: true,
                                showAgentOptionButtons: content.showAgentOptionButtons,
                                onSelectSpace: {
                                    if let space = store.snapshot.spaces.first(where: { $0.spaceKey == perm.spaceKey }) {
                                        onSelectSpace(space)
                                    }
                                },
                                onRespond: { reply in
                                    let ok = await store.respondToPermission(perm, responseText: reply)
                                    if ok { DeskHaptics.success() } else { DeskHaptics.warning() }
                                    return ok
                                },
                                onSelectOption: { option in
                                    let ok = await store.respondToPermissionOption(perm, option: option)
                                    if ok { DeskHaptics.success() } else { DeskHaptics.warning() }
                                    return ok
                                },
                                onOpenTerminal: {
                                    DeskHaptics.light()
                                    store.openTerminal(forPaneId: perm.paneId, inSpaceKey: perm.spaceKey)
                                    onDismissShelf()
                                }
                            )
                        }

                        ForEach(content.openDecisions) { card in
                            DecisionCardRow(
                                store: store,
                                card: card,
                                onSelectSpace: {
                                    if let space = store.snapshot.spaces.first(where: { $0.spaceKey == card.spaceKey }) {
                                        onSelectSpace(space)
                                    }
                                }
                            )
                        }
                    }
                }

                // MARK: Group 2 — Review Queue
                VStack(alignment: .leading, spacing: 8) {
                    groupHeader(
                        title: "REVIEW QUEUE",
                        count: content.openReviewItems.count,
                        tint: content.openReviewItems.contains(where: { $0.priority == .high }) ? palette.accent : palette.inkSecondary
                    )

                    quickAddRow

                    if content.openReviewItems.isEmpty {
                        if !content.isClear {
                            Text("No review items or tasks queued.")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.inkTertiary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                        }
                    } else {
                        ForEach(content.openReviewItems) { item in
                            UnifiedReviewQueueRow(
                                store: store,
                                item: item,
                                resolvedSpace: content.space(for: item),
                                onSelectSpace: onSelectSpace,
                                onDismissShelf: onDismissShelf
                            )
                        }
                    }
                }

                // MARK: Group 3 — History (collapsed by default)
                if content.historyCount > 0 {
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            DeskHaptics.light()
                            withAnimation(.easeOut(duration: 0.16)) {
                                showHistory.toggle()
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(palette.inkTertiary)
                                    .rotationEffect(.degrees(showHistory ? 90 : 0))
                                    .frame(width: 12)

                                Text("HISTORY")
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(0.9)
                                    .foregroundStyle(palette.inkTertiary)

                                Text("\(content.historyCount)")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced).monospacedDigit())
                                    .foregroundStyle(palette.inkSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(palette.surfaceElevated, in: Capsule())

                                Spacer()
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(showHistory ? "Collapse History (\(content.historyCount))" : "Expand History (\(content.historyCount))")

                        if showHistory {
                            ForEach(content.resolvedDecisions) { card in
                                DecisionCardRow(
                                    store: store,
                                    card: card,
                                    onSelectSpace: {
                                        if let space = store.snapshot.spaces.first(where: { $0.spaceKey == card.spaceKey }) {
                                            onSelectSpace(space)
                                        }
                                    }
                                )
                            }

                            ForEach(content.completedReviewItems) { item in
                                UnifiedReviewQueueRow(
                                    store: store,
                                    item: item,
                                    resolvedSpace: content.space(for: item),
                                    onSelectSpace: onSelectSpace,
                                    onDismissShelf: onDismissShelf
                                )
                            }
                        }
                    }
                }
            }
            .padding(12)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            await store.refreshNow()
        }
    }

    // MARK: - Subviews

    private func groupHeader(title: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.9)
                .foregroundStyle(palette.inkTertiary)

            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(tint.opacity(0.14), in: Capsule())
            }

            Spacer()
        }
        .padding(.horizontal, 2)
    }

    private var quickAddRow: some View {
        let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 6) {
            Button {
                DeskHaptics.light()
                newTaskHighPriority.toggle()
            } label: {
                Image(systemName: newTaskHighPriority ? "flag.fill" : "flag")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(newTaskHighPriority ? palette.accent : palette.inkTertiary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(newTaskHighPriority ? "High priority task" : "Normal priority task")

            TextField("Add task to queue...", text: $newTaskTitle)
                .font(.system(size: 13))
                .foregroundStyle(palette.inkPrimary)
                .submitLabel(.done)
                .focused($quickAddFocused)
                .disabled(isSubmittingTask)
                .onSubmit {
                    submitQuickTask()
                }

            if !trimmed.isEmpty || isSubmittingTask {
                Button {
                    submitQuickTask()
                } label: {
                    if isSubmittingTask {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("Add")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(palette.accent, in: Capsule())
                    }
                }
                .buttonStyle(ScalePressButtonStyle())
                .disabled(isSubmittingTask || trimmed.isEmpty)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(quickAddFocused ? palette.accent.opacity(0.5) : palette.hairline, lineWidth: 1)
        )
    }

    private func submitQuickTask() {
        let trimmed = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSubmittingTask else { return }
        let priority: ReviewQueuePriority = newTaskHighPriority ? .high : .normal
        isSubmittingTask = true
        Task {
            let ok = await store.createReviewTask(title: trimmed, priority: priority)
            isSubmittingTask = false
            if ok {
                DeskHaptics.success()
                newTaskTitle = ""
                newTaskHighPriority = false
            } else {
                DeskHaptics.warning()
            }
        }
    }
}

// MARK: - Group 1: Owner Decision Card

private struct DecisionCardRow: View {
    @Bindable var store: DeskStore
    let card: DecisionCard
    let onSelectSpace: () -> Void
    @Environment(\.deskPalette) private var palette

    @State private var customReply = ""
    @State private var showCustomInput = false
    @State private var isSubmitting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Button(action: onSelectSpace) {
                    HStack(spacing: 3.5) {
                        Text(card.space)
                            .font(.system(size: 10.5, weight: .bold))
                            .lineLimit(1)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(palette.accent, in: Capsule())
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Jump to \(card.space)")

                if let boundary = card.boundary, !boundary.isEmpty {
                    Text(boundary.uppercased())
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if card.local {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                }

                Text(card.id)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
            }

            IOSTableAwareText(text: card.question, isLocal: store.isPrivate(card)) {
                Text(card.question)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(card.status == .open ? palette.inkPrimary : palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let rec = card.recommendation, !rec.isEmpty, card.status == .open {
                HStack(alignment: .top, spacing: 5) {
                    Text("Rec:")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.working)
                    IOSTableAwareText(text: rec, isLocal: store.isPrivate(card)) {
                        Text(rec)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.inkSecondary)
                    }
                }
            }

            if let reason = card.reason, !reason.isEmpty, card.status == .open {
                IOSTableAwareText(text: reason, isLocal: store.isPrivate(card)) {
                    Text(reason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                }
            }

            if card.status == .open {
                if let ifYes = card.ifYes, !ifYes.isEmpty {
                    Text("If yes: \(ifYes)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkTertiary)
                }
                if let ifNo = card.ifNo, !ifNo.isEmpty {
                    Text("If no: \(ifNo)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkTertiary)
                }

                if card.local {
                    Text("Local decision. Answer on your Mac.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                } else {
                    HStack(spacing: 6) {
                        if let yesDefault = card.yesDefault?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !yesDefault.isEmpty
                        {
                            Button {
                                Task { await submit(yes: true, custom: nil) }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark")
                                    Text("Approve")
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(palette.working, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(ScalePressButtonStyle())
                            .disabled(isSubmitting)
                        }

                        Button {
                            DeskHaptics.light()
                            withAnimation(.easeOut(duration: 0.15)) {
                                showCustomInput.toggle()
                            }
                        } label: {
                            Text("Reply")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(showCustomInput ? palette.accent.opacity(0.6) : palette.hairlineStrong, lineWidth: 1)
                                )
                        }
                        .buttonStyle(ScalePressButtonStyle())

                        Button {
                            Task { await submit(yes: false, custom: "No") }
                        } label: {
                            Text("No")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.blocked)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(palette.blocked.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .disabled(isSubmitting)

                        Spacer(minLength: 0)
                    }

                    if showCustomInput {
                        HStack(spacing: 6) {
                            TextField("Type your decision...", text: $customReply)
                                .font(.system(size: 12.5))
                                .foregroundStyle(palette.inkPrimary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 7)
                                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(palette.hairline, lineWidth: 1)
                                )
                                .onSubmit {
                                    guard !customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                                    Task { await submit(yes: false, custom: customReply) }
                                }

                            Button("Send") {
                                Task { await submit(yes: false, custom: customReply) }
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(palette.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .buttonStyle(ScalePressButtonStyle())
                            .disabled(isSubmitting || customReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            } else if let ans = card.answer, !ans.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.working)
                    Text("Answered: \(ans)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                }
            } else {
                Text(card.status.rawValue.capitalized)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .padding(12)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(card.status == .open ? palette.accent.opacity(0.35) : palette.hairline, lineWidth: 1)
        )
    }

    private func submit(yes: Bool, custom: String?) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let ok = await store.answerDecision(card, yes: yes, customAnswer: custom)
        if ok {
            DeskHaptics.success()
            customReply = ""
            showCustomInput = false
        } else {
            DeskHaptics.warning()
        }
    }
}

// MARK: - Group 2 & 3: Review Queue Row

private struct UnifiedReviewQueueRow: View {
    @Bindable var store: DeskStore
    let item: ReviewQueueItem
    let resolvedSpace: Space?
    let onSelectSpace: (Space) -> Void
    let onDismissShelf: () -> Void
    @Environment(\.deskPalette) private var palette
    @State private var confirmDelete = false

    private var isCompleted: Bool { item.status != .open }

    private var trimmedLinkPath: String? {
        let raw = item.linkPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    private var trimmedSubtitle: String? {
        let raw = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    private var formattedSourceLabel: String? {
        guard let raw = item.source?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw.lowercased() {
        case "manual": return "Manual"
        case "auto_artifact": return "Artifact"
        case "auto_linear": return "Linear"
        case "auto_blocker": return "Blocker"
        case "auto_decision": return "Decision"
        default:
            return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    var body: some View {
        let spaceLabel = item.spaceLabel ?? resolvedSpace?.label

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 7) {
                if item.priority == .high && !isCompleted {
                    Circle()
                        .fill(palette.accent)
                        .frame(width: 6, height: 6)
                        .padding(.top, 5)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 13, weight: isCompleted ? .regular : .semibold))
                        .foregroundStyle(isCompleted ? palette.inkTertiary : palette.inkPrimary)
                        .strikethrough(isCompleted, color: palette.inkTertiary)
                        .lineLimit(2)

                    if let subtitle = trimmedSubtitle {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 4)
            }

            // Metadata chips: kind, source, Space
            HStack(spacing: 5) {
                Text(badgeLabel(for: item.kind))
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(badgeColor(for: item.kind))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(badgeColor(for: item.kind).opacity(0.14), in: Capsule())

                if let src = formattedSourceLabel {
                    Text(src)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(palette.surfaceElevated, in: Capsule())
                }

                if let spaceLabel, !spaceLabel.isEmpty {
                    Text(spaceLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.surfaceMuted, in: Capsule())
                        .lineLimit(1)
                }

                if item.status == .dismissed {
                    Text("Dismissed")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(palette.inkTertiary)
                }

                Spacer(minLength: 0)
            }

            // Direct 1-tap action strip
            HStack(spacing: 6) {
                if let resolvedSpace {
                    Button {
                        onSelectSpace(resolvedSpace)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "arrow.right.circle")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Space")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel("Open \(resolvedSpace.label)")
                }

                if let linkPath = trimmedLinkPath {
                    Button {
                        DeskHaptics.light()
                        onDismissShelf()
                        _ = store.openReviewQueueLink(linkPath)
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Link")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.accent.opacity(0.32), lineWidth: 1)
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel("Open linked document for \(item.title)")
                }

                Spacer(minLength: 4)

                Button {
                    DeskHaptics.light()
                    let nextStatus: ReviewQueueStatus = isCompleted ? .open : .done
                    Task { _ = await store.setReviewItemStatus(id: item.id, status: nextStatus) }
                } label: {
                    Image(systemName: isCompleted ? "arrow.uturn.backward" : "checkmark")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(isCompleted ? palette.inkSecondary : palette.working)
                        .frame(width: 34, height: 32)
                        .background(
                            isCompleted ? palette.surfaceElevated : palette.working.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isCompleted ? palette.hairline : palette.working.opacity(0.35), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel(isCompleted ? "Reopen \(item.title)" : "Mark \(item.title) done")

                if !isCompleted {
                    Button {
                        DeskHaptics.light()
                        Task { _ = await store.setReviewItemStatus(id: item.id, status: .dismissed) }
                    } label: {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.inkSecondary)
                            .frame(width: 34, height: 32)
                            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.hairline, lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel("Dismiss \(item.title)")
                }

                Button(role: .destructive) {
                    DeskHaptics.light()
                    confirmDelete = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.blocked)
                        .frame(width: 34, height: 32)
                        .background(palette.blocked.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel("Delete \(item.title)")
            }
        }
        .padding(10)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    item.priority == .high && !isCompleted ? palette.accent.opacity(0.35) : palette.hairline,
                    lineWidth: 1
                )
        )
        .confirmationDialog(
            "Delete this queue item?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Item", role: .destructive) {
                Task { _ = await store.deleteReviewItem(id: item.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(item.title)
        }
        .contextMenu {
            if let resolvedSpace {
                Button {
                    onSelectSpace(resolvedSpace)
                } label: {
                    Label("Open Space", systemImage: "arrow.right.circle")
                }
            }
            if let linkPath = trimmedLinkPath {
                Button {
                    onDismissShelf()
                    _ = store.openReviewQueueLink(linkPath)
                } label: {
                    Label("Open Link", systemImage: "doc.text.magnifyingglass")
                }
            }
            Button {
                let nextStatus: ReviewQueueStatus = isCompleted ? .open : .done
                Task { _ = await store.setReviewItemStatus(id: item.id, status: nextStatus) }
            } label: {
                Label(isCompleted ? "Reopen" : "Mark Done", systemImage: isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle")
            }
            if !isCompleted {
                Button {
                    Task { _ = await store.setReviewItemStatus(id: item.id, status: .dismissed) }
                } label: {
                    Label("Dismiss", systemImage: "eye.slash")
                }
            }
            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func badgeLabel(for kind: ReviewQueueKind) -> String {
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
}
