import AppKit
import DeskCore
import SwiftUI

// MARK: - Desk 1.5.1 Right-Hand Agenda Rail
//
// Observation scope (JND-114). The rail is expanded by default and stays mounted beside the live
// Space Feed (and behind Roadmap), so its body must not re-run on streamed feed updates:
// - Needs You and Today's Agenda read `store.chrome.agenda`, a stored slice assigned only when
//   permissions, open decisions, review items or the privacy lock change.
// - Live Work (`MacRailLiveWorkSection`) reads `store.chrome.liveWork` in its own observation
//   scope, assigned only when active/completed Space work summaries or privacy state change.
// - Approvals (`MacApprovalsStack`) reads `store.chrome.approvals` in its own observation scope.
// - Telemetry and the Live Voice marker live in child views with their own observation.
//
// Allow / Approve / Deny go through `DeskUndoableActionQueue`: a ~2.8 s window with an inline Undo
// toast (Undo button or Esc), carried over from the retired Queue view's A/R hotkeys.

/// A Needs You or Today's Agenda row. File scope and Sendable payloads only, so it carries no actor
/// isolation into `Identifiable`.
private enum MacAgendaRailRow: Identifiable {
    case permission(PermissionPrompt)
    case decision(DecisionCard)
    case review(ReviewQueueItem)

    var id: String {
        switch self {
        case .permission(let value): return "permission:\(value.id)"
        case .decision(let value): return "decision:\(value.id)"
        case .review(let value): return "review:\(value.id)"
        }
    }

    var searchableText: String {
        switch self {
        case .permission(let value): return "\(value.spaceLabel) \(value.promptText)"
        case .decision(let value): return "\(value.space) \(value.question) \(value.text)"
        case .review(let value): return "\(value.title) \(value.subtitle ?? "") \(value.spaceLabel ?? "")"
        }
    }
}

struct MacAgendaRail: View {
    let store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette

    @State private var isLiveWorkExpanded = true
    @State private var isAgendaExpanded = true
    @State private var inFlightActionIDs: Set<String> = []
    @State private var responseDrafts: [String: String] = [:]
    @State private var newTaskTitle = ""
    @State private var undoQueue = DeskUndoableActionQueue()
    @State private var selectedRow: MacAgendaRailRow?
    @State private var isCalendarOpen = false
    /// Opens once the calendar is gone, as a view shows one sheet at a time.
    @State private var rowAfterCalendar: MacAgendaRailRow?

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacAgendaRail")
        let agenda = store.chrome.agenda
        let needs: [MacAgendaRailRow] = Self.needsRows(agenda)
        let todays: [MacAgendaRailRow] = agenda.agendaReviewItems.map { MacAgendaRailRow.review($0) }

