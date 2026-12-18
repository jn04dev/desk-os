import AppKit
import DeskCore
import SwiftUI

// MARK: - Desk 1.5.0 Right-Hand Telemetry + Agenda Rail
//
// Observation scope (JND-114). The rail is expanded by default and stays mounted beside the live
// Space Feed (and behind Roadmap), so its body must not re-run on streamed feed updates:
// - Needs You and Today's Agenda read `store.chrome.agenda`, a stored slice assigned only when
//   permissions, open decisions, review items or the privacy lock change.
// - Live Spaces reads only membership flags (`isActivelyWorking`, `isBlocked`, `attention`, `label`);
//   each row view reads its own `lastLine` / `ctxPct`.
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

    @State private var isLiveExpanded = true
    @State private var isAgendaExpanded = true
    @State private var inFlightActionIDs: Set<String> = []
    @State private var responseDrafts: [String: String] = [:]
    @State private var newTaskTitle = ""
    @State private var undoQueue = DeskUndoableActionQueue()

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacAgendaRail")
        let agenda = store.chrome.agenda
        let query = router.agendaFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let needs: [MacAgendaRailRow] = Self.needsRows(agenda).filter { Self.matches($0.searchableText, query) }
        let todays: [MacAgendaRailRow] = agenda.agendaReviewItems
            .map { MacAgendaRailRow.review($0) }
            .filter { Self.matches($0.searchableText, query) }
        let live = store.chrome.sortedSpaces.filter { summary in
            (summary.isActivelyWorking || summary.isBlocked || summary.attention != nil)
                && Self.matches(summary.label, query)
        }
        let isFiltering = !query.isEmpty

        VStack(spacing: 0) {
            railHeader
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    MacRailTelemetryCardHost(store: store)
                    filterField(isFiltering: isFiltering)
                    newTaskField

                    railSection(
                        title: "NEEDS YOU",
                        countText: countText(shown: needs.count, total: agenda.needsYouCount, isFiltering: isFiltering),
                        color: palette.blocked,
                        expanded: $router.isAgendaNeedsYouExpanded
                    ) {
                        ForEach(needs) { row in
                            agendaRow(row)
                        }
                    }

                    railSection(
                        title: "LIVE SPACES",
                        countText: "\(live.count)",
                        color: palette.working,
                        expanded: $isLiveExpanded
                    ) {
                        ForEach(live, id: \.spaceKey) { summary in
                            MacRailLiveSpaceRow(summary: summary) {
                                openSpace(summary.spaceKey)
                            }
                        }
                    }

                    railSection(
                        title: "TODAY'S AGENDA",
                        countText: countText(shown: todays.count, total: agenda.agendaReviewItems.count, isFiltering: isFiltering),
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
                    onUndo: { _ = undoQueue.cancel() },
                    onSendNow: { undoQueue.commitNow() }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(palette.surface)
        .onDisappear {
            // Collapsing the rail sends what the user already chose, as the Queue view did.
            undoQueue.commitNow()
        }
        .accessibilityIdentifier("desk.telemetry-agenda-rail")
    }

    // MARK: Header, filter, new task

    private var railHeader: some View {
        HStack(spacing: 7) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.accent)
            Text("Telemetry + Agenda")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            Spacer()
            MacRailVoiceBadge(store: store)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.hairline).frame(height: 1) }
    }

    private func filterField(isFiltering: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isFiltering ? palette.accent : palette.inkTertiary)
            TextField("Filter agenda", text: $router.agendaFilter)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.inkPrimary)
            if isFiltering {
                Button {
                    router.agendaFilter = ""
                } label: {
                    Text("Clear")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 7)
                        .frame(minHeight: 20)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Clear the filter and show every item")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(isFiltering ? palette.accent.opacity(0.55) : palette.hairline, lineWidth: 1)
        )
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

    private func countText(shown: Int, total: Int, isFiltering: Bool) -> String {
        isFiltering && shown != total ? "\(shown) of \(total)" : "\(total)"
    }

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
                Text(prompt.promptText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(3)
                Text("\(prompt.spaceLabel) · \(prompt.agent.rawValue.uppercased())")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
                if isPending {
                    pendingRowNote
                } else if prompt.kind == .approval {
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
                Text(card.question)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(3)
                if !card.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, card.text != card.question {
                    Text(card.text)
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
    }

    private var pendingRowNote: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Sending shortly")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.inkSecondary)
            Spacer(minLength: 4)
            railActionButton("Undo", tint: palette.accent, prominent: true) {
                _ = undoQueue.cancel()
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
        undoQueue.schedule(targetID: id, label: label) {
            await perform(id: id, failure: failure, operation: operation, onSuccess: nil)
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
        let succeeded = await operation()
        inFlightActionIDs.remove(id)
        if succeeded {
            onSuccess?()
        } else {
            store.showToast(failure, isError: true)
        }
    }
}

// MARK: - Rail pieces with their own observation scope

/// Comfortable hit target (24 pt tall, padded) for rail actions; dims when disabled.
private struct MacRailActionButtonStyle: ButtonStyle {
    let tint: Color
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(prominent ? Color.black.opacity(0.86) : tint)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 24)
            .background(
                tint.opacity(prominent ? 0.92 : 0.13),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(tint.opacity(prominent ? 0 : 0.38), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.38)
    }
}

/// One live Space. Reads its own volatile fields, so a new `lastLine` re-runs this row only.
private struct MacRailLiveSpaceRow: View {
    let summary: SpaceChromeSummary
    let onOpen: () -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 7) {
                Circle()
                    .fill(summary.isBlocked ? palette.blocked : palette.working)
                    .frame(width: 6, height: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.label)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                    Text(summary.lastLine ?? summary.status.rawValue.capitalized)
                        .font(.system(size: 9.5))
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let ctx = summary.ctxPct {
                    Text("\(Int(ctx.rounded()))%")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                }
            }
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Reads `store.telemetrySnapshot` (2.5 s ticks) so the rail body does not.
private struct MacRailTelemetryCardHost: View {
    let store: DeskStore

    var body: some View {
        MacRailTelemetryCard(telemetry: store.telemetrySnapshot)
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

private struct MacRailTelemetryCard: View {
    let telemetry: FleetTelemetry
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let metrics = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: 7)
        let values = MacHeaderTokenBars.dailyTotals(metrics.days)
        let peak = max(values.max() ?? 0, 1)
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
                ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(palette.accent.opacity(value > 0 ? 0.85 : 0.2))
                        .frame(maxWidth: .infinity)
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
                  router.destination != .roadmap,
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
