import DeskCore
import SwiftUI
import UIKit

/// iPhone's focused Agenda surface. It reads the same stored chrome slice as macOS, so the top-bar
/// badge and this sheet never subscribe to the streamed feed.
struct AgendaSheetView: View {
    @Bindable var store: DeskStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @State private var isNeedsYouExpanded = true
    @State private var isTodayExpanded = true
    @State private var isLiveWorkExpanded = true
    @State private var sheet: AgendaSheet?
    @State private var isCalendarOpen = false
    /// Opens once the calendar is gone, as a view shows one sheet at a time.
    @State private var sheetAfterCalendar: AgendaSheet?

    private var scale: SidebarFontScale { store.agendaSidebarFontScale }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: scale.spacing(14)) {
                    AgendaNeedsYouSection(store: store, isExpanded: $isNeedsYouExpanded) {
                        ForEach(store.chrome.agenda.permissions) { prompt in
                            AgendaRow(title: PermissionRequestText(prompt: prompt), subtitle: prompt.spaceLabel, tint: palette.blocked) {
                                sheet = .detail(.permission(prompt))
                            }
                        }
                        ApprovalsStackView(store: store)
                        ForEach(store.chrome.agenda.decisions) { decision in
                            AgendaRow(title: Text(MarkdownFeedSegment.previewText(of: decision.question)), subtitle: decision.space, tint: palette.accent) {
                                sheet = .detail(.decision(decision))
                            }
                        }
                    }

                    AgendaTodaySection(
                        store: store,
                        isExpanded: $isTodayExpanded,
                        onOpen: { sheet = .item(id: $0.id) },
                        onOpenReview: { sheet = .detail(.review($0)) },
                        onOpenSpace: selectLiveWorkSpace
                    )

                    AgendaLiveWorkSection(store: store, isExpanded: $isLiveWorkExpanded, onSelectSpace: selectLiveWorkSpace)
                }
                .padding(16)
                .environment(\.sidebarFontScale, scale)
            }
            .background(palette.canvas)
            .navigationTitle("Agenda")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if store.hasSpaceInbox {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Calendar", systemImage: "calendar") { isCalendarOpen = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $isCalendarOpen) {
                sheet = sheetAfterCalendar
                sheetAfterCalendar = nil
            } content: {
                SpaceCalendarView(
                    store: store,
                    onOpenSpace: { key in
                        isCalendarOpen = false
                        selectLiveWorkSpace(key)
                    },
                    onOpenAgendaItem: { item in
                        sheetAfterCalendar = store.chrome.agenda.agendaItem(id: item.id) == nil ? .detail(.review(item)) : .item(id: item.id)
                        isCalendarOpen = false
                    },
                    onClose: { isCalendarOpen = false }
                )
            }
            .sheet(item: $sheet) { shown in
                switch shown {
                case .item(let id):
                    AgendaItemSheet(
                        store: store, itemID: id, onOpenSpace: openSpaceFromDetail, onOpenFile: openLink,
                        onClose: { sheet = nil }
                    )
                case .detail(let detail):
                    AgendaDetailSheet(store: store, detail: detail, onOpenSpace: openSpaceFromDetail, onOpenLink: openLink)
                }
            }
        }
    }

    private func openSpaceFromDetail(_ spaceKey: String) {
        sheet = nil
        selectLiveWorkSpace(spaceKey)
    }

    /// The preview comes up once the Agenda is gone, as a view shows one sheet at a time.
    private func openLink(_ link: String) {
        sheet = nil
        dismiss()
        DispatchQueue.main.async {
            if let scheme = URL(string: link)?.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                if let url = URL(string: link) { UIApplication.shared.open(url) }
            } else {
                _ = store.openReviewQueueLink(link)
            }
        }
    }

    private func selectLiveWorkSpace(_ spaceKey: String) {
        _ = store.selectSpace(byKey: spaceKey, tab: .feed)
        dismiss()
    }
}

