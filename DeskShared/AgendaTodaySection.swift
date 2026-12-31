import DeskCore
import SwiftUI

/// Today's objectives with their sub-tasks, a field to add one, and a folded drawer with what comes later
/// (JND-215). A server without Agenda v2 shows its tasks as plain rows in the same place.
struct AgendaTodaySection: View {
    let store: DeskStore
    @Binding var isExpanded: Bool
    let onOpen: (AgendaItem) -> Void
    let onOpenReview: (ReviewQueueItem) -> Void
    let onOpenSpace: (String) -> Void

    @State private var newTitle = ""
    @State private var openObjectives: Set<String> = []
    @State private var isUpcomingExpanded = false
    /// Items whose checkbox was tapped and has no answer yet.
    @State private var busyIDs: Set<String> = []
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        let _ = DeskBodyRunCounter.tick("AgendaTodaySection")
        let agenda = store.chrome.agenda
        let today = agenda.todayObjectives
        let reviews = agenda.todayReviewItems
        let upcoming = agenda.upcomingObjectives
        AgendaSectionCard(
            title: "TODAY",
            countText: "\(today.count + reviews.count)",
            tint: today.isEmpty && reviews.isEmpty ? palette.inkTertiary : palette.accent,
            isExpanded: $isExpanded
        ) {
            addField
            ForEach(today) { objective($0) }
            ForEach(reviews) { review($0) }
            if today.isEmpty, reviews.isEmpty {
                AgendaQuietLine(text: "Nothing planned for today")
            }
            if !upcoming.isEmpty { drawer(upcoming) }
            if agenda.isTruncated {
                AgendaQuietLine(text: "Lower-ranked objectives are not shown.")
            }
        }
    }

    // MARK: Adding

    private var addField: some View {
        HStack(spacing: scale.spacing(6)) {
            TextField("Add to today...", text: $newTitle)
                .textFieldStyle(.plain)
                .font(.system(size: scale.size(AgendaMetrics.title)))
                .foregroundStyle(palette.inkPrimary)
                .onSubmit(add)
            Button(action: add) {
                Image(systemName: "plus")
                    .font(.system(size: scale.size(AgendaMetrics.title - 1), weight: .bold))
                    .foregroundStyle(palette.accent)
                    .frame(width: scale.size(AgendaMetrics.target), height: scale.size(AgendaMetrics.target))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(trimmedTitle.isEmpty)
            .help("Add to today")
            .accessibilityLabel("Add to today")
        }
        .padding(.leading, scale.spacing(9))
        .padding(.trailing, scale.spacing(3))
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .padding(.horizontal, scale.spacing(AgendaMetrics.padding))
        .padding(.bottom, scale.spacing(4))
        .agendaMark("add")
    }

    private var trimmedTitle: String { newTitle.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func add() {
        let title = trimmedTitle
        guard !title.isEmpty else { return }
        newTitle = ""
        Task {
            // The words come back after a failure, unless the next ones are being typed.
            if await store.addAgendaItem(title: title) == false, newTitle.isEmpty { newTitle = title }
        }
    }

    // MARK: Objectives

    @ViewBuilder
    private func objective(_ objective: AgendaObjective) -> some View {
        let item = objective.item
        let isOpen = openObjectives.contains(item.id)
        let space = store.chrome.summary(forSpaceId: item.spaceId)
        HStack(alignment: .top, spacing: scale.spacing(4)) {
            check(item)
            VStack(alignment: .leading, spacing: scale.spacing(3)) {
                HStack(alignment: .firstTextBaseline, spacing: scale.spacing(4)) {
                    if item.priority == .high {
                        Image(systemName: "flag.fill")
                            .font(.system(size: scale.size(AgendaMetrics.title - 3)))
                            .foregroundStyle(palette.waiting)
                            .accessibilityLabel("High priority")
                            .agendaMark("flag:\(item.id)")
                    }
                    title(item, weight: .medium)
                }
                if !objective.subtasks.isEmpty || space != nil {
                    HStack(spacing: scale.spacing(6)) {
                        if !objective.subtasks.isEmpty { progress(objective) }
                        if let space { spaceChip(space).agendaMark("space:\(item.id)") }
                    }
                }
            }
            .padding(.top, AgendaMetrics.titleTop(scale))
            .agendaRowText()
            if item.horizon != .today, !item.isPending {
                iconButton("arrow.up.to.line", help: "Move to today", mark: "promote:\(item.id)") {
                    act(on: item) { await store.updateAgendaItem(item, AgendaItemPatch(horizon: .today)) }
                }
                .disabled(busyIDs.contains(item.id))
            }
            if !objective.subtasks.isEmpty {
                Button { toggle(item.id) } label: {
                    AgendaChevron(isExpanded: isOpen)
                        .frame(width: scale.size(AgendaMetrics.target), height: scale.size(AgendaMetrics.target))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isOpen ? "Hide sub-tasks" : "Show sub-tasks")
                .accessibilityLabel(isOpen ? "Hide sub-tasks" : "Show sub-tasks")
                .agendaMark("chevron:\(item.id)") { toggle(item.id) }
            }
        }
        .modifier(AgendaRowStyle(name: "row:\(item.id)", help: item.subtitle ?? item.title) { open(item) })
        if isOpen {
            ForEach(objective.subtasks) { subtask in
                AgendaSubtaskRow(item: subtask, isBusy: busyIDs.contains(subtask.id)) {
                    act(on: subtask) { await store.toggleAgendaItem(subtask) }
                } onOpen: {
                    open(subtask)
                }
                .padding(.leading, scale.spacing(AgendaMetrics.target))
            }
        }
    }

    /// An item the server does not know yet has no details, and nothing in them could be changed.
    private func open(_ item: AgendaItem) {
        if !item.isPending { onOpen(item) }
    }

    private func toggle(_ id: String) {
        if openObjectives.remove(id) == nil { openObjectives.insert(id) }
    }

    private func check(_ item: AgendaItem) -> some View {
        AgendaCheck(id: item.id, isDone: item.isDone) {
            act(on: item) { await store.toggleAgendaItem(item) }
        }
        .disabled(item.isPending || busyIDs.contains(item.id))
    }

    private func title(_ item: AgendaItem, weight: Font.Weight) -> some View {
        Text(item.title)
            .font(.system(size: scale.size(AgendaMetrics.title), weight: weight))
            .foregroundStyle(item.isPending ? palette.inkSecondary : palette.inkPrimary)
            .lineLimit(scale.lines(2))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func progress(_ objective: AgendaObjective) -> some View {
        Text("\(objective.doneCount)/\(objective.subtasks.count)")
            .font(.system(size: scale.size(SharedMetrics.caption - 0.5), weight: .semibold, design: .monospaced).monospacedDigit())
            .foregroundStyle(palette.inkSecondary)
            .padding(.horizontal, scale.spacing(5))
            .padding(.vertical, scale.spacing(1))
            .background(palette.surfaceMuted, in: Capsule())
            .fixedSize()
            .accessibilityLabel("\(objective.doneCount) of \(objective.subtasks.count) sub-tasks done")
    }

    private func spaceChip(_ space: SpaceChromeSummary) -> some View {
        Button { onOpenSpace(space.spaceKey) } label: {
            HStack(spacing: scale.spacing(3)) {
                Text(space.label).lineLimit(1).truncationMode(.tail)
                Image(systemName: "arrow.up.right").font(.system(size: scale.size(SharedMetrics.caption - 3), weight: .bold))
            }
            .font(.system(size: scale.size(SharedMetrics.caption - 0.5), design: .monospaced))
            .foregroundStyle(palette.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open \(space.label)")
        .accessibilityLabel("Open Space \(space.label)")
    }

    private func iconButton(_ symbol: String, help: String, mark: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: scale.size(AgendaMetrics.title - 1), weight: .semibold))
                .foregroundStyle(palette.inkTertiary)
                .frame(width: scale.size(AgendaMetrics.target), height: scale.size(AgendaMetrics.target))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .agendaMark(mark, press: action)
    }

    /// One change per item at a time: a second tap before the answer sends nothing.
    private func act(on item: AgendaItem, _ change: @escaping @MainActor () async -> Bool) {
        guard busyIDs.insert(item.id).inserted else { return }
        Task {
            _ = await change()
            busyIDs.remove(item.id)
        }
    }

    // MARK: Later

    @ViewBuilder
    private func drawer(_ upcoming: [AgendaObjective]) -> some View {
        Button { isUpcomingExpanded.toggle() } label: {
            HStack(spacing: scale.spacing(6)) {
                AgendaChevron(isExpanded: isUpcomingExpanded)
                Text("This Week & Later · \(upcoming.count)")
                    .font(.system(size: scale.size(SharedMetrics.caption), weight: .semibold))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, scale.spacing(AgendaMetrics.padding))
            .frame(minHeight: scale.size(AgendaMetrics.target + 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(palette.hairline).frame(height: 1) }
        .accessibilityHint(isUpcomingExpanded ? "Hides them" : "Shows them")
        .agendaMark("drawer") { isUpcomingExpanded.toggle() }
        if isUpcomingExpanded {
            ForEach([AgendaHorizon.thisWeek, .later], id: \.self) { horizon in
                let objectives = upcoming.filter { $0.item.horizon == horizon }
                if !objectives.isEmpty {
                    Text(horizon.title.uppercased())
                        .font(.system(size: scale.size(AgendaMetrics.header - 1), weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(.horizontal, scale.spacing(AgendaMetrics.padding))
                        .padding(.top, scale.size(2))
                    ForEach(objectives) { objective($0) }
                }
            }
        }
    }

    // MARK: Review items

    private func review(_ item: ReviewQueueItem) -> some View {
        HStack(alignment: .top, spacing: scale.spacing(4)) {
            AgendaCheck(id: item.id, isDone: false) {
                guard busyIDs.insert(item.id).inserted else { return }
                Task {
                    await store.setReviewItemStatus(id: item.id, status: .done)
                    busyIDs.remove(item.id)
                }
            }
            .disabled(busyIDs.contains(item.id))
            VStack(alignment: .leading, spacing: scale.spacing(3)) {
                HStack(alignment: .firstTextBaseline, spacing: scale.spacing(4)) {
                    if item.priority == .high {
                        Image(systemName: "flag.fill")
                            .font(.system(size: scale.size(AgendaMetrics.title - 3)))
                            .foregroundStyle(palette.waiting)
                            .accessibilityLabel("High priority")
                    }
                    Text(MarkdownFeedSegment.previewText(of: item.title))
                        .font(.system(size: scale.size(AgendaMetrics.title), weight: .medium))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(scale.lines(2))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let subtitle = item.subtitle ?? item.spaceLabel {
                    Text(subtitle)
                        .font(.system(size: scale.size(SharedMetrics.caption - 0.5), design: .monospaced))
                        .foregroundStyle(palette.inkTertiary)
                        .lineLimit(scale.lines(1))
                }
            }
            .padding(.top, AgendaMetrics.titleTop(scale))
            .agendaRowText()
        }
        .modifier(AgendaRowStyle(name: "row:\(item.id)", help: item.subtitle ?? item.title) { onOpenReview(item) })
    }
}

/// A sub-task: one line to check off, or to open.
struct AgendaSubtaskRow: View {
    let item: AgendaItem
    let isBusy: Bool
    let onToggle: @MainActor () -> Void
    /// Nil where a tap on the row checks it off too.
    var onOpen: (() -> Void)?
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: scale.spacing(4)) {
            AgendaCheck(id: item.id, isDone: item.isDone, action: onToggle)
                .disabled(isBusy || item.isPending)
            Text(item.title)
                .font(.system(size: scale.size(AgendaMetrics.title - 0.5)))
                .strikethrough(item.isDone)
                .foregroundStyle(item.isDone ? palette.inkTertiary : palette.inkSecondary)
                .lineLimit(scale.lines(2))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, AgendaMetrics.titleTop(scale))
                .agendaRowText()
        }
        .modifier(AgendaRowStyle(
            name: "row:\(item.id)", help: item.title, actionName: onOpen == nil ? "Check off" : "Open details", onOpen: onOpen ?? onToggle
        ))
    }
}

struct AgendaCheck: View {
    let id: String
    let isDone: Bool
    let action: @MainActor () -> Void
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        Button(action: action) {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .font(.system(size: scale.size(AgendaMetrics.check)))
                .foregroundStyle(isDone ? palette.working : palette.inkTertiary)
                .frame(width: scale.size(AgendaMetrics.target), height: scale.size(AgendaMetrics.target))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isDone ? "Open again" : "Mark done")
        .accessibilityLabel(isDone ? "Open again" : "Mark done")
        .agendaMark("check:\(id)", press: action)
    }
}

private extension View {
    /// Exactly the width that is left in the row. Without the minimum, a wrapped title that measures a point more
    /// than it was offered, as larger text can, makes the row and its section wider than the Agenda.
    func agendaRowText() -> some View {
        frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

/// The whole row opens the details, but for the buttons in it.
private struct AgendaRowStyle: ViewModifier {
    let name: String
    let help: String
    var actionName = "Open details"
    let onOpen: () -> Void
    @Environment(\.sidebarFontScale) private var scale

    func body(content: Content) -> some View {
        content
            .padding(.leading, scale.spacing(AgendaMetrics.padding - 5))
            .padding(.trailing, scale.spacing(AgendaMetrics.padding))
            .padding(.bottom, scale.spacing(4))
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .help(help)
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: actionName, onOpen)
            .agendaMark(name)
    }
}
