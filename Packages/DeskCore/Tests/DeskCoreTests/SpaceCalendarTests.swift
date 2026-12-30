import Foundation
import Testing
@testable import DeskCore

/// The calendar that settling writes (JND-145): how a month is laid out, and what one open calendar loads
/// and shows.
@Suite("Space calendar (JND-145)")
@MainActor
struct SpaceCalendarTests {
    /// Weeks start on Monday, in a time zone that is not UTC.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Mazatlan")!
        calendar.locale = Locale(identifier: "en_GB")
        calendar.firstWeekday = 2
        return calendar
    }()

    static func date(_ day: Int, _ month: Int = 12, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    static func entry(_ id: String, _ from: Date, _ to: Date, outcome: SpaceOutcome = .finished, agendaItemId: String? = nil, local: Bool = false) -> CalendarEntry {
        CalendarEntry(
            id: id, workspaceId: "w-\(id)", spaceKey: id, label: id.uppercased(), outcome: outcome,
            startAt: from.formatted(.iso8601), endAt: to.formatted(.iso8601), agendaItemId: agendaItemId, local: local
        )
    }

    static func layout(_ entries: [CalendarEntry], maxLanes: Int = 4) -> CalendarMonthLayout {
        .make(month: CalendarMonth(year: 2026, month: 12), entries: entries, maxLanes: maxLanes, today: date(16), calendar: calendar)
    }

    // MARK: - Layout

    @Test("A month is whole weeks, and marks today and the days of other months")
    func month() {
        let layout = Self.layout([])
        #expect(layout.weeks.map { $0.days.first?.number } == [30, 7, 14, 21, 28])
        #expect(layout.weeks.allSatisfy { $0.days.count == 7 && $0.bars.isEmpty })
        #expect(layout.weeks[0].days[0].isInMonth == false && layout.weeks[0].days[1].isInMonth)
        #expect(layout.weeks.flatMap(\.days).filter(\.isToday).map(\.number) == [16])
    }

    @Test("An entry over a weekend gets one bar in each week, on the days where the person is")
    func barsAcrossWeeks() throws {
        // 23:00 on the 11th is already the 12th in UTC.
        let layout = Self.layout([Self.entry("a", Self.date(11, hour: 23), Self.date(15))])
        let first = try #require(layout.weeks[1].bars.first)
        let second = try #require(layout.weeks[2].bars.first)
        #expect(first.startColumn == 4 && first.endColumn == 6)
        #expect(first.continuesAfter && !first.continuesBefore)
        #expect(second.startColumn == 0 && second.endColumn == 1)
        #expect(second.continuesBefore && !second.continuesAfter)
        #expect(layout.weeks[3].bars.isEmpty)
    }

    @Test("Entries on the same days stand below each other, and the ones that do not fit are counted")
    func lanes() {
        let layout = Self.layout([
            Self.entry("a", Self.date(7), Self.date(9)),
            Self.entry("b", Self.date(8), Self.date(8)),
            Self.entry("c", Self.date(8), Self.date(10)),
            Self.entry("d", Self.date(10), Self.date(11)),
        ], maxLanes: 2)
        let week = layout.weeks[1]
        #expect(week.bars.map { "\($0.entry.id)\($0.lane)" } == ["a0", "c1", "d0"])
        #expect(week.days.map(\.hiddenCount) == [0, 1, 0, 0, 0, 0, 0])
    }

    @Test("Broken and reversed dates cost no more than their own bar")
    func oddDates() {
        let broken = CalendarEntry(id: "x", workspaceId: "w", spaceKey: "x", label: "X", outcome: .paused, startAt: "soon", endAt: "later")
        let layout = Self.layout([broken, Self.entry("r", Self.date(9), Self.date(8))])
        #expect(layout.weeks.flatMap(\.bars).map(\.entry.id) == ["r"])
        #expect(broken.dateRangeText(calendar: Self.calendar).isEmpty)
        let locale = Locale(identifier: "en_GB")
        #expect(Self.entry("a", Self.date(8), Self.date(8)).dateRangeText(calendar: Self.calendar, locale: locale) == "8 Dec")
        #expect(Self.entry("a", Self.date(8), Self.date(10)).dateRangeText(calendar: Self.calendar, locale: locale) == "8 Dec to 10 Dec")
    }

    // MARK: - One open calendar

    /// A server that keeps `entries` and answers with those inside the asked range.
    private static func open(_ entries: [CalendarEntry]) async throws
        -> (model: SpaceCalendarModel, store: DeskStore, transport: MockHTTPTransport)
    {
        let transport = MockHTTPTransport()
        let store = try await SpaceInboxTests.store(SpaceInboxTests.fleet(SpaceInboxTests.inbox()), transport: transport)
        transport.handler = { request in
            guard request.httpMethod == "GET" else { return (Data(#"{"ok":true}"#.utf8), 200) }
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let from = query.first { $0.name == "from" }?.value ?? "", to = query.first { $0.name == "to" }?.value ?? ""
            return (try answer(entries.filter { $0.startAt < to && $0.endAt >= from }), 200)
        }
        return (SpaceCalendarModel(store: store, calendar: calendar, now: { date(16) }), store, transport)
    }

    /// The server's answer that lists `entries`.
    nonisolated private static func answer(_ entries: [CalendarEntry]) throws -> Data {
        let list = try JSONEncoder().encode(entries)
        return Data(#"{"ok":true,"revision":1,"truncated":false,"entries":\#(String(decoding: list, as: UTF8.self))}"#.utf8)
    }

    @Test("Loads the month on screen, and lists it, one day, or one entry")
    func browsing() async throws {
        let (model, _, _) = try await Self.open([
            Self.entry("a", Self.date(7), Self.date(9)),
            Self.entry("b", Self.date(15), Self.date(16)),
            Self.entry("n", Self.date(10, 11), Self.date(12, 11)),
        ])
        await model.load()
        #expect(model.listedEntries.map(\.id) == ["b", "a"] && !model.isLoading)
        model.select(.day(Self.date(8)))
        #expect(model.listedEntries.map(\.id) == ["a"])
        model.select(.entry("b"))
        #expect(model.listedEntries.map(\.id) == ["b"])
        model.select(.entry("b"))
        #expect(model.listedEntries.count == 2)

        await model.showMonth(offset: -1)
        #expect(model.monthTitle.contains("2026"))
        #expect(model.month == CalendarMonth(year: 2026, month: 11) && model.listedEntries.map(\.id) == ["n"])
        await model.showToday()
        #expect(model.selection == .day(Self.calendar.startOfDay(for: Self.date(16))))
        #expect(model.listedEntries.map(\.id) == ["b"])
    }

    @Test("A failed load keeps what is there and says so")
    func failedLoad() async throws {
        let (model, store, transport) = try await Self.open([Self.entry("a", Self.date(7), Self.date(9))])
        await model.load()
        transport.handler = { _ in (Data(), 500) }
        await model.load()
        #expect(model.loadFailed && model.listedEntries.map(\.id) == ["a"])
        #expect(store.toast == nil)
    }

    @Test("A lock empties the calendar at once, and the view loads what may still be seen")
    func privateEntries() async throws {
        // All in the month on screen, so one answer serves every load, and the last one can be held back.
        let answer = try Self.answer([
            Self.entry("alpha", Self.date(7), Self.date(9)),
            Self.entry("secret", Self.date(8), Self.date(9), local: true),
            Self.entry("beta", Self.date(8), Self.date(9)),
        ])
        let transport = HeldTransport()
        transport.setAnswer(answer, for: "/api/calendar")
        let store = try await SpaceInboxTests.store(SpaceInboxTests.fleet(SpaceInboxTests.inbox()), transport: transport)
        let model = SpaceCalendarModel(store: store, calendar: Self.calendar, now: { Self.date(16) })
        store.installLocalUnlockForTesting()
        store.handleSnapshotEvent(.snapshot(SpaceInboxTests.fleet(SpaceInboxTests.inbox(), alphaLocal: true, locks: true, generatedAt: 1_100)))
        await model.load()
        #expect(model.entries.count == 3)
        let key = model.reloadKey
        model.select(.entry("secret"))
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        #expect(model.entries.isEmpty && model.selection == nil && model.reloadKey != key)
        await model.load()
        #expect(!model.loadFailed && !model.entries.isEmpty, "a locked device still has a calendar")
        store.handleSnapshotEvent(.snapshot(SpaceInboxTests.fleet(SpaceInboxTests.inbox(), alphaLocal: true, locks: true, generatedAt: 1_200)))
        store.setPairedForTesting(false)
        await model.load()
        #expect(model.entries.map(\.id) == ["beta"], "whatever the server sends")
        store.setPairedForTesting(true)

        // An answer from before a lock is dropped.
        transport.holdNext("/api/calendar")
        let late = Task { await model.load() }
        try #require(await transport.waitForHeld("/api/calendar", timeout: .seconds(60)))
        #expect(model.isLoading)
        model.dropPrivateContent()
        transport.release("/api/calendar", with: (answer, 200))
        await late.value
        #expect(model.entries.isEmpty && !model.isLoading)
        await store.snapshotStream.stop()
    }

    @Test("An entry can get another outcome or be removed, and leads to its live Space only")
    func entryActions() async throws {
        let (model, store, transport) = try await Self.open([])
        let entry = CalendarEntry(
            id: "e1", workspaceId: "w-alpha", spaceKey: "alpha", label: "ALPHA", outcome: .finished,
            startAt: Self.date(7).formatted(.iso8601), endAt: Self.date(8).formatted(.iso8601), local: false
        )
        await model.setOutcome(.dropped, of: entry)
        await model.remove(entry)
        #expect(SpaceInboxTests.requests(transport, "/api/calendar/e1") == [#"PATCH {"outcome":"dropped"}"#, "DELETE "])
        #expect(model.liveSpace(of: entry)?.spaceKey == "alpha")
        // Herdr gave the id to another Space since.
        let reused = CalendarEntry(id: "e2", workspaceId: "w-alpha", spaceKey: "old", label: "OLD", outcome: .finished, startAt: "", endAt: "")
        #expect(model.liveSpace(of: reused) == nil)
        #expect(store.toast == nil)
    }
}