/// Reads `store.chrome.liveWork` in its own observation scope. Stands last, below what the person planned (JND-215).
private struct AgendaLiveWorkSection: View {
    let store: DeskStore
    @Binding var isExpanded: Bool
    let onSelectSpace: (String) -> Void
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
                isExpanded: $isExpanded
            ) {
                ForEach(liveWork.inMotion) { item in
                    Button {
                        onSelectSpace(item.spaceKey)
                    } label: {
                        HStack(alignment: .top, spacing: scale.spacing(10)) {
                            Circle()
                                .fill(dotColor(for: item.state))
                                .frame(width: scale.size(8), height: scale.size(8))
                                .padding(.top, scale.size(5))
                            VStack(alignment: .leading, spacing: scale.spacing(3)) {
                                HStack(spacing: scale.spacing(6)) {
                                    Text(item.label)
                                        .font(.system(size: scale.size(14), weight: .semibold))
                                        .foregroundStyle(palette.inkPrimary)
                                        .sidebarNameLines(item.label, scale)
                                    if let tag = item.activeOffload ?? item.gitBranch {
                                        Text(tag)
                                            .font(.system(size: scale.size(10), design: .monospaced))
                                            .foregroundStyle(item.activeOffload != nil ? palette.accent : palette.inkTertiary)
                                            .lineLimit(1)
                                    }
                                }
                                Text(item.activitySummary)
                                    .font(.system(size: scale.size(12.5)))
                                    .foregroundStyle(palette.inkSecondary)
                                    .lineLimit(scale.lines(2))
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: scale.size(11), weight: .semibold))
                                .foregroundStyle(palette.inkTertiary)
                                .padding(.top, scale.size(4))
                        }
                        .padding(.horizontal, scale.spacing(AgendaMetrics.padding))
                        .padding(.vertical, scale.spacing(6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if !liveWork.finishedToday.isEmpty {
                    if !liveWork.inMotion.isEmpty {
                        Divider().overlay(palette.hairline).padding(.horizontal, scale.spacing(AgendaMetrics.padding))
                    }
                    Text("COMPLETED TODAY")
                        .font(.system(size: scale.size(10), weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(.horizontal, scale.spacing(AgendaMetrics.padding))
                        .padding(.top, scale.size(6))

                    ForEach(liveWork.finishedToday) { item in
                        Button {
                            onSelectSpace(item.spaceKey)
                        } label: {
                            HStack(alignment: .top, spacing: scale.spacing(10)) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: scale.size(13)))
                                    .foregroundStyle(palette.working)
                                    .padding(.top, scale.size(2))
                                VStack(alignment: .leading, spacing: scale.spacing(2)) {
                                    HStack(spacing: scale.spacing(6)) {
                                        Text(item.label)
                                            .font(.system(size: scale.size(13.5), weight: .medium))
                                            .foregroundStyle(palette.inkPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        if let finishedAt = item.finishedAt {
                                            TimelineView(.periodic(from: .now, by: 60)) { context in
                                                Text(DeskLiveWorkSummary.compactRelativeTime(since: finishedAt, now: context.date))
                                                    .font(.system(size: scale.size(11), design: .monospaced).monospacedDigit())
                                                    .foregroundStyle(palette.inkTertiary)
                                            }
                                        }
                                    }
                                    Text(item.activitySummary)
                                        .font(.system(size: scale.size(12)))
                                        .foregroundStyle(palette.inkSecondary)
                                        .lineLimit(scale.lines(1))
                                }
                                Image(systemName: "chevron.right")
                                    .font(.system(size: scale.size(11), weight: .semibold))
                                    .foregroundStyle(palette.inkTertiary)
                                    .padding(.top, scale.size(4))
                            }
                            .padding(.horizontal, scale.spacing(AgendaMetrics.padding))
                            .padding(.vertical, scale.spacing(5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func dotColor(for state: LiveWorkState) -> Color {
        switch state {
        case .blocked: return palette.blocked
        case .working: return palette.working
        case .offloading: return palette.accent
        case .finishedToday: return palette.working
        }
    }
}

private struct AgendaRow<Title: View>: View {
    let title: Title
    let subtitle: String
    let tint: Color
    let action: () -> Void
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        Button(action: action) {
            HStack(spacing: scale.spacing(10)) {
                Circle().fill(tint).frame(width: scale.size(7), height: scale.size(7))
                VStack(alignment: .leading, spacing: scale.spacing(3)) {
                    title
                        .font(.system(size: scale.size(14), weight: .medium)).foregroundStyle(palette.inkPrimary).lineLimit(scale.lines(2))
                        .fixedSize(horizontal: false, vertical: scale != .standard)
                    Text(subtitle).font(.system(size: scale.size(11), design: .monospaced)).foregroundStyle(palette.inkTertiary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: scale.size(11), weight: .semibold)).foregroundStyle(palette.inkTertiary)
            }
            .padding(.horizontal, scale.spacing(AgendaMetrics.padding))
            .padding(.vertical, scale.spacing(7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private enum AgendaDetail: Identifiable {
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

/// What the Agenda's one detail sheet shows.
private enum AgendaSheet: Identifiable {
    case detail(AgendaDetail)
    case item(id: String)

    var id: String {
        switch self {
        case .detail(let detail): return detail.id
        case .item(let id): return "item:\(id)"
        }
    }
}

private struct AgendaDetailSheet: View {
    let store: DeskStore
    let detail: AgendaDetail
    let onOpenSpace: (String) -> Void
    let onOpenLink: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @State private var isSubmitting = false
    @State private var replyText = ""
    @State private var undoQueue = DeskUndoableActionQueue()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(title).font(.system(size: 21, weight: .semibold)).foregroundStyle(palette.inkPrimary)
                    detailText
                    metadata
                    if case .decision(let card) = detail {
                        DecisionThreadView(store: store, card: card, onAnswer: card.local ? nil : { text in
                            let recorded = await store.reportingFailure(fallback: "Could not send that answer.") {
                                await store.answerDecision(card, yes: false, customAnswer: text)
                            }
                            if recorded { dismiss() }
                            return recorded
                        })
                    }
                    actions
                    if let pending = undoQueue.pending {
                        HStack(spacing: 8) {
                            Text(pending.label).font(.system(size: 12, weight: .semibold))
                            Spacer()
                            Button("Send now") { undoQueue.commitNow() }
                            Button("Undo") { cancelPending() }.buttonStyle(.borderedProminent)
                        }
                        .padding(10)
                        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(20)
            }
            .background(palette.canvas)
            .navigationTitle("Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
            .onDisappear { undoQueue.commitNow() }
        }
    }

    private var title: String {
        switch detail {
        case .permission(let prompt): return prompt.offersAllowDeny ? "Permission request" : "Open question"
        case .decision: return "Open decision"
        case .review(let item): return item.title
        }
    }

    @ViewBuilder
    private var detailText: some View {
        switch detail {
        case .permission(let prompt):
            plainStyle(PermissionRequestText(prompt: prompt))
        case .decision(let card):
            tableAwareText(card.text.isEmpty ? card.question : card.text, isLocal: store.isPrivate(card))
        case .review(let item):
            tableAwareText(item.subtitle ?? item.title, isLocal: store.isPrivate(item))
        }
    }

    private func tableAwareText(_ text: String, isLocal: Bool) -> some View {
        IOSTableAwareText(text: text, isLocal: isLocal) { plainStyle(Text(text)) }
    }

    private func plainStyle(_ text: some View) -> some View {
        text.font(.system(size: 15)).foregroundStyle(palette.inkSecondary).textSelection(.enabled)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 7) {
            switch detail {
            case .permission(let prompt):
                Text("Space  \(prompt.spaceLabel)")
                Text("Agent  \(prompt.agent.rawValue.uppercased())")
            case .decision(let card):
                Text("Space  \(card.space)")
                Text("Source  \(card.groupLabel)")
            case .review(let item):
                Text("Priority  \(item.priority.rawValue.capitalized)")
                Text("Source  \(item.source ?? item.kind.rawValue)")
                if let path = item.linkPath { Text("Link  \(path)").textSelection(.enabled) }
            }
        }
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(palette.inkTertiary)
    }

    @ViewBuilder
    private var actions: some View {
        switch detail {
        case .permission(let prompt) where !prompt.offersAllowDeny:
            VStack(alignment: .leading, spacing: 10) {
                TextField("Reply", text: $replyText, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...5)
                    .disabled(isSubmitting)
                HStack {
                    Button("Send") { sendReply(to: prompt) }.buttonStyle(.borderedProminent).disabled(isSubmitting || trimmedReply.isEmpty)
                    Button("Open") { onOpenSpace(prompt.spaceKey) }.buttonStyle(.bordered)
                }
            }
        case .permission(let prompt):
            HStack {
                Button("Allow") { scheduleDecisive(id: "permission:\(prompt.id)", label: "Allow · \(prompt.spaceLabel)") { await store.respondToPermission(prompt, responseText: "allow_once") } }.buttonStyle(.borderedProminent).disabled(isSubmitting || undoQueue.isPending(targetID: "permission:\(prompt.id)"))
                Button("Deny") { scheduleDecisive(id: "permission:\(prompt.id)", label: "Deny · \(prompt.spaceLabel)") { await store.respondToPermission(prompt, responseText: "deny") } }.buttonStyle(.bordered).disabled(isSubmitting || undoQueue.isPending(targetID: "permission:\(prompt.id)"))
            }
        case .decision(let card):
            HStack {
                Button("Approve") { scheduleDecisive(id: "decision:\(card.id)", label: "Approve · \(card.space)") { await store.answerDecision(card, yes: true) } }.buttonStyle(.borderedProminent).disabled(isSubmitting || undoQueue.isPending(targetID: "decision:\(card.id)"))
                Button("Deny") { scheduleDecisive(id: "decision:\(card.id)", label: "Deny · \(card.space)") { await store.answerDecision(card, yes: false, customAnswer: "No") } }.buttonStyle(.bordered).disabled(isSubmitting || undoQueue.isPending(targetID: "decision:\(card.id)"))
            }
        case .review(let item):
            HStack {
                Button("Complete") { respond { await store.setReviewItemStatus(id: item.id, status: .done) } }.buttonStyle(.borderedProminent).disabled(isSubmitting)
                Button("Dismiss") { respond { await store.setReviewItemStatus(id: item.id, status: .dismissed) } }.buttonStyle(.bordered).disabled(isSubmitting)
                if let link = item.linkPath {
                    Button(isExternalLink(link) ? "Open Link" : "Open Preview") {
                        onOpenLink(link)
                    }.buttonStyle(.bordered).disabled(isSubmitting)
                }
            }
        }
    }

    private var trimmedReply: String {
        replyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The sheet stays open with the typed text until the reply is delivered.
    private func sendReply(to prompt: PermissionPrompt) {
        let text = trimmedReply
        guard !text.isEmpty else { return }
        respond {
            await store.reportingFailure(fallback: "Could not send that reply.") {
                await store.respondToPermission(prompt, responseText: text)
            }
        }
    }

    private func respond(_ operation: @escaping @MainActor () async -> Bool) {
        guard !isSubmitting else { return }
        isSubmitting = true
        Task { @MainActor in
            if await operation() {
                dismiss()
            } else {
                isSubmitting = false
            }
        }
    }

    private func isExternalLink(_ value: String) -> Bool {
        guard let scheme = URL(string: value)?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    private func scheduleDecisive(
        id: String,
        label: String,
        operation: @escaping @MainActor () async -> Bool
    ) {
        guard !isSubmitting, !undoQueue.isPending(targetID: id) else { return }
        isSubmitting = true
        undoQueue.schedule(targetID: id, label: label) {
            let ok = await store.reportingFailure(fallback: "Could not complete that agenda action.", operation)
            isSubmitting = false
            if ok { dismiss() }
        }
    }

    private func cancelPending() {
        isSubmitting = false
        _ = undoQueue.cancel()
    }
}
