import AppKit
import DeskCore
import SwiftUI

// MARK: - Desk 1.5.1 Right-Hand Agenda Rail
//
// Observation scope (JND-114). The rail is expanded by default and stays mounted beside the live
// Space Feed (and behind Roadmap), so its body must not re-run on streamed feed updates:
// - The rail and Today (`AgendaTodaySection`) read `store.chrome.agenda`, a stored slice assigned only when
//   permissions, open decisions, objectives, review items or the privacy lock change.
// - The Needs You count (`AgendaNeedsYouSection`) reads `store.chrome.queue`, as the header badge does.
// - Approvals (`MacApprovalsStack`, in Needs You) read `store.chrome.approvals` in their own observation scope.
// - Live Work (`MacRailLiveWorkSection`) reads `store.chrome.liveWork` in its own observation
//   scope, assigned only when active/completed Space work summaries or privacy state change.
// - Telemetry and the Live Voice marker live in child views with their own observation.
//
// Allow / Approve / Deny go through `DeskUndoableActionQueue`: a ~2.8 s window with an inline Undo
// toast (Undo button or Esc), carried over from the retired Queue view's A/R hotkeys.

/// A Needs You row, or a Today row that is no Agenda v2 item. File scope and Sendable payloads only, so it
/// carries no actor isolation into `Identifiable`.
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
}

/// What the rail's one sheet shows.
private enum MacAgendaSheet: Identifiable {
    case row(MacAgendaRailRow)
    case item(id: String)

    var id: String {
        switch self {
        case .row(let row): return row.id
        case .item(let id): return "item:\(id)"
        }
    }
}

struct MacAgendaRail: View {
    let store: DeskStore
    @Bindable var router: DeskMacRouter
    @Environment(\.deskPalette) private var palette

    @State private var isLiveWorkExpanded = true
    @State private var isTodayExpanded = true
    @State private var inFlightActionIDs: Set<String> = []
    @State private var responseDrafts: [String: String] = [:]
    @State private var undoQueue = DeskUndoableActionQueue()
    @State private var sheet: MacAgendaSheet?
    @State private var isCalendarOpen = false
    /// Opens once the calendar is gone, as a view shows one sheet at a time.
    @State private var sheetAfterCalendar: MacAgendaSheet?

    private var scale: SidebarFontScale { store.agendaSidebarFontScale }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacAgendaRail")
        let agenda = store.chrome.agenda

        VStack(spacing: 0) {
            railHeader
            ScrollView {
                VStack(alignment: .leading, spacing: scale.spacing(10)) {
                    AgendaNeedsYouSection(store: store, isExpanded: $router.isAgendaNeedsYouExpanded) {
                        ForEach(agenda.permissions) { permissionRow($0) }
                        MacApprovalsStack(store: store)
                        ForEach(agenda.decisions) { decisionRow($0) }
                    }

                    AgendaTodaySection(
                        store: store,
                        isExpanded: $isTodayExpanded,
                        onOpen: { sheet = .item(id: $0.id) },
                        onOpenReview: { sheet = .row(.review($0)) },
                        onOpenSpace: openSpace
                    )

                    MacRailLiveWorkSection(
                        store: store,
                        expanded: $isLiveWorkExpanded,
                        onOpenSpace: openSpace
                    )
                }
                .padding(scale.spacing(10))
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
        .environment(\.sidebarFontScale, scale)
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
            sheet = sheetAfterCalendar
            sheetAfterCalendar = nil
        } content: {
            SpaceCalendarView(
                store: store,
                onOpenSpace: { key in
                    isCalendarOpen = false
                    openSpace(key)
                },
                onOpenAgendaItem: { item in
                    sheetAfterCalendar = store.chrome.agenda.agendaItem(id: item.id) == nil ? .row(.review(item)) : .item(id: item.id)
                    isCalendarOpen = false
                },
                onClose: { isCalendarOpen = false }
            )
            .frame(width: 940, height: 640)
            .environment(\.deskPalette, palette)
            .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .row(let row): detailSheet(row)
                case .item(let id): itemSheet(id)
                }
            }
            .environment(\.deskPalette, palette)
            .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    // MARK: Sheets

    private func itemSheet(_ id: String) -> some View {
        AgendaItemSheet(
            store: store,
            itemID: id,
            onOpenSpace: { key in
                sheet = nil
                openSpace(key)
            },
            onOpenFile: { link in
                // The preview opens behind this sheet, and may hide the rail that shows it.
                if store.openReviewQueueLink(link) { sheet = nil }
            },
            onClose: { sheet = nil }
        )
    }

