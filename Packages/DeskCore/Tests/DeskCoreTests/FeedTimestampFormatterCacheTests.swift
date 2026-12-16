import Foundation
import Testing
@testable import DeskCore

/// JND-113 A-09: the cached ISO parse and Calendar must give exactly what the uncached code gave.
@Suite("FeedTimestampFormatter caches keep output identical (JND-113 A-09)")
struct FeedTimestampFormatterCacheTests {
    /// The formatter as it was before A-09, kept here as the reference.
    enum Reference {
        static let fallbackShortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

        static func parseISO(_ raw: String?) -> Date? {
            guard let raw else { return nil }
            return OptimisticFeedSendReconciler.parseTimestamp(raw)?.date
        }

        static func format(date: Date, now: Date, timeZone: TimeZone, locale: Locale) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            calendar.locale = locale
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let clock = String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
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
            let monthSymbol = shortMonthSymbol(at: (comps.month ?? 1) - 1, calendar: calendar)
            let dateYear = comps.year ?? 0
            if dateYear == calendar.component(.year, from: now) {
                return "\(day) \(monthSymbol) \(clock)"
            }
            return "\(day) \(monthSymbol) \(dateYear) \(clock)"
        }

        static func formatDetailed(date: Date, timeZone: TimeZone, locale: Locale) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            calendar.locale = locale
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            let monthSymbol = shortMonthSymbol(at: (comps.month ?? 1) - 1, calendar: calendar)
            return String(
                format: "%d %@ %04d, %02d:%02d:%02d",
                comps.day ?? 1, monthSymbol, comps.year ?? 0, comps.hour ?? 0, comps.minute ?? 0, comps.second ?? 0
            )
        }

        static func shortMonthSymbol(at index: Int, calendar: Calendar) -> String {
            let symbols = calendar.shortMonthSymbols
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

    static let stamps: [String?] = [
        "2026-12-16T10:05:09.123Z",
        "2026-12-16T00:00:00Z",
        "2026-12-15T23:59:59.999Z",
        "2026-12-14T12:30:00+05:30",
        "2026-11-28T18:40:00-08:00",
        "2026-01-01T00:00:00Z",
        "2025-11-28T18:40:12.5Z",
        "2024-02-29T07:07:07Z",
        "",
        "not a date",
        "2026-13-40T99:99:99Z",
        nil,
    ]

    static let zones: [TimeZone] = [
        TimeZone(identifier: "UTC")!,
        TimeZone(identifier: "Europe/London")!,
        TimeZone(identifier: "America/Los_Angeles")!,
        TimeZone(identifier: "Asia/Kolkata")!,
        TimeZone(identifier: "Pacific/Kiritimati")!,
    ]

    static let locales: [Locale] = [
        Locale(identifier: "en_GB"),
        Locale(identifier: "en_US"),
        Locale(identifier: "fr_FR"),
        Locale(identifier: "es_ES"),
        Locale(identifier: "ja_JP"),
    ]

    static let nows: [Date] = [
        Date(timeIntervalSince1970: 1_797_400_000), // 2026-12-16
        Date(timeIntervalSince1970: 1_767_225_600), // 2026-01-01T00:00Z
        Date(timeIntervalSince1970: 1_798_761_599), // 2026-12-31T23:59:59Z
    ]

    @Test("Parse and format output equal the uncached reference across zones, locales and dates, twice")
    func outputMatchesReference() {
        for pass in 0..<2 {
            for zone in Self.zones {
                for locale in Self.locales {
                    for now in Self.nows {
                        for raw in Self.stamps {
                            let expectedDate = Reference.parseISO(raw)
                            #expect(FeedTimestampFormatter.parseISO(raw) == expectedDate, "pass \(pass) \(raw ?? "nil")")
                            let expected = expectedDate.map { Reference.format(date: $0, now: now, timeZone: zone, locale: locale) }
                            let actual = FeedTimestampFormatter.format(isoString: raw, now: now, timeZone: zone, locale: locale)
                            #expect(actual == expected, "pass \(pass) \(raw ?? "nil") \(zone.identifier) \(locale.identifier)")
                            let expectedDetailed = expectedDate.map { Reference.formatDetailed(date: $0, timeZone: zone, locale: locale) }
                            let actualDetailed = FeedTimestampFormatter.formatDetailed(isoString: raw, timeZone: zone, locale: locale)
                            #expect(actualDetailed == expectedDetailed, "pass \(pass) \(raw ?? "nil") \(zone.identifier) \(locale.identifier)")
                        }
                    }
                }
            }
        }
    }

    @Test("The caches are safe to use from many threads at once")
    func concurrentUseIsSafe() async {
        let zone = TimeZone(identifier: "Europe/London")!
        let now = Self.nows[0]
        await withTaskGroup(of: Bool.self) { group in
            for worker in 0..<16 {
                group.addTask {
                    let locale = Self.locales[worker % Self.locales.count]
                    var ok = true
                    for n in 0..<300 {
                        let raw = String(format: "2026-12-%02dT10:%02d:%02d.123Z", 10 + n % 6, n % 60, worker % 60)
                        let expected = Reference.parseISO(raw).map { Reference.format(date: $0, now: now, timeZone: zone, locale: locale) }
                        ok = ok && FeedTimestampFormatter.format(isoString: raw, now: now, timeZone: zone, locale: locale) == expected
                    }
                    return ok
                }
            }
            for await ok in group {
                #expect(ok)
            }
        }
    }
}
