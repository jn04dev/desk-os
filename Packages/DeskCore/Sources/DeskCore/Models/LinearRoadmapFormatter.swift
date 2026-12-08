import Foundation

// MARK: - Filters, Spans & Sorting Helpers for Linear Roadmap Lanes (100% Platform-Agnostic)

public enum LinearRoadmapScopeFilter: Hashable, Sendable {
    case myWork
    case allLinear
    case team(String)

    public var displayLabel: String {
        switch self {
        case .myWork: return "My Work"
        case .allLinear: return "All Linear"
        case .team(let key): return key
        }
    }
}

public enum LinearRoadmapStatusFilter: String, CaseIterable, Identifiable, Sendable {
    case active = "Active"
    case all = "All"
    case completed = "Completed"

    public var id: String { rawValue }
}

public struct LinearDateSpan: Equatable, Hashable, Sendable {
    public let start: Date
    public let end: Date
    public let isInferred: Bool
    public let isPoint: Bool

    public init(start: Date, end: Date, isInferred: Bool = false, isPoint: Bool = false) {
        if end < start {
            self.start = end
            self.end = start
        } else {
            self.start = start
            self.end = end
        }
        self.isInferred = isInferred
        self.isPoint = isPoint
    }
}

public struct LinearMilestoneMarker: Identifiable, Equatable, Hashable, Sendable {
    public let milestone: LinearMilestone
    public let date: Date?
    public let totalIssues: Int
    public let completedIssues: Int

    public var id: String { milestone.id }

    public init(milestone: LinearMilestone, date: Date?, totalIssues: Int, completedIssues: Int) {
        self.milestone = milestone
        self.date = date
        self.totalIssues = totalIssues
        self.completedIssues = completedIssues
    }
}

public struct LinearFilteredProject: Identifiable, Equatable, Sendable {
    public let project: LinearProject
    public let span: LinearDateSpan?
    public let milestones: [LinearMilestone]
    public let issuesByMilestoneId: [String: [LinearIssue]]
    public let ungroupedIssues: [LinearIssue]
    public let visibleIssues: [LinearIssue]
    public let milestoneMarkers: [LinearMilestoneMarker]

    public var id: String { project.id }

    public var completedIssueCount: Int {
        visibleIssues.filter { $0.stateCategory == .completed }.count
    }
}

public struct LinearRGBColor: Equatable, Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Thread-safe cached date formatters so sorting and rendering never allocate `DateFormatter`s per row.
private final class LinearDateFormatterCache: @unchecked Sendable {
    private let lock = NSLock()
    private let isoFractional: ISO8601DateFormatter
    private let isoPlain: ISO8601DateFormatter
    private var formatters: [String: DateFormatter] = [:]

    init() {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.isoFractional = frac

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        self.isoPlain = plain
    }

    func parseISO8601(_ text: String) -> Date? {
        lock.withLock {
            isoFractional.date(from: text) ?? isoPlain.date(from: text)
        }
    }

    func format(_ date: Date, pattern: String, calendar: Calendar) -> String {
        lock.withLock {
            let df: DateFormatter
            if let cached = formatters[pattern] {
                df = cached
            } else {
                let created = DateFormatter()
                created.calendar = calendar
                created.timeZone = calendar.timeZone
                created.locale = Locale(identifier: "en_US_POSIX")
                created.dateFormat = pattern
                formatters[pattern] = created
                df = created
            }
            return df.string(from: date)
        }
    }
}

public enum LinearRoadmapFormatter {
    private static let formatterCache = LinearDateFormatterCache()

    // MARK: - UTC Calendar & Deterministic Date Parsing

