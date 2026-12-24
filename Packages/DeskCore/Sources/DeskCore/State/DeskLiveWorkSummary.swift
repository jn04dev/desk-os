import Foundation

/// High-level live work state derived automatically from `DeskSnapshot.spaces`.
public enum LiveWorkState: String, Equatable, Hashable, Sendable {
    case blocked
    case working
    case offloading
    case finishedToday
}

/// One Space entry in the live-derived "LIVE WORK" section of the Agenda rail and sheet.
/// Stores `finishedAt: Date?` rather than formatted relative time strings so `Equatable` stays
/// stable across ticks and views never re-run until a Space's work state or summary truly changes.
public struct LiveWorkItem: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { spaceKey }
    public let spaceKey: String
    public let label: String
    public let isAthena: Bool
    public let state: LiveWorkState
    public let activitySummary: String
    public let gitBranch: String?
    public let activeOffload: String?
    public let finishedAt: Date?

    public init(
        spaceKey: String,
        label: String,
        isAthena: Bool,
        state: LiveWorkState,
        activitySummary: String,
        gitBranch: String? = nil,
        activeOffload: String? = nil,
        finishedAt: Date? = nil
    ) {
        self.spaceKey = spaceKey
        self.label = label
        self.isAthena = isAthena
        self.state = state
        self.activitySummary = activitySummary
        self.gitBranch = gitBranch
        self.activeOffload = activeOffload
        self.finishedAt = finishedAt
    }
}

/// Live-derived work projection across all visible Spaces: active work in motion now, plus
/// non-active Spaces completed within the last 12 hours (or marked done-unread).
public struct DeskLiveWorkSummary: Equatable, Hashable, Sendable {
    public static let finishedWindowSeconds: TimeInterval = 12 * 3_600
    public static let maxFinishedTodayCount: Int = 6
    public static let defaultMaxSummaryLength: Int = 140

    public let inMotion: [LiveWorkItem]
    public let finishedToday: [LiveWorkItem]

    public init(inMotion: [LiveWorkItem], finishedToday: [LiveWorkItem]) {
        self.inMotion = inMotion
        self.finishedToday = finishedToday
    }

    public static let empty = DeskLiveWorkSummary(inMotion: [], finishedToday: [])

    public var activeCount: Int { inMotion.count }

    public var isEmpty: Bool { inMotion.isEmpty && finishedToday.isEmpty }

