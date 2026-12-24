import Foundation

/// One heading of the Master File Index and its files, newest first.
public struct MasterFileSection: Sendable, Equatable, Identifiable {
    public enum Kind: String, CaseIterable, Sendable {
        case pinned = "Pinned"
        case last7Days = "Last 7 Days"
        case last30Days = "Last 30 Days"
        case last6Months = "Last 6 Months"
        case older = "Older"
    }

    public let kind: Kind
    public let items: [MasterFileItem]

    public var id: Kind { kind }
    public var title: String { kind.rawValue }

    public init(kind: Kind, items: [MasterFileItem]) {
        self.kind = kind
        self.items = items
    }
}

/// Pure grouping, filtering and labels for the Master File Index, shared by the Mac and iPhone views.
public enum MasterFileIndexFormatter {
    // MARK: - Grouping

    public static func section(for item: MasterFileItem, nowMs: Double) -> MasterFileSection.Kind {
        if item.pinned { return .pinned }
        let bucket = item.bucket == .unknown ? .recency(mtimeMs: item.mtimeMs, nowMs: nowMs) : item.bucket
        switch bucket {
        case .pinned: return .pinned
        case .last7Days: return .last7Days
        case .last30Days: return .last30Days
        case .last6Months: return .last6Months
        case .older, .unknown: return .older
        }
    }

    /// Sections from Pinned down to Older, without the empty ones. Pinned lists the files pinned
    /// themselves before the files that are there through their project.
    public static func sections(items: [MasterFileItem], nowMs: Double) -> [MasterFileSection] {
        let grouped = Dictionary(grouping: items) { section(for: $0, nowMs: nowMs) }
        return MasterFileSection.Kind.allCases.compactMap { kind in
            guard let members = grouped[kind] else { return nil }
            return MasterFileSection(kind: kind, items: members.sorted { a, b in
                if kind == .pinned, a.isFilePinned != b.isFilePinned { return a.isFilePinned }
                return a.mtimeMs != b.mtimeMs ? a.mtimeMs > b.mtimeMs : a.path < b.path
            })
        }
    }

    /// Pinned projects first, then the most recently active.
    public static func orderedProjects(_ projects: [MasterFileProject]) -> [MasterFileProject] {
        projects.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            return a.latestMtimeMs != b.latestMtimeMs ? a.latestMtimeMs > b.latestMtimeMs : a.name < b.name
        }
    }

    // MARK: - Filtering

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// What a search looks through: name, project, kind and the path below the scanned folder. The folder
    /// itself is left out, or a word like "users" would match everything.
    static func searchText(for item: MasterFileItem, roots: [String]) -> String {
        let root = roots
            .filter { item.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
            .max { $0.count < $1.count }
        let below = root.map { String(item.path.dropFirst($0.count)) } ?? item.path
        return fold("\(item.name)\n\(item.project)\n\(item.kind.rawValue)\n\(below)")
    }

    /// Every word of the search must occur, in any order.
    public static func filter(_ items: [MasterFileItem], by filter: MasterFileFilter, roots: [String] = []) -> [MasterFileItem] {
        let words = fold(filter.search).split(whereSeparator: \.isWhitespace)
        let project = filter.project?.lowercased()
        return items.filter { item in
            if let project, item.project.lowercased() != project { return false }
            if let kind = filter.kind.kind, item.kind != kind { return false }
            guard !words.isEmpty else { return true }
            let text = searchText(for: item, roots: roots)
            return words.allSatisfy { text.contains($0) }
        }
    }

    // MARK: - Labels

    public static func sizeLabel(bytes: Double) -> String {
        guard bytes >= 1024 else { return "\(Int(max(0, bytes))) B" }
        var value = bytes / 1024
        for unit in ["KB", "MB"] {
            if value < 1024 {
                return value < 10 ? String(format: "%.1f %@", value, unit) : String(format: "%.0f %@", value, unit)
            }
            value /= 1024
        }
        return String(format: "%.1f GB", value)
    }

    public static func relativeTimeLabel(mtimeMs: Double, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince1970 - mtimeMs / 1000
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h ago" }
        let days = Int(seconds / 86_400)
        if days < 30 { return "\(days)d ago" }
        return days < 365 ? "\(days / 30)mo ago" : "\(days / 365)y ago"
    }

    /// Time and size of a row, for example "2h ago · 12 KB".
    public static func detailLabel(for item: MasterFileItem, now: Date = Date()) -> String {
        "\(relativeTimeLabel(mtimeMs: item.mtimeMs, now: now)) · \(sizeLabel(bytes: item.sizeBytes))"
    }
}
