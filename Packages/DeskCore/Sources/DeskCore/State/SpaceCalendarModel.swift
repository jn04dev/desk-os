import Foundation
import Observation

/// One open calendar (JND-145): the month on screen, its entries, and what the person picked in it.
@MainActor
@Observable
public final class SpaceCalendarModel: PrivateContentHolder {
    public private(set) var month: CalendarMonth
    public private(set) var isLoading = false
    /// The entries are missing or old, because the last load did not work.
    public private(set) var loadFailed = false
    /// The server has more entries in this month than one answer holds.
    public private(set) var isTruncated = false
    /// What the list below the month is limited to. Nil shows the whole month.
    public private(set) var selection: Selection?

    public enum Selection: Hashable, Sendable {
        case day(Date)
        case entry(String)
    }

    public private(set) var entries: [CalendarEntry] = []
    @ObservationIgnored private let store: DeskStore
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var loadCount = 0

    public init(store: DeskStore, calendar: Calendar = .current, now: @escaping () -> Date = { Date() }) {
        self.store = store
        self.calendar = calendar
        self.now = now
        month = CalendarMonth(containing: now(), calendar: calendar)
        store.registerPrivateContentHolder(self)
    }

    /// A lock empties the calendar at once, and an answer that is still on its way is dropped. The next load
    /// brings what the server lets a locked device see.
    func dropPrivateContent() {
        entries = []
        selection = nil
        loadCount += 1
        isLoading = false
    }

    /// The view loads again when this changes: a Space was settled, or a lock emptied the calendar.
    public var reloadKey: [Double] { [store.chrome.calendarRevision, Double(store.privateContentRevision)] }

    public func layout(maxLanes: Int) -> CalendarMonthLayout {
        .make(month: month, entries: entries, maxLanes: maxLanes, today: now(), calendar: calendar)
    }

    /// Entries on the picked day, or of the whole month. The newest first.
    public var listedEntries: [CalendarEntry] {
        let shown: [CalendarEntry]
        switch selection {
        case .day(let day):
            shown = entries.filter { $0.covers(day, calendar: calendar) }
        case .entry(let id):
            shown = entries.filter { $0.id == id }
        case nil:
            let start = month.start(calendar: calendar)
            let end = month.adding(months: 1, calendar: calendar).start(calendar: calendar)
            shown = entries.filter { ($0.startDate ?? .distantFuture) < end && ($0.endDate ?? .distantPast) >= start }
        }
        return shown.sorted { ($0.endAt, $0.id) > ($1.endAt, $1.id) }
    }

    public var monthTitle: String {
        let style = Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar, timeZone: calendar.timeZone)
        return month.start(calendar: calendar).formatted(style.month(.wide).year())
    }

    /// The same choice again takes it back.
    public func select(_ next: Selection) {
        selection = selection == next ? nil : next
    }

    public func showMonth(offset: Int) async {
        month = month.adding(months: offset, calendar: calendar)
        selection = nil
        entries = []
        await load()
    }

    public func showToday() async {
        let today = now()
        let current = CalendarMonth(containing: today, calendar: calendar)
        if month != current {
            month = current
            entries = []
            await load()
        }
        selection = .day(calendar.startOfDay(for: today))
    }

    /// Loads the month on screen. Call it again when `reloadKey` changes.
    public func load() async {
        loadCount += 1
        let ticket = loadCount
        isLoading = true
        let range = CalendarMonthLayout.visibleRange(of: month, calendar: calendar)
        let answer = await store.loadCalendar(range)
        // The person moved on to another month, or a newer load is on its way.
        guard ticket == loadCount else { return }
        isLoading = false
        loadFailed = answer == nil
        if let answer {
            entries = store.visible(answer.entries)
            isTruncated = answer.truncated
        }
    }

    public func setOutcome(_ outcome: SpaceOutcome, of entry: CalendarEntry) async {
        if await store.setCalendarOutcome(outcome, of: entry) { await load() }
    }

    public func remove(_ entry: CalendarEntry) async {
        if await store.removeCalendarEntry(entry) { await load() }
    }

    /// The live Space of an entry, or nil when it is closed. An id can belong to another Space by now.
    public func liveSpace(of entry: CalendarEntry) -> Space? {
        store.snapshot.spaces.first { $0.workspaceId == entry.workspaceId && $0.spaceKey == entry.spaceKey }
            ?? store.snapshot.spaces.first { $0.workspaceId == entry.workspaceId && $0.label == entry.label }
    }

    /// The open agenda item of an entry, while the agenda still lists it.
    public func agendaItem(of entry: CalendarEntry) -> ReviewQueueItem? {
        guard let id = entry.agendaItemId else { return nil }
        return store.chrome.agenda.reviewItems.first { $0.id == id }
    }
}

extension DeskStore {
    /// The server hides these already. This holds the app to it as well, as for every other private content.
    func visible(_ entries: [CalendarEntry]) -> [CalendarEntry] {
        guard !canAccessLocalSpaces else { return entries }
        let privateIds = Set(snapshot.spaces.lazy.filter(\.isPrivateLocal).map(\.workspaceId))
        return entries.filter { !$0.local && !privateIds.contains($0.workspaceId) }
    }

    func loadCalendar(_ range: DateInterval) async -> CalendarResponse? {
        await ask(isPrivate: false, failure: nil) { pairing in
            try await self.api.fetchCalendar(range, expectedPairingGeneration: pairing)
        }
    }

    func setCalendarOutcome(_ outcome: SpaceOutcome, of entry: CalendarEntry) async -> Bool {
        await ask(isPrivate: entry.local, failure: "Could not change this entry.") { pairing in
            try await self.api.setCalendarOutcome(id: entry.id, outcome: outcome, expectedPairingGeneration: pairing)
        } != nil
    }

    func removeCalendarEntry(_ entry: CalendarEntry) async -> Bool {
        await ask(isPrivate: entry.local, failure: "Could not remove this entry.") { pairing in
            try await self.api.removeCalendarEntry(id: entry.id, expectedPairingGeneration: pairing)
        } != nil
    }
}