    /// Derives the live work summary from a list of Spaces under the current privacy state.
    /// When `!canAccessLocalSpaces`, every private-local Space is excluded fail-closed.
    public static func make(
        spaces: [Space],
        privateSpaceKeys: Set<String>? = nil,
        canAccessLocalSpaces: Bool,
        doneUnreadSpaceKeys: Set<String> = [],
        now: Date = Date()
    ) -> DeskLiveWorkSummary {
        var seenKeys = Set<String>(minimumCapacity: spaces.count)
        var inMotionEntries: [(item: LiveWorkItem, number: Int)] = []
        var finishedEntries: [(item: LiveWorkItem, number: Int)] = []

        for space in spaces {
            guard seenKeys.insert(space.spaceKey).inserted else { continue }

            let isPrivate: Bool
            if let privateSpaceKeys {
                isPrivate = space.local || privateSpaceKeys.contains(space.spaceKey)
            } else {
                isPrivate = space.isPrivateLocal
            }
            if isPrivate && !canAccessLocalSpaces {
                continue
            }

            let activeOffload = nonEmptyTrimmed(space.activeOffload)
            let gitBranch = nonEmptyTrimmed(space.gitBranch)
            let finishedAt = FeedTimestampFormatter.parseISO(space.lastFinishedAt)

            let activeState: LiveWorkState?
            if space.isBlocked || space.openDecisionCount > 0 {
                activeState = .blocked
            } else if space.isActivelyWorking {
                activeState = .working
            } else if activeOffload != nil {
                activeState = .offloading
            } else {
                activeState = nil
            }

            if let state = activeState {
                let item = LiveWorkItem(
                    spaceKey: space.spaceKey,
                    label: space.label,
                    isAthena: space.isAthena,
                    state: state,
                    activitySummary: activeActivitySummary(for: space, state: state, activeOffload: activeOffload),
                    gitBranch: gitBranch,
                    activeOffload: activeOffload,
                    finishedAt: nil
                )
                inMotionEntries.append((item, space.number))
                continue
            }

            // Exclude protected system Spaces (DESK server Space and ATHENA) from Completed Today
            // when they are not actively working, blocked, or offloading.
            guard !space.isProtectedSystemSpace else { continue }

            let isWithinWindow = finishedAt.map { now.timeIntervalSince($0) <= Self.finishedWindowSeconds } ?? false
            let isDoneUnread = doneUnreadSpaceKeys.contains(space.spaceKey)
            guard isWithinWindow || isDoneUnread else { continue }

            let item = LiveWorkItem(
                spaceKey: space.spaceKey,
                label: space.label,
                isAthena: space.isAthena,
                state: .finishedToday,
                activitySummary: finishedActivitySummary(for: space),
                gitBranch: gitBranch,
                activeOffload: nil,
                finishedAt: finishedAt
            )
            finishedEntries.append((item, space.number))
        }

        inMotionEntries.sort { lhs, rhs in
            let lRank = stateRank(lhs.item.state)
            let rRank = stateRank(rhs.item.state)
            if lRank != rRank { return lRank < rRank }
            if lhs.item.isAthena != rhs.item.isAthena { return !lhs.item.isAthena }
            if lhs.number != rhs.number { return lhs.number < rhs.number }
            let labelCmp = lhs.item.label.localizedCaseInsensitiveCompare(rhs.item.label)
            if labelCmp != .orderedSame { return labelCmp == .orderedAscending }
            return lhs.item.spaceKey < rhs.item.spaceKey
        }

        finishedEntries.sort { lhs, rhs in
            let lDate = lhs.item.finishedAt ?? .distantPast
            let rDate = rhs.item.finishedAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            if lhs.number != rhs.number { return lhs.number < rhs.number }
            let labelCmp = lhs.item.label.localizedCaseInsensitiveCompare(rhs.item.label)
            if labelCmp != .orderedSame { return labelCmp == .orderedAscending }
            return lhs.item.spaceKey < rhs.item.spaceKey
        }

        let inMotion = inMotionEntries.map(\.item)
        let finishedToday = Array(finishedEntries.prefix(Self.maxFinishedTodayCount).map(\.item))
        return DeskLiveWorkSummary(inMotion: inMotion, finishedToday: finishedToday)
    }

    /// Cleans markdown link syntax (`[label](url)` -> `label`), strips bold/code markers
    /// (`**`, `` ` ``), collapses whitespace/newlines to single spaces, and caps cleanly
    /// at `maxLength` without cutting mid-word.
    public static func cleanSummary(_ raw: String, maxLength: Int = defaultMaxSummaryLength) -> String {
        guard !raw.isEmpty else { return "" }

        var text = stripMarkdownLinks(raw)
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "`", with: "")

        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        let stripped = stripLeadingMarkdownMarker(collapsed)
        guard !stripped.isEmpty else { return "" }
        guard stripped.count > maxLength else { return stripped }
        guard maxLength > 3 else { return String(stripped.prefix(maxLength)) }

        let cutoff = maxLength - 3
        let prefixEnd = stripped.index(stripped.startIndex, offsetBy: cutoff)
        let candidate = stripped[..<prefixEnd]

        let trimmed: Substring
        if stripped[prefixEnd] == " " {
            trimmed = candidate
        } else if let lastSpace = candidate.lastIndex(of: " "),
                  stripped.distance(from: stripped.startIndex, to: lastSpace) >= max(1, cutoff / 2)
        {
            trimmed = candidate[..<lastSpace]
        } else {
            trimmed = candidate
        }

