import DeskCore
import SwiftUI

// MARK: - Calendar of settled work (JND-145)

/// A month of coloured date ranges, one per stretch of work on a Space, with a list to jump from.
struct SpaceCalendarView: View {
    let store: DeskStore
    let onOpenSpace: (String) -> Void
    let onOpenAgendaItem: (ReviewQueueItem) -> Void
    let onClose: () -> Void

    @State private var model: SpaceCalendarModel
    @Environment(\.deskPalette) private var palette

    init(
        store: DeskStore,
        onOpenSpace: @escaping (String) -> Void,
        onOpenAgendaItem: @escaping (ReviewQueueItem) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.store = store
        self.onOpenSpace = onOpenSpace
        self.onOpenAgendaItem = onOpenAgendaItem
        self.onClose = onClose
        _model = State(initialValue: SpaceCalendarModel(store: store))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            #if os(macOS)
            HStack(alignment: .top, spacing: 14) {
                grid(maxLanes: 4)
                ScrollView { entryList }.frame(width: 250)
            }
            #else
            ScrollView {
                VStack(spacing: 14) {
                    grid(maxLanes: 3).frame(height: 460)
                    entryList
                }
            }
            #endif
        }
        .padding(16)
        .background(palette.canvas)
        // Loads when it opens, and again when a Space was settled meanwhile.
        .task(id: store.chrome.calendarRevision) { await model.load() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Text(model.monthTitle)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
            if model.isLoading { ProgressView().controlSize(.small) }
            Spacer(minLength: 4)
            monthButton("chevron.left", "Previous month") { await model.showMonth(offset: -1) }
            Button("Today") { Task { await model.showToday() } }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.accent)
                .buttonStyle(.plain)
            monthButton("chevron.right", "Next month") { await model.showMonth(offset: 1) }
            Button("Done", action: onClose)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.bottom, 12)
    }

    private func monthButton(_ symbol: String, _ label: String, action: @escaping @MainActor () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.inkSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func grid(maxLanes: Int) -> some View {
        CalendarMonthGrid(
            layout: model.layout(maxLanes: maxLanes),
            selection: model.selection,
            onSelect: { model.select($0) }
        )
    }

    // MARK: List

    private var entryList: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.loadFailed {
                note("Desk could not load the calendar.")
                Button("Try Again") { Task { await model.load() } }
            }
            if model.isTruncated { note("This month has more entries than Desk can show. The oldest are missing.") }
            let entries = model.listedEntries
            if entries.isEmpty, !model.isLoading, !model.loadFailed {
                note("Nothing here. Settle a Space to add it to the calendar.")
            }
            ForEach(entries) { entry in
                CalendarEntryRow(
                    entry: entry,
                    onOpenSpace: model.liveSpace(of: entry).map { space in { onOpenSpace(space.spaceKey) } },
                    onOpenAgendaItem: model.agendaItem(of: entry).map { item in { onOpenAgendaItem(item) } },
                    onSetOutcome: { outcome in Task { await model.setOutcome(outcome, of: entry) } },
                    onRemove: { Task { await model.remove(entry) } }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SharedMetrics.body))
            .foregroundStyle(palette.inkTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The month itself, from plain values.
struct CalendarMonthGrid: View {
    static let dayHeaderHeight: CGFloat = 18
    static let laneHeight: CGFloat = 15

    let layout: CalendarMonthLayout
    let selection: SpaceCalendarModel.Selection?
    let onSelect: (SpaceCalendarModel.Selection) -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(layout.weeks.first?.days ?? []) { day in
                    Text(day.date.formatted(.dateTime.weekday(.abbreviated)))
                        .font(.system(size: SharedMetrics.caption, weight: .semibold))
                        .foregroundStyle(palette.inkTertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 4)
            ForEach(layout.weeks) { week in weekRow(week) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func weekRow(_ week: CalendarMonthLayout.Week) -> some View {
        GeometryReader { proxy in
            let column = proxy.size.width / 7
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(week.days) { day in
                        dayCell(day).frame(width: column, height: proxy.size.height)
                    }
                }
                ForEach(week.bars) { bar in
                    barView(bar)
                        .frame(width: max(0, column * CGFloat(bar.columnCount) - 4), height: Self.laneHeight)
                        .offset(
                            x: column * CGFloat(bar.startColumn) + 2,
                            y: Self.dayHeaderHeight + CGFloat(bar.lane) * (Self.laneHeight + 2)
                        )
                }
            }
        }
        .clipped()
        .overlay(alignment: .top) { Rectangle().fill(palette.hairline).frame(height: 1) }
    }

    private func dayCell(_ day: CalendarMonthLayout.Day) -> some View {
        Button { onSelect(.day(day.date)) } label: {
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    Text("\(day.number)")
                        .font(.system(size: SharedMetrics.caption, weight: day.isToday ? .bold : .medium).monospacedDigit())
                        .foregroundStyle(day.isToday ? palette.accent : (day.isInMonth ? palette.inkSecondary : palette.inkTertiary.opacity(0.6)))
                    Spacer(minLength: 0)
                    if day.hiddenCount > 0 {
                        Text("+\(day.hiddenCount)")
                            .font(.system(size: SharedMetrics.caption - 1.5, weight: .semibold))
                            .foregroundStyle(palette.inkTertiary)
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, 4)
                .frame(height: Self.dayHeaderHeight)
                Spacer(minLength: 0)
            }
            .background(selection == .day(day.date) ? palette.accent.opacity(0.12) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted))
    }

    private func barView(_ bar: CalendarMonthLayout.Bar) -> some View {
        let tint = palette.color(for: bar.entry.outcome)
        let isSelected = selection == .entry(bar.entry.id)
        // A bar that goes on in the next week has no round end there.
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: bar.continuesBefore ? 0 : 4,
            bottomLeadingRadius: bar.continuesBefore ? 0 : 4,
            bottomTrailingRadius: bar.continuesAfter ? 0 : 4,
            topTrailingRadius: bar.continuesAfter ? 0 : 4,
            style: .continuous
        )
        return Button { onSelect(.entry(bar.entry.id)) } label: {
            Text(bar.entry.label)
                .font(.system(size: SharedMetrics.caption - 1, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(tint.opacity(isSelected ? 0.6 : 0.34), in: shape)
                .overlay(shape.strokeBorder(tint.opacity(isSelected ? 1 : 0.6), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(bar.entry.label), \(bar.entry.outcome.title), \(bar.entry.dateRangeText())")
        .accessibilityLabel("\(bar.entry.label), \(bar.entry.outcome.title), \(bar.entry.dateRangeText())")
    }
}

/// One entry in the list, with the jumps to its Space and agenda item.
struct CalendarEntryRow: View {
    let entry: CalendarEntry
    /// Nil when the Space is closed.
    let onOpenSpace: (() -> Void)?
    /// Nil when there is no open agenda item.
    let onOpenAgendaItem: (() -> Void)?
    let onSetOutcome: (SpaceOutcome) -> Void
    let onRemove: () -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: entry.outcome.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.color(for: entry.outcome))
                Text(entry.label)
                    .font(.system(size: SharedMetrics.body + 0.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Menu {
                    ForEach(SpaceOutcome.allCases.filter { $0 != entry.outcome }) { outcome in
                        Button { onSetOutcome(outcome) } label: { Label("Mark as \(outcome.title)", systemImage: outcome.symbolName) }
                    }
                    Divider()
                    Button("Remove from Calendar", systemImage: "trash", role: .destructive, action: onRemove)
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(palette.inkTertiary)
                        .frame(width: SharedMetrics.touchHeight, height: SharedMetrics.touchHeight)
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Change \(entry.label)")
            }
            Text("\(entry.outcome.title), \(entry.dateRangeText())")
                .font(.system(size: SharedMetrics.caption))
                .foregroundStyle(palette.inkTertiary)
            HStack(spacing: 12) {
                if let onOpenSpace {
                    jump("Open Space", action: onOpenSpace)
                } else {
                    Text("This Space is closed")
                        .font(.system(size: SharedMetrics.caption))
                        .foregroundStyle(palette.inkTertiary)
                }
                if let onOpenAgendaItem { jump("Open Agenda Item", action: onOpenAgendaItem) }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
    }

    private func jump(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: SharedMetrics.caption, weight: .semibold))
                .foregroundStyle(palette.accent)
                .frame(minHeight: SharedMetrics.touchHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
