import Foundation

/// One month of a calendar.
public struct CalendarMonth: Hashable, Sendable {
    public let year: Int
    public let month: Int

    public init(year: Int, month: Int) {
        self.year = year
        self.month = month
    }

    public init(containing date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month], from: date)
        self.init(year: parts.year ?? 1970, month: parts.month ?? 1)
    }

    public func start(calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? .distantPast
    }

    public func adding(months: Int, calendar: Calendar = .current) -> CalendarMonth {
        let date = calendar.date(byAdding: .month, value: months, to: start(calendar: calendar))
        return date.map { CalendarMonth(containing: $0, calendar: calendar) } ?? self
    }
}

/// A month as rows of weeks, with every calendar entry as a coloured bar over the days it lasted
/// (JND-145). An entry that crosses a week gets one bar in each row.
public struct CalendarMonthLayout: Equatable, Sendable {
    public struct Day: Equatable, Sendable, Identifiable {
        public let date: Date
        public let number: Int
        public let isInMonth: Bool
        public let isToday: Bool
        /// Entries on this day that found no free lane.
        public let hiddenCount: Int
        public var id: Date { date }
    }

    public struct Bar: Equatable, Sendable, Identifiable {
        public let entry: CalendarEntry
        /// From the top of the week row.
        public let lane: Int
        /// First and last day column, 0 to 6.
        public let startColumn: Int
        public let endColumn: Int
        public let continuesBefore: Bool
        public let continuesAfter: Bool
        public var id: String { entry.id }
        public var columnCount: Int { endColumn - startColumn + 1 }
    }

    public struct Week: Equatable, Sendable, Identifiable {
        public let days: [Day]
        public let bars: [Bar]
        public var id: Date { days[0].date }
    }

    public let weeks: [Week]

    /// The days on screen, the edges of the neighbouring months included. The end is not in it.
    public static func visibleRange(of month: CalendarMonth, calendar: Calendar = .current) -> DateInterval {
        let start = month.start(calendar: calendar)
        let next = month.adding(months: 1, calendar: calendar).start(calendar: calendar)
        let gridStart = calendar.dateInterval(of: .weekOfYear, for: start)?.start ?? start
        let lastDay = calendar.date(byAdding: .day, value: -1, to: next) ?? next
        let gridEnd = calendar.dateInterval(of: .weekOfYear, for: lastDay)?.end ?? next
        return DateInterval(start: gridStart, end: max(gridStart, gridEnd))
    }

    public static func make(
        month: CalendarMonth,
        entries: [CalendarEntry],
        maxLanes: Int = 4,
        today: Date = Date(),
        calendar: Calendar = .current
    ) -> CalendarMonthLayout {
        let range = visibleRange(of: month, calendar: calendar)
        let spans: [(entry: CalendarEntry, first: Date, last: Date)] = entries.compactMap { entry in
            guard let start = entry.startDate, let end = entry.endDate else { return nil }
            let first = calendar.startOfDay(for: min(start, end))
            return (entry, first, max(first, calendar.startOfDay(for: end)))
        }
        // The same order in every week, and long bars on top, so a bar rarely changes its lane.
        .sorted { ($0.first, -$0.last.timeIntervalSince1970, $0.entry.id) < ($1.first, -$1.last.timeIntervalSince1970, $1.entry.id) }

        var weeks: [Week] = []
        var weekStart = range.start
        while weekStart < range.end {
            let dates = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: weekStart) }
            guard dates.count == 7, let next = calendar.date(byAdding: .day, value: 7, to: weekStart), next > weekStart else { break }
            var lanes: [Set<Int>] = []
            var bars: [Bar] = []
            var hidden = Array(repeating: 0, count: 7)
            for span in spans where span.first < next && span.last >= weekStart {
                let startColumn = dates.lastIndex { $0 <= span.first } ?? 0
                let endColumn = dates.lastIndex { $0 <= span.last } ?? 6
                let columns = Set(startColumn...endColumn)
                let free = lanes.firstIndex { $0.isDisjoint(with: columns) } ?? lanes.count
                guard free < maxLanes else {
                    for column in columns { hidden[column] += 1 }
                    continue
                }
                if free == lanes.count { lanes.append([]) }
                lanes[free].formUnion(columns)
                bars.append(Bar(
                    entry: span.entry,
                    lane: free,
                    startColumn: startColumn,
                    endColumn: endColumn,
                    continuesBefore: span.first < weekStart,
                    continuesAfter: span.last >= next
                ))
            }
            weeks.append(Week(
                days: dates.enumerated().map { column, date in
                    Day(
                        date: date,
                        number: calendar.component(.day, from: date),
                        isInMonth: CalendarMonth(containing: date, calendar: calendar) == month,
                        isToday: calendar.isDate(date, inSameDayAs: today),
                        hiddenCount: hidden[column]
                    )
                },
                bars: bars
            ))
            weekStart = next
        }
        return CalendarMonthLayout(weeks: weeks)
    }
}

public extension CalendarEntry {
    var startDate: Date? { SpaceAttentionEvaluator.parseTimestamp(startAt) }
    var endDate: Date? { SpaceAttentionEvaluator.parseTimestamp(endAt) }

    /// Whether any part of the entry lies on the day of `date`.
    func covers(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard let startDate, let endDate else { return false }
        let day = calendar.startOfDay(for: date)
        return calendar.startOfDay(for: startDate) <= day && calendar.startOfDay(for: endDate) >= day
    }

    /// `12 Dec` or `12 Dec to 15 Dec`.
    func dateRangeText(calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let startDate, let endDate else { return "" }
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .day().month(.abbreviated)
        let start = startDate.formatted(style)
        return calendar.isDate(startDate, inSameDayAs: endDate) ? start : "\(start) to \(endDate.formatted(style))"
    }
}