    public static let utcCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        cal.firstWeekday = 2 // Monday
        return cal
    }()

    /// Parses either a date-only `"YYYY-MM-DD"` string or an ISO-8601 timestamp (`2026-12-01T10:00:00.000Z`)
    /// into a UTC start-of-day `Date` so calendar dates never shift across local timezones.
    public static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Fast path: YYYY-MM-DD (exact 10 chars)
        if trimmed.count == 10, let ymd = parseYMD(trimmed) {
            return ymd
        }

        // ISO-8601 timestamp (with or without fractional seconds)
        if let iso = formatterCache.parseISO8601(trimmed) {
            return utcStartOfDay(for: iso)
        }

        // Fallback: prefix YYYY-MM-DD if present
        if trimmed.count > 10 {
            let prefix = String(trimmed.prefix(10))
            if let ymd = parseYMD(prefix) {
                return ymd
            }
        }
        return nil
    }

    private static func parseYMD(_ text: String) -> Date? {
        let parts = text.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day)
        else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = utcCalendar
        comps.timeZone = utcCalendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        guard let date = utcCalendar.date(from: comps) else { return nil }
        // Verify calendar did not roll over an invalid day like 2026-02-31
        let check = utcCalendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return date
    }

    public static func utcStartOfDay(for date: Date) -> Date {
        utcCalendar.startOfDay(for: date)
    }

    public static func utcToday(now: Date = Date(), localTimeZone: TimeZone = .current) -> Date {
        var localCal = Calendar(identifier: .gregorian)
        localCal.timeZone = localTimeZone
        let localComps = localCal.dateComponents([.year, .month, .day], from: now)
        var utcComps = DateComponents()
        utcComps.calendar = utcCalendar
        utcComps.timeZone = utcCalendar.timeZone
        utcComps.year = localComps.year
        utcComps.month = localComps.month
        utcComps.day = localComps.day
        return utcCalendar.date(from: utcComps) ?? utcStartOfDay(for: now)
    }

    public static func addDays(_ days: Int, to date: Date) -> Date {
        utcCalendar.date(byAdding: .day, value: days, to: utcStartOfDay(for: date)) ?? date
    }

    // MARK: - Formatting Helpers

    public static func formatShortDate(_ date: Date?) -> String {
        guard let date else { return "Unscheduled" }
        return formatterCache.format(date, pattern: "MMM d", calendar: utcCalendar)
    }

    public static func formatMediumDate(_ date: Date?) -> String {
        guard let date else { return "No date" }
        return formatterCache.format(date, pattern: "MMM d, yyyy", calendar: utcCalendar)
    }

    public static func formatDateRange(span: LinearDateSpan?) -> String {
        guard let span else { return "Unscheduled" }
        let startYear = utcCalendar.component(.year, from: span.start)
        let endYear = utcCalendar.component(.year, from: span.end)
        if span.isPoint || utcStartOfDay(for: span.start) == utcStartOfDay(for: span.end) {
            return formatShortDate(span.start)
        }
        if startYear != endYear {
            return "\(formatMediumDate(span.start)) – \(formatMediumDate(span.end))"
        }
        return "\(formatShortDate(span.start)) – \(formatShortDate(span.end))"
    }

    /// Parses `#RRGGBB` or `RRGGBB` hex color strings safely.
    public static func parseHexColor(_ raw: String?) -> LinearRGBColor? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return LinearRGBColor(red: r, green: g, blue: b)
    }

    /// Validates an external Linear URL strictly (`https://linear.app/...` or `*.linear.app`).
    public static func safeExternalLinearURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host?.lowercased(),
              host == "linear.app" || host.hasSuffix(".linear.app")
        else {
            return nil
        }
        return url
    }

    // MARK: - Span Resolution

    /// Resolves an issue's timeline span from explicit schedule/activity dates.
    /// Returns `nil` when the issue has no schedule/activity dates (e.g. undated backlog item).
    public static func issueSpan(for issue: LinearIssue, today: Date) -> LinearDateSpan? {
        let started = parseDate(issue.startedAt)
        let completed = parseDate(issue.completedAt)
        let due = parseDate(issue.dueDate)
        let cycleStart = parseDate(issue.cycleStartsAt)
        let cycleEnd = parseDate(issue.cycleEndsAt)
        let created = parseDate(issue.createdAt)

        // 1. Completed issue with explicit start or cycle/created anchor -> [start, completed]
        if let completed {
            if let anchor = started ?? cycleStart ?? created {
                let start = min(anchor, completed)
                return LinearDateSpan(
                    start: start,
                    end: completed,
                    isInferred: started == nil,
                    isPoint: start == completed
                )
            }
            return LinearDateSpan(start: completed, end: completed, isInferred: false, isPoint: true)
        }

        // 2. Explicit start/cycle window with due date or cycle end
        if let start = started ?? cycleStart, let end = due ?? cycleEnd {
            let clampedStart = min(start, end)
            let clampedEnd = max(start, end)
            let usedCycleFallback = (started == nil || due == nil)
            return LinearDateSpan(
                start: clampedStart,
                end: clampedEnd,
                isInferred: usedCycleFallback,
                isPoint: clampedStart == clampedEnd
            )
        }

        // 3. Explicit due date only -> crisp single-day pin
        if let due {
            return LinearDateSpan(start: due, end: due, isInferred: false, isPoint: true)
        }

        // 4. Started without due date -> active inferred bar running up to today
        if let started {
            let end = max(started, utcStartOfDay(for: today))
            return LinearDateSpan(start: started, end: end, isInferred: true, isPoint: started == end)
        }

        // 5. Cycle start or cycle end only
        if let cycleEnd {
            return LinearDateSpan(start: cycleEnd, end: cycleEnd, isInferred: true, isPoint: true)
        }
        if let cycleStart {
            return LinearDateSpan(start: cycleStart, end: cycleStart, isInferred: true, isPoint: true)
        }

        return nil
    }

    /// Resolves a project's timeline span:
    /// - Explicit `startDate` + `targetDate` -> `isInferred: false`
    /// - Partial explicit date -> infer missing bound from milestones/issues (`isInferred: true`)
    /// - Neither explicit -> infer `[min, max]` from child milestones & issue spans (`isInferred: true`)
    /// - No dates anywhere -> `nil` (unscheduled)
    public static func projectSpan(
        for project: LinearProject,
        issues: [LinearIssue]? = nil,
        today: Date
    ) -> LinearDateSpan? {
        let explicitStart = parseDate(project.startDate)
        let explicitTarget = parseDate(project.targetDate)

        if let s = explicitStart, let t = explicitTarget {
            return LinearDateSpan(start: min(s, t), end: max(s, t), isInferred: false, isPoint: s == t)
        }

        let effectiveIssues = issues ?? project.issues
        var childDates: [Date] = []
        for milestone in project.milestones {
            if let d = parseDate(milestone.targetDate) {
                childDates.append(d)
            }
        }
        for issue in effectiveIssues {
            if let span = issueSpan(for: issue, today: today) {
                childDates.append(span.start)
                childDates.append(span.end)
            }
        }

        let minChild = childDates.min()
        let maxChild = childDates.max()

        if let s = explicitStart {
            let inferredEnd = maxChild.map { max(s, $0) } ?? s
            return LinearDateSpan(start: s, end: inferredEnd, isInferred: true, isPoint: s == inferredEnd)
        }

        if let t = explicitTarget {
            let inferredStart = minChild.map { min(t, $0) } ?? t
            return LinearDateSpan(start: inferredStart, end: t, isInferred: true, isPoint: inferredStart == t)
        }

        if let minChild, let maxChild {
            return LinearDateSpan(start: minChild, end: maxChild, isInferred: true, isPoint: minChild == maxChild)
        }

        return nil
    }

    // MARK: - Filtering & Sorting

    public static func filterProjects(
        from snapshot: LinearRoadmapSnapshot,
        scope: LinearRoadmapScopeFilter,
        status: LinearRoadmapStatusFilter,
        today: Date = utcToday()
    ) -> [LinearFilteredProject] {
        var results: [LinearFilteredProject] = []

        for project in snapshot.projects {
            // 1. Status filter
            switch status {
            case .active:
                guard project.stateCategory.isActive else { continue }
            case .completed:
                guard project.stateCategory.isCompleted else { continue }
            case .all:
                break
            }

            // 2. Scope filter
            let scopedIssues: [LinearIssue]
            switch scope {
            case .allLinear:
                scopedIssues = project.issues
            case .myWork:
                if project.isMine {
                    scopedIssues = project.issues
                } else {
                    let mine = project.issues.filter(\.isMine)
                    guard !mine.isEmpty else { continue }
                    scopedIssues = mine
                }
            case .team(let key):
                let matchesProjectTeam = project.teamKeys.contains { $0.caseInsensitiveCompare(key) == .orderedSame }
                let teamIssues = project.issues.filter { $0.teamKey.caseInsensitiveCompare(key) == .orderedSame }
                if matchesProjectTeam {
                    scopedIssues = project.teamKeys.count > 1 && !teamIssues.isEmpty ? teamIssues : project.issues
                } else if !teamIssues.isEmpty {
                    scopedIssues = teamIssues
                } else {
                    continue
                }
            }

            // 3. Sort milestones and partition issues into milestones vs ungrouped
            let sortedMilestones = sortMilestones(project.milestones)
            let validMilestoneIds = Set(sortedMilestones.map(\.id))

            var grouped: [String: [LinearIssue]] = [:]
            var ungrouped: [LinearIssue] = []

            for issue in scopedIssues {
                if let mId = issue.milestoneId, validMilestoneIds.contains(mId) {
                    grouped[mId, default: []].append(issue)
                } else {
                    ungrouped.append(issue)
                }
            }

            for mId in grouped.keys {
                grouped[mId] = sortIssues(grouped[mId] ?? [])
            }
            let sortedUngrouped = sortIssues(ungrouped)
            let sortedAllIssues = sortIssues(scopedIssues)

            // Under `.myWork` when a project itself isn't owned by viewer, only show milestones containing viewer's issues
            let displayedMilestones: [LinearMilestone]
            if case .myWork = scope, !project.isMine {
                displayedMilestones = sortedMilestones.filter { !(grouped[$0.id] ?? []).isEmpty }
            } else {
                displayedMilestones = sortedMilestones
            }

            let markers = displayedMilestones.map { m in
                let mIssues = grouped[m.id] ?? []
                let doneCount = mIssues.filter { $0.stateCategory == .completed }.count
                return LinearMilestoneMarker(
                    milestone: m,
                    date: parseDate(m.targetDate),
                    totalIssues: mIssues.count,
                    completedIssues: doneCount
                )
            }

            let span = projectSpan(for: project, issues: sortedAllIssues, today: today)
            results.append(
                LinearFilteredProject(
                    project: project,
                    span: span,
                    milestones: displayedMilestones,
                    issuesByMilestoneId: grouped,
                    ungroupedIssues: sortedUngrouped,
                    visibleIssues: sortedAllIssues,
                    milestoneMarkers: markers
                )
            )
        }

        // Chronological Gantt order: scheduled first (by start then end), then unscheduled alphabetically
        return results.sorted { lhs, rhs in
            switch (lhs.span, rhs.span) {
            case let (l?, r?):
                if l.start != r.start { return l.start < r.start }
                if l.end != r.end { return l.end < r.end }
                return lhs.project.name.localizedCaseInsensitiveCompare(rhs.project.name) == .orderedAscending
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return lhs.project.name.localizedCaseInsensitiveCompare(rhs.project.name) == .orderedAscending
            }
        }
    }

    public static func sortMilestones(_ milestones: [LinearMilestone]) -> [LinearMilestone] {
        // Precompute parsed dates once (O(n) instead of O(n log n) inside comparator)
        let keyed = milestones.map { (milestone: $0, date: parseDate($0.targetDate)) }
        return keyed.sorted { lhs, rhs in
            if lhs.milestone.sortOrder != rhs.milestone.sortOrder {
                return lhs.milestone.sortOrder < rhs.milestone.sortOrder
            }
            switch (lhs.date, rhs.date) {
            case let (l?, r?) where l != r:
                return l < r
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return lhs.milestone.name.localizedCaseInsensitiveCompare(rhs.milestone.name) == .orderedAscending
            }
        }.map(\.milestone)
    }

    public static func sortIssues(_ issues: [LinearIssue]) -> [LinearIssue] {
        // Precompute state rank, priority rank, and parsed dueDate once
        let keyed = issues.map { issue in
            (
                issue: issue,
                stateRank: issue.stateCategory.sortRank,
                priRank: normalizedPriorityRank(issue.priority),
                dueDate: parseDate(issue.dueDate)
            )
        }
        return keyed.sorted { lhs, rhs in
            if lhs.stateRank != rhs.stateRank { return lhs.stateRank < rhs.stateRank }
            if lhs.priRank != rhs.priRank { return lhs.priRank < rhs.priRank }
            switch (lhs.dueDate, rhs.dueDate) {
            case let (l?, r?) where l != r:
                return l < r
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return lhs.issue.identifier.localizedStandardCompare(rhs.issue.identifier) == .orderedAscending
            }
        }.map(\.issue)
    }

    private static func normalizedPriorityRank(_ priority: Int) -> Int {
        // Linear priority: 1=Urgent, 2=High, 3=Medium, 4=Low, 0=None
        priority == 0 ? 99 : priority
    }

    /// Resolves blocker IDs to matching issues within the snapshot for read-only display.
    public static func resolveBlockers(for issue: LinearIssue, in snapshot: LinearRoadmapSnapshot?) -> [LinearIssue] {
        guard !issue.blockedByIds.isEmpty, let snapshot else { return [] }
        let wanted = Set(issue.blockedByIds)
        var byId: [String: LinearIssue] = [:]
        for project in snapshot.projects {
            for candidate in project.issues where wanted.contains(candidate.id) {
                byId[candidate.id] = candidate
            }
        }
        return issue.blockedByIds.compactMap { byId[$0] }
    }
}