        VStack(spacing: 0) {
            railHeader
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    newTaskField

                    railSection(
                        title: "NEEDS YOU",
                        countText: "\(agenda.needsYouCount)",
                        color: palette.blocked,
                        expanded: $router.isAgendaNeedsYouExpanded
                    ) {
                        ForEach(needs) { row in
                            agendaRow(row)
                        }
                    }

                    MacApprovalsStack(store: store)

                    MacRailLiveWorkSection(
                        store: store,
                        expanded: $isLiveWorkExpanded,
                        onOpenSpace: openSpace
                    )

                    railSection(
                        title: "TODAY'S AGENDA",
                        countText: "\(agenda.agendaReviewItems.count)",
                        color: palette.accent,
                        expanded: $isAgendaExpanded
                    ) {
                        ForEach(todays) { row in
                            agendaRow(row)
                        }
                    }
                }
                .padding(10)
            }

            if let pending = undoQueue.pending {
                MacAgendaUndoToast(
                    pending: pending,
                    router: router,
                    onUndo: cancelPendingAction,
                    onSendNow: { undoQueue.commitNow() }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(palette.surface)
        .onDisappear {
            undoQueue.commitNow()
        }
        .onChange(of: router.isAgendaRailExpanded) { _, expanded in
            // Collapsing the rail sends the pending answer. Opening a file does not: an Allow or Deny keeps
            // its whole undo window (Esc) although the preview hides the rail.
            if !expanded, !router.sidebars.isHiddenForPreview(.agenda) { undoQueue.commitNow() }
        }
        .accessibilityIdentifier("desk.telemetry-agenda-rail")
        .sheet(isPresented: $isCalendarOpen) {
            selectedRow = rowAfterCalendar
            rowAfterCalendar = nil
        } content: {
            SpaceCalendarView(
                store: store,
                onOpenSpace: { key in
                    isCalendarOpen = false
                    openSpace(key)
                },
                onOpenAgendaItem: { item in
                    rowAfterCalendar = .review(item)
                    isCalendarOpen = false
                },
                onClose: { isCalendarOpen = false }
            )
            .frame(width: 940, height: 640)
            .environment(\.deskPalette, palette)
            .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .sheet(item: $selectedRow) { row in
            MacAgendaDetailSheet(
                store: store,
                router: router,
                row: row,
                initialReply: responseDrafts[row.id] ?? "",
                isReplyBusy: inFlightActionIDs.contains(row.id),
                onDismiss: { selectedRow = nil },
                onAllow: {
                    if case .permission(let prompt) = row {
                        scheduleDecisive(id: "permission:\(prompt.id)", label: "Allow · \(prompt.spaceLabel)", failure: "Could not allow that request.") {
                            await store.respondToPermission(prompt, responseText: "allow_once")
                        }
                    }
                },
                onDeny: {
                    switch row {
                    case .permission(let prompt):
                        scheduleDecisive(id: "permission:\(prompt.id)", label: "Deny · \(prompt.spaceLabel)", failure: "Could not deny that request.") {
                            await store.respondToPermission(prompt, responseText: "deny")
                        }
                    case .decision(let card):
                        scheduleDecisive(id: "decision:\(card.id)", label: "Deny · \(card.space)", failure: "Could not send that answer.") {
                            await store.answerDecision(card, yes: false, customAnswer: "No")
                        }
                    case .review(let item):
                        runAction(id: "review:\(item.id):dismiss", failure: "Could not dismiss that task.") {
                            await store.setReviewItemStatus(id: item.id, status: .dismissed)
                        }
                    }
                },
                onApprove: {
                    if case .decision(let card) = row {
                        scheduleDecisive(id: "decision:\(card.id)", label: "Approve · \(card.space)", failure: "Could not send that answer.") {
                            await store.answerDecision(card, yes: true)
                        }
                    }
                },
                onReply: { text in
                    if case .permission(let prompt) = row {
                        // Kept as the row's draft until it is delivered, so a failure loses nothing.
                        responseDrafts[row.id] = text
                        runAction(id: row.id, failure: "Could not send that reply.") {
                            await store.respondToPermission(prompt, responseText: text)
                        } onSuccess: {
                            responseDrafts.removeValue(forKey: row.id)
                        }
                    }
                },
                onComplete: {
                    if case .review(let item) = row {
                        runAction(id: "review:\(item.id):done", failure: "Could not check off that task.") {
                            await store.setReviewItemStatus(id: item.id, status: .done)
                        }
                    }
                }
            )
                .environment(\.deskPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    // MARK: Header and new task

    private var railHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "checklist")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.accent)
            Text("Agenda")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Spacer()
            MacRailVoiceBadge(store: store)
            if store.hasSpaceInbox {
                Button { isCalendarOpen = true } label: {
                    Image(systemName: "calendar")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open the calendar of settled Spaces")
                .accessibilityLabel("Calendar")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.hairline).frame(height: 1) }
    }

    private var newTaskField: some View {
        HStack(spacing: 6) {
            TextField("Add to today's agenda", text: $newTaskTitle)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(palette.inkPrimary)
                .onSubmit(createTask)
            Button(action: createTask) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || inFlightActionIDs.contains("create-task"))
            .help("Add a manual task to today's agenda")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
    }

    private func createTask() {
        let title = newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        // The typed title stays until the server accepts the task, so a failure loses nothing.
        runAction(id: "create-task", failure: "Could not add that task.") {
            await store.createReviewTask(title: title)
        } onSuccess: {
            if newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines) == title {
                newTaskTitle = ""
            }
        }
    }

    // MARK: Sections and rows

    private func railSection<Content: View>(
        title: String,
        countText: String,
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
                    Text(countText)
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
    private func agendaRow(_ row: MacAgendaRailRow) -> some View {
        switch row {
        case .permission(let prompt):
            permissionRow(prompt)
        case .decision(let card):
            decisionRow(card)
        case .review(let item):
            reviewRow(item)
        }
    }

    private func permissionRow(_ prompt: PermissionPrompt) -> some View {
        let actionID = "permission:\(prompt.id)"
        let isBusy = inFlightActionIDs.contains(actionID)
        let isPending = undoQueue.isPending(targetID: actionID)
        return HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.blocked)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                Text(MarkdownFeedSegment.previewText(of: prompt.promptText))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(3)
                Text("\(prompt.spaceLabel) · \(prompt.agent.rawValue.uppercased())")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
                if isPending {
                    pendingRowNote
                } else if prompt.offersAllowDeny {
                    HStack(spacing: 8) {
                        railActionButton("Allow", tint: palette.working, prominent: true) {
                            scheduleDecisive(id: actionID, label: "Allow · \(prompt.spaceLabel)", failure: "Could not allow that request.") {
                                await store.respondToPermission(prompt, responseText: "allow_once")
                            }
                        }
                        .disabled(isBusy)
                        railActionButton("Deny", tint: palette.blocked) {
                            scheduleDecisive(id: actionID, label: "Deny · \(prompt.spaceLabel)", failure: "Could not deny that request.") {
                                await store.respondToPermission(prompt, responseText: "deny")
                            }
                        }
                        .disabled(isBusy)
                        Spacer(minLength: 4)
                        railActionButton("Open", tint: palette.inkSecondary) { openSpace(prompt.spaceKey) }
                    }
                } else {
                    replyField(
                        actionID: actionID,
                        placeholder: "Reply",
                        isEnabled: !isBusy,
                        failure: "Could not send that reply."
                    ) { response in
                        await store.respondToPermission(prompt, responseText: response)
                    }
                    HStack {
                        Spacer(minLength: 4)
                        railActionButton("Open", tint: palette.inkSecondary) { openSpace(prompt.spaceKey) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .help(prompt.promptText)
        .contentShape(Rectangle())
        .onTapGesture { selectedRow = .permission(prompt) }
    }

    private func decisionRow(_ card: DecisionCard) -> some View {
        let actionID = "decision:\(card.id)"
        let isBusy = inFlightActionIDs.contains(actionID)
        let isPending = undoQueue.isPending(targetID: actionID)
        let canAnswer = card.status == .open && !(card.local && !store.isLocalLoopbackSession)
        let canApprove = canAnswer && !(card.yesDefault?.isEmpty ?? true)
        return HStack(alignment: .top, spacing: 7) {
            Image(systemName: "questionmark.circle.fill")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(palette.accent)
                .padding(.top, 1.5)
            VStack(alignment: .leading, spacing: 5) {
                Text(MarkdownFeedSegment.previewText(of: card.question))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(3)
                if !card.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, card.text != card.question {
                    Text(MarkdownFeedSegment.previewText(of: card.text))
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(3)
                }
                Text(card.space)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
                if isPending {
                    pendingRowNote
                } else {
                    HStack(spacing: 8) {
                        railActionButton("Approve: \(card.yesDefault ?? "Yes")", tint: palette.accent, prominent: true) {
                            scheduleDecisive(id: actionID, label: "Approve · \(card.space)", failure: "Could not send that answer.") {
                                await store.answerDecision(card, yes: true)
                            }
                        }
                        .disabled(!canApprove || isBusy)
                        railActionButton("Deny", tint: palette.blocked) {
                            scheduleDecisive(id: actionID, label: "Deny · \(card.space)", failure: "Could not send that answer.") {
                                await store.answerDecision(card, yes: false, customAnswer: "No")
                            }
                        }
                        .disabled(!canAnswer || isBusy)
                        Spacer(minLength: 4)
                        railActionButton("Open", tint: palette.inkSecondary) { openSpace(card.spaceKey) }
                    }
                    replyField(
                        actionID: actionID,
                        placeholder: "Written answer",
                        isEnabled: canAnswer && !isBusy,
                        failure: "Could not send that answer."
                    ) { answer in
                        await store.answerDecision(card, yes: false, customAnswer: answer)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .help(card.text.isEmpty ? card.question : "\(card.question)\n\n\(card.text)")
        .contentShape(Rectangle())
        .onTapGesture { selectedRow = .decision(card) }
    }

    private func reviewRow(_ item: ReviewQueueItem) -> some View {
        let actionID = "review:\(item.id)"
        return HStack(alignment: .top, spacing: 7) {
            Button {
                runAction(id: actionID, failure: "Could not check off that task.") {
                    await store.setReviewItemStatus(id: item.id, status: .done)
                }
            } label: {
                Image(systemName: "circle")
                    .font(.system(size: 12))
                    .foregroundStyle(item.priority == .high ? palette.blocked : palette.accent)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(inFlightActionIDs.contains(actionID))
            .help("Mark done")

            Button {
                if let spaceKey = item.spaceId { openSpace(spaceKey) }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(2)
                    Text(item.subtitle ?? item.spaceLabel ?? "Daily task")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .contentShape(Rectangle())
        .onTapGesture { selectedRow = .review(item) }
    }

    private var pendingRowNote: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Sending shortly")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.inkSecondary)
            Spacer(minLength: 4)
            railActionButton("Undo", tint: palette.accent, prominent: true) {
                cancelPendingAction()
            }
        }
    }

    private func replyField(
        actionID: String,
        placeholder: String,
        isEnabled: Bool,
        failure: String,
        send: @escaping @MainActor (String) async -> Bool
    ) -> some View {
        let draft = responseDrafts[actionID]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return HStack(spacing: 6) {
            TextField(placeholder, text: responseBinding(for: actionID))
                .textFieldStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(palette.inkPrimary)
                .padding(.horizontal, 6)
                .frame(minHeight: 24)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .disabled(!isEnabled)
            railActionButton("Send", tint: palette.accent) {
                let text = responseDrafts[actionID]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard isEnabled, !text.isEmpty else { return }
                runAction(id: actionID, failure: failure) {
                    await send(text)
                } onSuccess: {
                    // The reply is delivered: drop its draft so the map does not grow per prompt.
                    responseDrafts.removeValue(forKey: actionID)
                }
            }
            .disabled(!isEnabled || draft.isEmpty)
        }
    }

    private func railActionButton(
        _ title: String,
        tint: Color,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .buttonStyle(MacRailActionButtonStyle(tint: tint, prominent: prominent))
        .help(title)
    }

    // MARK: Actions

    private static func needsRows(_ agenda: DeskAgendaQueue) -> [MacAgendaRailRow] {
        var rows: [MacAgendaRailRow] = []
        rows.reserveCapacity(agenda.needsYouCount)
        for prompt in agenda.permissions { rows.append(.permission(prompt)) }
        for card in agenda.decisions { rows.append(.decision(card)) }
        for item in agenda.urgentReviewItems { rows.append(.review(item)) }
        return rows
    }

    private static func matches(_ text: String, _ query: String) -> Bool {
        query.isEmpty || text.lowercased().contains(query)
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

    /// Holds an irreversible answer (Allow / Approve / Deny) for the undo window, then sends it.
    private func scheduleDecisive(
        id: String,
        label: String,
        failure: String,
        operation: @escaping @MainActor () async -> Bool
    ) {
        guard !inFlightActionIDs.contains(id), !undoQueue.isPending(targetID: id) else { return }
        // Claim the row before the 2.8 second undo window starts. A second click therefore cannot
        // queue a competing answer while the first answer is waiting to be released.
        inFlightActionIDs.insert(id)
        undoQueue.schedule(targetID: id, label: label) {
            await performScheduled(id: id, failure: failure, operation: operation)
        }
    }

    private func runAction(
        id: String,
        failure: String,
        operation: @escaping @MainActor () async -> Bool,
        onSuccess: (@MainActor () -> Void)? = nil
    ) {
        guard !inFlightActionIDs.contains(id) else { return }
        Task { @MainActor in
            await perform(id: id, failure: failure, operation: operation, onSuccess: onSuccess)
        }
    }

    private func perform(
        id: String,
        failure: String,
        operation: @escaping @MainActor () async -> Bool,
        onSuccess: (@MainActor () -> Void)?
    ) async {
        guard !inFlightActionIDs.contains(id) else { return }
        inFlightActionIDs.insert(id)
        let succeeded = await store.reportingFailure(fallback: failure, operation)
        inFlightActionIDs.remove(id)
        if succeeded { onSuccess?() }
    }

    private func performScheduled(
        id: String,
        failure: String,
        operation: @escaping @MainActor () async -> Bool
    ) async {
        await store.reportingFailure(fallback: failure, operation)
        inFlightActionIDs.remove(id)
    }

    private func cancelPendingAction() {
        if let targetID = undoQueue.pending?.targetID {
            inFlightActionIDs.remove(targetID)
        }
        _ = undoQueue.cancel()
    }
}

// MARK: - Rail pieces with their own observation scope

/// Reads `store.chrome.liveWork` in its own observation scope so active/completed Space updates
/// never re-run the Needs You or Today's Agenda rows.
private struct MacRailLiveWorkSection: View {
    let store: DeskStore
    @Binding var expanded: Bool
    let onOpenSpace: (String) -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let liveWork = store.chrome.liveWork
        let badgeColor = liveWork.activeCount > 0 ? palette.working : palette.inkTertiary
        let countText = liveWork.activeCount > 0 ? "\(liveWork.activeCount) live" : "0"

        VStack(spacing: 0) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(palette.inkTertiary)
                    Circle().fill(badgeColor).frame(width: 6, height: 6)
                    Text("LIVE WORK")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.inkSecondary)
                    Text(countText)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced).monospacedDigit())
                        .foregroundStyle(badgeColor)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                if liveWork.isEmpty {
                    Text("No active work right now")
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.inkTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(liveWork.inMotion) { item in
                            inMotionRow(item)
                        }

                        if !liveWork.finishedToday.isEmpty {
                            if !liveWork.inMotion.isEmpty {
                                Rectangle()
                                    .fill(palette.hairline)
                                    .frame(height: 1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                            }
                            Text("COMPLETED TODAY")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.inkTertiary)
                                .padding(.horizontal, 8)
                                .padding(.top, liveWork.inMotion.isEmpty ? 2 : 4)
                                .padding(.bottom, 2)

                            ForEach(liveWork.finishedToday) { item in
                                finishedRow(item)
                            }
                        }
                    }
                }
            }
        }
        .background(palette.surfaceElevated.opacity(0.42), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
        .accessibilityIdentifier("desk.agenda-live-work-section")
    }

    private func inMotionRow(_ item: LiveWorkItem) -> some View {
        Button {
            onOpenSpace(item.spaceKey)
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Circle()
                    .fill(dotColor(for: item.state))
                    .frame(width: 7, height: 7)
                    .padding(.top, 4)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(item.label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let tag = rowTag(for: item) {
                            Text(tag.text)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(tag.tint)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(tag.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    Text(item.activitySummary)
                        .font(.system(size: 10.5))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(item.label): \(item.activitySummary)")
    }

    private func finishedRow(_ item: LiveWorkItem) -> some View {
        Button {
            onOpenSpace(item.spaceKey)
        } label: {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.working)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(item.label)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let finishedAt = item.finishedAt {
                            TimelineView(.periodic(from: .now, by: 60)) { context in
                                Text(DeskLiveWorkSummary.compactRelativeTime(since: finishedAt, now: context.date))
                                    .font(.system(size: 9.5, design: .monospaced).monospacedDigit())
                                    .foregroundStyle(palette.inkTertiary)
                            }
                        }
                    }
                    Text(item.activitySummary)
                        .font(.system(size: 10))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(item.label): \(item.activitySummary)")
    }

    private func dotColor(for state: LiveWorkState) -> Color {
        switch state {
        case .blocked: return palette.blocked
        case .working: return palette.working
        case .offloading: return palette.accent
        case .finishedToday: return palette.working
        }
    }

    private func rowTag(for item: LiveWorkItem) -> (text: String, tint: Color)? {
        if let offload = item.activeOffload, !offload.isEmpty {
            return (offload, palette.accent)
        }
        if let branch = item.gitBranch, !branch.isEmpty {
            return (branch, palette.inkTertiary)
        }
        return nil
    }
}

/// Reads the Live Voice state so the rail body does not.
private struct MacRailVoiceBadge: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        if store.voice.isOpen {
            Text("ATHENA LIVE")
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.voiceActive)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(palette.voiceActive.opacity(0.14), in: Capsule())
        }
    }
}

/// The undo toast for a pending Allow / Approve / Deny. Esc cancels while it shows (unless a sheet,
/// Quick Jump or Roadmap is in front); typing elsewhere is never intercepted except for Esc.
private struct MacAgendaUndoToast: View {
    let pending: DeskPendingAction
    let router: DeskMacRouter
    let onUndo: () -> Void
    let onSendNow: () -> Void
    @Environment(\.deskPalette) private var palette
    @State private var keyMonitor: Any?

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(pending.label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Button(action: onSendNow) {
                Text("Send now")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 24)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onUndo) {
                HStack(spacing: 4) {
                    Text("Undo")
                    Text("Esc")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .frame(minHeight: 24)
                .background(palette.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Cancel this answer (Esc)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surfaceElevated)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.accent.opacity(0.45)).frame(height: 1)
        }
        .onAppear(perform: installKeyMonitor)
        .onDisappear(perform: removeKeyMonitor)
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53,
                  router.isAgendaRailExpanded || router.sidebars.isHiddenForPreview(.agenda),
                  router.destination != .roadmap,
                  router.destination != .files,
                  !router.showQuickJump,
                  !router.showSettings,
                  !router.showBookmarks,
                  !router.showCreateSpace,
                  router.renamingSpace == nil,
                  NSApp.keyWindow?.attachedSheet == nil
            else {
                return event
            }
            onUndo()
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}

private struct MacAgendaDetailSheet: View {
    let store: DeskStore
    let router: DeskMacRouter
    let row: MacAgendaRailRow
    let initialReply: String
    let isReplyBusy: Bool
    let onDismiss: () -> Void
    let onAllow: () -> Void
    let onDeny: () -> Void
    let onApprove: () -> Void
    let onReply: (String) -> Void
    let onComplete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @State private var replyText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Button("Done") { close() }
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    detailBody
                    if case .decision(let card) = row {
                        DecisionThreadView(store: store, card: card) { text in
                            let recorded = await store.reportingFailure(fallback: "Could not send that answer.") {
                                await store.answerDecision(card, yes: false, customAnswer: text)
                            }
                            if recorded { close() }
                            return recorded
                        }
                    }
                    HStack(spacing: 8) {
                        if let spaceKey, !isOpenQuestion {
                            Button("Jump to Space") {
                                router.selectSpace(byKey: spaceKey, store: store, tab: .feed)
                                close()
                            }
                            .buttonStyle(.bordered)
                        }
                        if let linkPath {
                            Button(isExternalLink(linkPath) ? "Open Link" : "Open Preview") {
                                if isExternalLink(linkPath), let url = URL(string: linkPath) {
                                    NSWorkspace.shared.open(url)
                                } else if store.openReviewQueueLink(linkPath) {
                                    // The preview opens behind this sheet, and may hide the rail that shows it.
                                    close()
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                        Spacer()
                    }
                    actionButtons
                }
            }
        }
        .padding(22)
        .frame(width: 560, height: isDecision ? 620 : 420)
        .background(palette.surface)
        .onAppear { replyText = initialReply }
    }

    @ViewBuilder
    private var detailBody: some View {
        switch row {
        case .permission(let prompt):
            MacTableAwareText(text: prompt.promptText, isLocal: store.isPrivate(prompt)) {
                Text(prompt.promptText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
            }
            metadata("Space", prompt.spaceLabel)
            metadata("Agent", prompt.agent.rawValue.uppercased())
            metadata("Detected", timestamp(prompt.detectedAt))
        case .decision(let card):
            let text = card.text.isEmpty ? card.question : card.text
            MacTableAwareText(text: text, isLocal: store.isPrivate(card)) {
                Text(text)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.inkPrimary)
            }
            metadata("Question", MarkdownFeedSegment.previewText(of: card.question))
            metadata("Space", card.space)
            metadata("Priority", "Decision")
            metadata("Source", card.groupLabel)
            metadata("Timestamp", card.since ?? "Unknown")
        case .review(let item):
            MacTableAwareText(text: item.subtitle ?? item.title, isLocal: store.isPrivate(item)) {
                Text(item.subtitle ?? item.title)
                    .font(.system(size: 14))
                    .foregroundStyle(palette.inkPrimary)
            }
            metadata("Priority", item.priority.rawValue.capitalized)
            metadata("Source", item.source ?? item.kind.rawValue)
            metadata("Timestamp", timestamp(item.updatedAt))
            if let space = item.spaceLabel { metadata("Space", space) }
            if let link = item.linkPath { metadata("Link", link) }
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        switch row {
        case .permission(let prompt) where !prompt.offersAllowDeny:
            HStack(spacing: 8) {
                TextField("Reply", text: $replyText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(sendReply)
                Button("Send", action: sendReply)
                    .buttonStyle(.borderedProminent)
                    .disabled(isReplyBusy || trimmedReply.isEmpty)
                Button("Open") {
                    router.selectSpace(byKey: prompt.spaceKey, store: store, tab: .feed)
                    close()
                }
                .buttonStyle(.bordered)
            }
        case .permission:
            HStack {
                Button { onAllow(); close() } label: { Text("Allow") }
                    .buttonStyle(.borderedProminent)
                Button { onDeny(); close() } label: { Text("Deny") }
                    .buttonStyle(.bordered)
            }
        case .decision:
            HStack {
                Button { onApprove(); close() } label: { Text("Approve") }
                    .buttonStyle(.borderedProminent)
                Button { onDeny(); close() } label: { Text("Deny") }
                    .buttonStyle(.bordered)
            }
        case .review:
            HStack {
                Button { onComplete(); close() } label: { Text("Complete") }
                    .buttonStyle(.borderedProminent)
                Button { onDeny(); close() } label: { Text("Dismiss") }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var title: String {
        switch row {
        case .permission: return isOpenQuestion ? "Question details" : "Permission details"
        case .decision: return "Decision details"
        case .review(let item): return item.title
        }
    }

    /// A prompt that wants a written answer, not an Allow or Deny.
    private var isOpenQuestion: Bool {
        if case .permission(let prompt) = row { return !prompt.offersAllowDeny }
        return false
    }

    private var isDecision: Bool {
        if case .decision = row { return true }
        return false
    }

    private var trimmedReply: String {
        replyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func sendReply() {
        let text = trimmedReply
        guard !isReplyBusy, !text.isEmpty else { return }
        onReply(text)
        close()
    }

    private var spaceKey: String? {
        switch row {
        case .permission(let prompt): return prompt.spaceKey
        case .decision(let card): return card.spaceKey
        case .review(let item): return item.spaceId
        }
    }

    private var linkPath: String? {
        if case .review(let item) = row { return item.linkPath }
        return nil
    }

    private func metadata(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.inkTertiary)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.inkSecondary)
                .textSelection(.enabled)
        }
    }

    private func timestamp(_ milliseconds: Double) -> String {
        guard milliseconds > 0 else { return "Unknown" }
        return Date(timeIntervalSince1970: milliseconds / 1000).formatted(date: .abbreviated, time: .shortened)
    }

    private func isExternalLink(_ value: String) -> Bool {
        guard let scheme = URL(string: value)?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private func close() {
        onDismiss()
        dismiss()
    }
}