        let cleanedTail = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-"))
        let base = cleanedTail.isEmpty ? String(trimmed) : cleanedTail
        return base + "..."
    }

    /// Formats a compact relative completion age ("now", "12m", "2h") at view render time so
    /// `DeskLiveWorkSummary` never stores ticking strings that would invalidate observation.
    public static func compactRelativeTime(since date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 60 {
            return "now"
        }
        if elapsed < 3_600 {
            return "\(elapsed / 60)m"
        }
        if elapsed < 86_400 {
            return "\(elapsed / 3_600)h"
        }
        return "\(elapsed / 86_400)d"
    }

    // MARK: - Helpers

    static func looksLikeRawToolTrace(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        let tracePrefixes = [
            "running ",
            "calling ",
            "invoking ",
            "executing ",
            "reading file",
            "writing file",
            "editing file",
            "searching files",
            "tool:",
            "[tool]",
            "$ ",
            "bash(",
            "shell(",
            "run_command",
            "read_file",
            "write_file",
            "edit_file",
            "grep_search",
            "find_by_name",
            "list_dir",
        ]
        if tracePrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        if lower == "running" || lower == "running..." || lower == "thinking..." || lower == "working..." {
            return true
        }
        return false
    }

    private static func isPlaceholderStatusText(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.isEmpty || lower == "running" || lower == "running..." || lower == "thinking..." || lower == "working..."
    }

    private static func activeActivitySummary(
        for space: Space,
        state: LiveWorkState,
        activeOffload: String?
    ) -> String {
        if let inProgress = space.checklist.first(where: { $0.status == .inProgress }) {
            let cleaned = cleanSummary(inProgress.text)
            if !cleaned.isEmpty && !looksLikeRawToolTrace(cleaned) {
                return cleaned
            }
        }

        let cleanedSummary = cleanSummary(space.summary)
        if !cleanedSummary.isEmpty && !isPlaceholderStatusText(cleanedSummary) {
            return cleanedSummary
        }

        let cleanedLastLine = cleanSummary(space.lastLine ?? "")
        if !cleanedLastLine.isEmpty && !looksLikeRawToolTrace(cleanedLastLine) {
            return cleanedLastLine
        }

        if state == .offloading, let activeOffload {
            let cleanedOffload = cleanSummary(activeOffload)
            if !cleanedOffload.isEmpty {
                return cleanedOffload
            }
        }

        return state == .blocked ? "Waiting for input" : "Working..."
    }

    private static func finishedActivitySummary(for space: Space) -> String {
        let cleanedSummary = cleanSummary(space.summary)
        if !cleanedSummary.isEmpty && !isPlaceholderStatusText(cleanedSummary) {
            return cleanedSummary
        }

        let cleanedLastLine = cleanSummary(space.lastLine ?? "")
        if !cleanedLastLine.isEmpty && !looksLikeRawToolTrace(cleanedLastLine) {
            return cleanedLastLine
        }

        return "Completed"
    }

    private static func stateRank(_ state: LiveWorkState) -> Int {
        switch state {
        case .blocked: return 0
        case .working: return 1
        case .offloading: return 2
        case .finishedToday: return 3
        }
    }

    private static func nonEmptyTrimmed(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func stripMarkdownLinks(_ input: String) -> String {
        guard input.contains("[") else { return input }
        var result = ""
        result.reserveCapacity(input.count)
        var index = input.startIndex
        while index < input.endIndex {
            let isImage: Bool
            if input[index] == "!" {
                let next = input.index(after: index)
                isImage = next < input.endIndex && input[next] == "["
            } else {
                isImage = false
            }
            let bracketStart = isImage ? input.index(after: index) : index
            if input[bracketStart] == "[" {
                let labelStart = input.index(after: bracketStart)
                if let labelEnd = input[labelStart...].firstIndex(of: "]") {
                    let afterBracket = input.index(after: labelEnd)
                    if afterBracket < input.endIndex, input[afterBracket] == "(" {
                        let urlStart = input.index(after: afterBracket)
                        if let urlEnd = input[urlStart...].firstIndex(of: ")") {
                            result.append(contentsOf: input[labelStart..<labelEnd])
                            index = input.index(after: urlEnd)
                            continue
                        }
                    }
                }
            }
            result.append(input[index])
            index = input.index(after: index)
        }
        return result
    }

    private static func stripLeadingMarkdownMarker(_ text: String) -> String {
        var working = Substring(text)
        if working.first == "#" {
            let afterHashes = working.drop(while: { $0 == "#" })
            if afterHashes.first == " " {
                working = afterHashes.dropFirst()
            }
        }
        for prefix in ["- ", "* ", "• "] {
            if working.hasPrefix(prefix) {
                working = working.dropFirst(prefix.count)
                break
            }
        }
        return String(working).trimmingCharacters(in: .whitespaces)
    }
}