    private func detailSheet(_ row: MacAgendaRailRow) -> some View {
        MacAgendaDetailSheet(
            store: store,
            router: router,
            row: row,
            initialReply: responseDrafts[row.id] ?? "",
            isReplyBusy: inFlightActionIDs.contains(row.id),
            onDismiss: { sheet = nil },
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
    }

    // MARK: Header

    @ViewBuilder
    private var railTitle: some View {
        Image(systemName: "checklist")
            .font(.system(size: scale.size(12), weight: .semibold))
            .foregroundStyle(palette.accent)
        Text("Agenda")
            .font(.system(size: scale.size(13), weight: .semibold))
            .foregroundStyle(palette.inkPrimary)
    }

    @ViewBuilder
    private var calendarButton: some View {
        if store.hasSpaceInbox {
            Button { isCalendarOpen = true } label: {
                Image(systemName: "calendar")
                    .font(.system(size: scale.size(12), weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: scale.size(24), height: scale.size(22))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open the calendar of settled Spaces")
            .accessibilityLabel("Calendar")
        }
    }

    private var railHeader: some View {
        SidebarLine {
            HStack(spacing: scale.spacing(7)) {
                railTitle
                Spacer()
                MacRailVoiceBadge(store: store)
                calendarButton
            }
        } stacked: {
            VStack(alignment: .leading, spacing: scale.spacing(4)) {
                HStack(spacing: scale.spacing(7)) {
                    railTitle
                    Spacer()
                    calendarButton
                }
                MacRailVoiceBadge(store: store)
            }
        }
        .padding(.horizontal, scale.spacing(12))
        .padding(.vertical, scale.spacing(10))
        .overlay(alignment: .bottom) { Rectangle().fill(palette.hairline).frame(height: 1) }
    }

    // MARK: Needs You rows

    private func permissionRow(_ prompt: PermissionPrompt) -> some View {
        let actionID = "permission:\(prompt.id)"
        let isBusy = inFlightActionIDs.contains(actionID)
        let isPending = undoQueue.isPending(targetID: actionID)
        return HStack(alignment: .top, spacing: scale.spacing(7)) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: scale.size(10), weight: .semibold))
                .foregroundStyle(palette.blocked)
                .padding(.top, scale.size(2))
            MacPermissionPreview(prompt: prompt) { needsReview in
                Text("\(prompt.spaceLabel) · \(prompt.agent.rawValue.uppercased())")
                    .font(.system(size: scale.size(9.5), design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
                if isPending {
                    pendingRowNote
                } else if prompt.offersAllowDeny {
                    MacPermissionAnswerButtons(
                        needsReview: needsReview,
                        isBusy: isBusy,
                        onAllow: {
                            scheduleDecisive(id: actionID, label: "Allow · \(prompt.spaceLabel)", failure: "Could not allow that request.") {
                                await store.respondToPermission(prompt, responseText: "allow_once")
                            }
                        },
                        onReview: { sheet = .row(.permission(prompt)) },
                        onDeny: {
                            scheduleDecisive(id: actionID, label: "Deny · \(prompt.spaceLabel)", failure: "Could not deny that request.") {
                                await store.respondToPermission(prompt, responseText: "deny")
                            }
                        },
                        onOpen: { openSpace(prompt.spaceKey) }
                    )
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
        .padding(scale.spacing(8))
        .help(prompt.promptText)
        .contentShape(Rectangle())
        .onTapGesture { sheet = .row(.permission(prompt)) }
    }

    private func decisionRow(_ card: DecisionCard) -> some View {
        let actionID = "decision:\(card.id)"
        let isBusy = inFlightActionIDs.contains(actionID)
        let isPending = undoQueue.isPending(targetID: actionID)
        let canAnswer = card.status == .open && !(card.local && !store.isLocalLoopbackSession)
        let canApprove = canAnswer && !(card.yesDefault?.isEmpty ?? true)
        return HStack(alignment: .top, spacing: scale.spacing(7)) {
            Image(systemName: "questionmark.circle.fill")
                .font(.system(size: scale.size(10.5), weight: .semibold))
                .foregroundStyle(palette.accent)
                .padding(.top, scale.size(1.5))
            VStack(alignment: .leading, spacing: scale.spacing(5)) {
                Text(MarkdownFeedSegment.previewText(of: card.question))
                    .font(.system(size: scale.size(11), weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(scale.lines(3))
                if !card.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, card.text != card.question {
                    Text(MarkdownFeedSegment.previewText(of: card.text))
                        .font(.system(size: scale.size(10.5)))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(scale.lines(3))
                }
                Text(card.space)
                    .font(.system(size: scale.size(9.5), design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
                if isPending {
                    pendingRowNote
                } else {
                    MacDecisionAnswerButtons(
                        approveTitle: "Approve: \(card.yesDefault ?? "Yes")",
                        canApprove: canApprove && !isBusy,
                        canDeny: canAnswer && !isBusy,
                        onApprove: {
                            scheduleDecisive(id: actionID, label: "Approve · \(card.space)", failure: "Could not send that answer.") {
                                await store.answerDecision(card, yes: true)
                            }
                        },
                        onDeny: {
                            scheduleDecisive(id: actionID, label: "Deny · \(card.space)", failure: "Could not send that answer.") {
                                await store.answerDecision(card, yes: false, customAnswer: "No")
                            }
                        },
                        onOpen: { openSpace(card.spaceKey) }
                    )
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
        .padding(scale.spacing(8))
        .help(card.text.isEmpty ? card.question : "\(card.question)\n\n\(card.text)")
        .contentShape(Rectangle())
        .onTapGesture { sheet = .row(.decision(card)) }
    }

    private var pendingRowNote: some View {
        HStack(spacing: scale.spacing(6)) {
            ProgressView().controlSize(.mini)
            Text("Sending shortly")
                .font(.system(size: scale.size(10), weight: .medium))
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
        // About what the placeholder needs. Fixed, so that typing never moves the button to another line.
        let room = scale == .standard ? nil : CGFloat(placeholder.count) * scale.size(10.5) * 0.5 + 2 * scale.spacing(6)
        let field = TextField(placeholder, text: responseBinding(for: actionID))
            .textFieldStyle(.plain)
            .font(.system(size: scale.size(10.5)))
            .foregroundStyle(palette.inkPrimary)
            .padding(.horizontal, scale.spacing(6))
            .frame(idealWidth: room, minHeight: scale.size(24))
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .disabled(!isEnabled)
        let button = railActionButton("Send", tint: palette.accent) {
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
        return SidebarLine {
            HStack(spacing: scale.spacing(6)) {
                field
                button
            }
        } stacked: {
            VStack(alignment: .trailing, spacing: scale.spacing(6)) {
                field
                button
            }
        }
    }

    private func railActionButton(
        _ title: String,
        tint: Color,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        MacRailActionButton(title: title, tint: tint, prominent: prominent, action: action)
    }

    // MARK: Actions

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
/// never re-run the Needs You or Today rows. Stands last, below what the person planned (JND-215).
private struct MacRailLiveWorkSection: View {
    let store: DeskStore
    @Binding var expanded: Bool
    let onOpenSpace: (String) -> Void
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        let liveWork = store.chrome.liveWork
        // Nothing at all while it is quiet.
        if !liveWork.isEmpty {
            AgendaSectionCard(
                title: "LIVE WORK",
                countText: liveWork.activeCount > 0 ? "\(liveWork.activeCount) live" : "0",
                tint: liveWork.activeCount > 0 ? palette.working : palette.inkTertiary,
                isExpanded: $expanded
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(liveWork.inMotion) { item in
                        inMotionRow(item)
                    }

                    if !liveWork.finishedToday.isEmpty {
                        if !liveWork.inMotion.isEmpty {
                            Rectangle()
                                .fill(palette.hairline)
                                .frame(height: 1)
                                .padding(.horizontal, scale.spacing(8))
                                .padding(.vertical, scale.spacing(4))
                        }
                        Text("COMPLETED TODAY")
                            .font(.system(size: scale.size(8.5), weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.inkTertiary)
                            .padding(.horizontal, scale.spacing(8))
                            .padding(.top, scale.spacing(liveWork.inMotion.isEmpty ? 2 : 4))
                            .padding(.bottom, scale.spacing(2))

                        ForEach(liveWork.finishedToday) { item in
                            finishedRow(item)
                        }
                    }
                }
            }
            .accessibilityIdentifier("desk.agenda-live-work-section")
        }
    }

    private func inMotionRow(_ item: LiveWorkItem) -> some View {
        Button {
            onOpenSpace(item.spaceKey)
        } label: {
            HStack(alignment: .top, spacing: scale.spacing(7)) {
                Circle()
                    .fill(dotColor(for: item.state))
                    .frame(width: scale.size(7), height: scale.size(7))
                    .padding(.top, scale.size(4))
                VStack(alignment: .leading, spacing: scale.spacing(3)) {
                    HStack(alignment: .firstTextBaseline, spacing: scale.spacing(5)) {
                        Text(item.label)
                            .font(.system(size: scale.size(11), weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                            .sidebarNameLines(item.label, scale)
                        Spacer(minLength: 4)
                        if let tag = rowTag(for: item) {
                            Text(tag.text)
                                .font(.system(size: scale.size(9), design: .monospaced))
                                .foregroundStyle(tag.tint)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .padding(.horizontal, scale.spacing(4))
                                .padding(.vertical, scale.spacing(1))
                                .background(tag.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    Text(item.activitySummary)
                        .font(.system(size: scale.size(10.5)))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(scale.lines(2))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, scale.spacing(8))
            .padding(.vertical, scale.spacing(6))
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
            HStack(alignment: .top, spacing: scale.spacing(7)) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: scale.size(10), weight: .semibold))
                    .foregroundStyle(palette.working)
                    .padding(.top, scale.size(2))
                VStack(alignment: .leading, spacing: scale.spacing(2)) {
                    HStack(alignment: .firstTextBaseline, spacing: scale.spacing(5)) {
                        Text(item.label)
                            .font(.system(size: scale.size(10.5), weight: .medium))
                            .foregroundStyle(palette.inkPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let finishedAt = item.finishedAt {
                            TimelineView(.periodic(from: .now, by: 60)) { context in
                                Text(DeskLiveWorkSummary.compactRelativeTime(since: finishedAt, now: context.date))
                                    .font(.system(size: scale.size(9.5), design: .monospaced).monospacedDigit())
                                    .foregroundStyle(palette.inkTertiary)
                            }
                        }
                    }
                    Text(item.activitySummary)
                        .font(.system(size: scale.size(10)))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(scale.lines(1))
                }
            }
            .padding(.horizontal, scale.spacing(8))
            .padding(.vertical, scale.spacing(5))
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
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        if store.voice.isOpen {
            Text("ATHENA LIVE")
                .font(.system(size: scale.size(8.5), weight: .bold, design: .monospaced))
                .foregroundStyle(palette.voiceActive)
                .padding(.horizontal, scale.spacing(5))
                .padding(.vertical, scale.spacing(2))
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
    @Environment(\.sidebarFontScale) private var scale
    @State private var keyMonitor: Any?

    var body: some View {
        // A long label gets a line of its own in a narrow rail.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: scale.spacing(8)) {
                status
                Spacer(minLength: 6)
                buttons
            }
            VStack(alignment: .leading, spacing: scale.spacing(6)) {
                HStack(spacing: scale.spacing(8)) { status }
                HStack(spacing: scale.spacing(8)) {
                    Spacer(minLength: 0)
                    buttons
                }
            }
        }
        .padding(.horizontal, scale.spacing(12))
        .padding(.vertical, scale.spacing(8))
        .background(palette.surfaceElevated)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.accent.opacity(0.45)).frame(height: 1)
        }
        .onAppear(perform: installKeyMonitor)
        .onDisappear(perform: removeKeyMonitor)
    }

    @ViewBuilder
    private var status: some View {
        ProgressView().controlSize(.small)
        Text(pending.label)
            .font(.system(size: scale.size(11.5), weight: .semibold))
            .foregroundStyle(palette.inkPrimary)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: onSendNow) {
            Text("Send now")
                .font(.system(size: scale.size(11), weight: .semibold))
                .foregroundStyle(palette.inkSecondary)
                .padding(.horizontal, scale.spacing(8))
                .frame(minHeight: scale.size(24))
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.hairlineStrong, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        Button(action: onUndo) {
            HStack(spacing: scale.spacing(4)) {
                Text("Undo")
                Text("Esc")
                    .font(.system(size: scale.size(9), weight: .bold, design: .monospaced))
                    .padding(.horizontal, scale.spacing(4))
                    .padding(.vertical, scale.spacing(1))
                    .background(Color.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
            }
            .font(.system(size: scale.size(11), weight: .bold))
            .foregroundStyle(.black)
            .padding(.horizontal, scale.spacing(10))
            .frame(minHeight: scale.size(24))
            .background(palette.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Cancel this answer (Esc)")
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
            PermissionRequestText(prompt: prompt)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.inkPrimary)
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
