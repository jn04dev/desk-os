import Foundation
import Testing
@testable import DeskCore

@Suite("FeedTimestampFormatter")
struct FeedTimestampFormatterTests {
    private let mst = TimeZone(secondsFromGMT: -7 * 3600)!
    private let posix = Locale(identifier: "en_US_POSIX")

    @Test("Formats same-day whole-second and fractional-second ISO timestamps as HH:mm in local time")
    func formatsTodayTimestamps() throws {
        // 2026-11-29 20:05:00 MST == 2026-11-30T03:05:00Z
        let now = try #require(FeedTimestampFormatter.parseISO("2026-11-30T03:05:00Z"))

        let wholeSec = FeedTimestampFormatter.format(
            isoString: "2026-11-30T02:49:08Z",
            now: now,
            timeZone: mst,
            locale: posix
        )
        #expect(wholeSec == "19:49")

        let fracSec = FeedTimestampFormatter.format(
            isoString: "2026-11-30T02:32:58.053Z",
            now: now,
            timeZone: mst,
            locale: posix
        )
        #expect(fracSec == "19:32")

        // Single-digit hour and minute are zero-padded: 2026-11-29 08:05 MST == 2026-11-29T15:05:00Z
        let morning = FeedTimestampFormatter.format(
            isoString: "2026-11-29T15:05:00.999Z",
            now: now,
            timeZone: mst,
            locale: posix
        )
        #expect(morning == "08:05")
    }

    @Test("Handles numeric timezone offsets and sub-millisecond fractional digits")
    func parsesOffsetsAndSubMilliseconds() throws {
        let now = try #require(FeedTimestampFormatter.parseISO("2026-11-29T20:05:00-07:00"))

        let offsetWhole = FeedTimestampFormatter.format(
            isoString: "2026-11-29T19:49:12-07:00",
            now: now,
            timeZone: mst,
            locale: posix
        )
        #expect(offsetWhole == "19:49")

        let offsetFrac = FeedTimestampFormatter.format(
            isoString: "2026-11-30T03:49:12.123456+01:00",
            now: now,
            timeZone: mst,
            locale: posix
        )
        #expect(offsetFrac == "19:49")
    }

    @Test("Formats yesterday timestamps as 'Yesterday HH:mm'")
    func formatsYesterdayTimestamps() throws {
        // 2026-11-29 09:00 MST == 2026-11-29T16:00:00Z
        let now = try #require(FeedTimestampFormatter.parseISO("2026-11-29T16:00:00Z"))

        // 2026-11-28 18:40 MST == 2026-11-29T01:40:00Z (note: UTC date is 29th, local MST date is 28th = Yesterday!)
        let yesterdayEvening = FeedTimestampFormatter.format(
            isoString: "2026-11-29T01:40:00Z",
            now: now,
            timeZone: mst,
            locale: posix
        )
        #expect(yesterdayEvening == "Yesterday 18:40")
    }

    @Test("Formats older same-year timestamps as 'd MMM HH:mm' and prior-year with year")
    func formatsOlderDatesAndPriorYear() throws {
        // 2026-11-30 10:00 MST == 2026-11-30T17:00:00Z
        let now = try #require(FeedTimestampFormatter.parseISO("2026-11-30T17:00:00Z"))

        // 2026-11-28 18:40 MST == 2026-11-29T01:40:00Z (2 days ago, same year)
        let twoDaysAgo = FeedTimestampFormatter.format(
            isoString: "2026-11-29T01:40:00.250Z",
            now: now,
            timeZone: mst,
            locale: posix
        )
        #expect(twoDaysAgo == "28 Nov 18:40")

        // Prior year: 2025-11-28 18:40 MST == 2025-11-29T01:40:00Z
        let priorYear = FeedTimestampFormatter.format(
            isoString: "2025-11-29T01:40:00Z",
            now: now,
            timeZone: mst,
            locale: posix
        )
        #expect(priorYear == "28 Nov 2025 18:40")
    }

    @Test("Handles year boundary where yesterday is Dec 31 of prior year")
    func handlesNewYearYesterdayBoundary() throws {
        // 2027-01-01 08:00 MST == 2027-01-01T15:00:00Z
        let newYearsDay = try #require(FeedTimestampFormatter.parseISO("2027-01-01T15:00:00Z"))

        // 2026-12-31 23:55 MST == 2027-01-01T06:55:00Z
        let newYearsEve = FeedTimestampFormatter.format(
            isoString: "2027-01-01T06:55:00Z",
            now: newYearsDay,
            timeZone: mst,
            locale: posix
        )
        #expect(newYearsEve == "Yesterday 23:55")

        // 2026-12-30 14:20 MST == 2026-12-30T21:20:00Z (two days ago, prior year)
        let dec30 = FeedTimestampFormatter.format(
            isoString: "2026-12-30T21:20:00Z",
            now: newYearsDay,
            timeZone: mst,
            locale: posix
        )
        #expect(dec30 == "30 Dec 2026 14:20")
    }

    @Test("Formats optimistic send Date directly")
    func formatsDateDirectly() throws {
        let now = try #require(FeedTimestampFormatter.parseISO("2026-11-30T03:05:00Z"))
        let sentAt = try #require(FeedTimestampFormatter.parseISO("2026-11-30T03:04:12.400Z"))

        let formatted = FeedTimestampFormatter.format(
            date: sentAt,
            now: now,
            timeZone: mst,
            locale: posix
        )
        #expect(formatted == "20:04")
    }

    @Test("Returns nil for empty, whitespace, or invalid ISO strings")
    func rejectsMalformedTimestamps() {
        #expect(FeedTimestampFormatter.format(isoString: nil, timeZone: mst, locale: posix) == nil)
        #expect(FeedTimestampFormatter.format(isoString: "", timeZone: mst, locale: posix) == nil)
        #expect(FeedTimestampFormatter.format(isoString: "   ", timeZone: mst, locale: posix) == nil)
        #expect(FeedTimestampFormatter.format(isoString: "not-a-timestamp", timeZone: mst, locale: posix) == nil)
        #expect(FeedTimestampFormatter.formatDetailed(isoString: "bad", timeZone: mst, locale: posix) == nil)
    }

    @Test("Formats FeedActivityGroup using latest valid step timestamp with fallback")
    func formatsActivityGroupTimestamp() throws {
        let now = try #require(FeedTimestampFormatter.parseISO("2026-11-30T03:05:00Z"))
        let step1 = FeedItem(id: "a1", paneId: "p1", role: .activity, text: "Read file", at: "2026-11-30T02:10:08Z", local: false)
        let step2 = FeedItem(id: "a2", paneId: "p1", role: .activity, text: "Run tests", at: "2026-11-30T02:49:55.120Z", local: false)
        let step3Bad = FeedItem(id: "a3", paneId: "p1", role: .activity, text: "Done", at: "", local: false)

        let group = try #require(FeedActivityGroup(items: [step1, step2]))
        #expect(FeedTimestampFormatter.format(activityGroup: group, now: now, timeZone: mst, locale: posix) == "19:49")

        let fallbackGroup = try #require(FeedActivityGroup(items: [step1, step2, step3Bad]))
        #expect(FeedTimestampFormatter.format(activityGroup: fallbackGroup, now: now, timeZone: mst, locale: posix) == "19:49")

        let detailed = FeedTimestampFormatter.formatDetailed(activityGroup: group, timeZone: mst, locale: posix)
        #expect(detailed == "29 Nov 2026, 19:49:55")
    }
}
