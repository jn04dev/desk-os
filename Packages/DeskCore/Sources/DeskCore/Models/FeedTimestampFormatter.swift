import Foundation
import os

/// Pure-Foundation formatter for concise local message timestamps in Desk Feed.
///
/// Formats today's timestamps as `HH:mm` (e.g. `19:49`), yesterday's as `Yesterday HH:mm`,
/// older same-year timestamps as `d MMM HH:mm` (e.g. `28 Nov 18:40`), and prior-year
/// timestamps as `d MMM yyyy HH:mm` (e.g. `28 Nov 2025 18:40`). Uses `Calendar` date
/// components directly to avoid per-render `DateFormatter` allocations.
///
/// Rows call this on every render, so both halves are cached (JND-113, A-09): parsed ISO strings in a
/// bounded thread-safe table, and the configured `Calendar` plus its month symbols per time zone and
/// locale. Output is identical to building them per call.
public enum FeedTimestampFormatter {
    /// Upper bound on cached parse results; the table is cleared when full (a feed holds 150 items).
    static let parseCacheCapacity = 4_096

    private static let parseCache = OSAllocatedUnfairLock(initialState: [String: Date?]())

    private struct CalendarContext: Sendable {
        let timeZone: TimeZone
        let locale: Locale
        let calendar: Calendar
        let shortMonthSymbols: [String]
    }

    private static let calendarCache = OSAllocatedUnfairLock<CalendarContext?>(initialState: nil)

    private static func calendarContext(timeZone: TimeZone, locale: Locale) -> CalendarContext {
        if let cached = calendarCache.withLock({ $0 }), cached.timeZone == timeZone, cached.locale == locale {
            return cached
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        let context = CalendarContext(
            timeZone: timeZone,
            locale: locale,
            calendar: calendar,
            shortMonthSymbols: calendar.shortMonthSymbols
        )
        calendarCache.withLock { $0 = context }
        return context
    }

    private static func twoDigits(_ value: Int) -> String {
        (value >= 0 && value < 10) ? "0\(value)" : "\(value)"
    }

    private static let fallbackShortMonths = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    /// Parses an ISO-8601 timestamp string emitted by `desk-v2` (both fractional-second
    /// and whole-second forms, UTC `Z` or numeric offsets). Returns `nil` for empty or
    /// malformed strings.
    public static func parseISO(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        if let cached = parseCache.withLock({ $0[raw] }) {
            return cached
        }
        let parsed = OptimisticFeedSendReconciler.parseTimestamp(raw)?.date
        parseCache.withLock { cache in
            if cache.count >= parseCacheCapacity {
                cache.removeAll(keepingCapacity: true)
            }
            cache[raw] = parsed
        }
        return parsed
    }

    /// Formats a parsed `Date` into a concise local timestamp string relative to `now`.
    public static func format(
        date: Date,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> String {
        let context = calendarContext(timeZone: timeZone, locale: locale)
        let calendar = context.calendar

        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let clock = twoDigits(hour) + ":" + twoDigits(minute)

        if calendar.isDate(date, inSameDayAs: now) {
            return clock
        }

        let startOfToday = calendar.startOfDay(for: now)
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday),
           calendar.isDate(date, inSameDayAs: yesterday)
        {
            return "Yesterday \(clock)"
        }

        let day = comps.day ?? 1
        let monthIndex = (comps.month ?? 1) - 1
        let monthSymbol = shortMonthSymbol(at: monthIndex, symbols: context.shortMonthSymbols)
        let dateYear = comps.year ?? 0
        let nowYear = calendar.component(.year, from: now)

        if dateYear == nowYear {
            return "\(day) \(monthSymbol) \(clock)"
        }
        return "\(day) \(monthSymbol) \(dateYear) \(clock)"
    }

    /// Parses an ISO-8601 string and formats it into a concise local timestamp relative to `now`.
    public static func format(
        isoString: String?,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> String? {
        guard let date = parseISO(isoString) else { return nil }
        return format(date: date, now: now, timeZone: timeZone, locale: locale)
    }

    /// Formats the latest valid timestamp from a grouped `.activity` run.
    public static func format(
        activityGroup: FeedActivityGroup,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> String? {
        for item in activityGroup.items.reversed() {
            if let date = parseISO(item.at) {
                return format(date: date, now: now, timeZone: timeZone, locale: locale)
            }
        }
        return nil
    }

    /// Formats a full local date+time string including seconds for desktop hover tooltips.
    public static func formatDetailed(
        date: Date,
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> String {
        let context = calendarContext(timeZone: timeZone, locale: locale)
        let calendar = context.calendar

        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = comps.day ?? 1
        let monthSymbol = shortMonthSymbol(at: (comps.month ?? 1) - 1, symbols: context.shortMonthSymbols)
        let year = comps.year ?? 0
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        return String(format: "%d %@ %04d, %02d:%02d:%02d", day, monthSymbol, year, hour, minute, second)
    }

    /// Parses an ISO-8601 string and formats a full local date+time tooltip string.
    public static func formatDetailed(
        isoString: String?,
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> String? {
        guard let date = parseISO(isoString) else { return nil }
        return formatDetailed(date: date, timeZone: timeZone, locale: locale)
    }

    /// Formats a full local date+time tooltip string for a grouped `.activity` run.
    public static func formatDetailed(
        activityGroup: FeedActivityGroup,
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> String? {
        for item in activityGroup.items.reversed() {
            if let date = parseISO(item.at) {
                return formatDetailed(date: date, timeZone: timeZone, locale: locale)
            }
        }
        return nil
    }

    private static func shortMonthSymbol(at index: Int, symbols: [String]) -> String {
        let raw: String
        if index >= 0 && index < symbols.count {
            raw = symbols[index]
        } else if index >= 0 && index < fallbackShortMonths.count {
            raw = fallbackShortMonths[index]
        } else {
            raw = "Jan"
        }
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return cleaned.isEmpty ? "Jan" : cleaned
    }
}
