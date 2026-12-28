import Foundation

/// The six categories every project has. What a document is decides its category, never its file type.
public enum FileMapCategoryKind: String, CaseIterable, Sendable {
    case html, spec, track, dec, rep, hand

    public var title: String {
        switch self {
        case .html: return "HTML Deliverables"
        case .spec: return "Specs & Designs"
        case .track: return "Trackers & Lists"
        case .dec: return "Decisions"
        case .rep: return "Reports"
        case .hand: return "Handovers"
        }
    }

    /// For the small overview cards.
    public var shortTitle: String { self == .html ? "Deliverables" : title }

    public var symbolName: String {
        switch self {
        case .html: return "macwindow"
        case .spec: return "ruler"
        case .track: return "checklist"
        case .dec: return "checkmark.diamond"
        case .rep: return "chart.bar"
        case .hand: return "arrow.right.square"
        }
    }
}

/// Where a file sits below its project's folder.
public struct FileMapLocation: Sendable, Equatable {
    public let folders: [String]
    public let base: String

    public init(folders: [String], base: String) {
        self.folders = folders
        self.base = base
    }

    /// "reports/wave-2/", empty for a file at the top.
    public var directory: String { folders.isEmpty ? "" : folders.joined(separator: "/") + "/" }
    public var path: String { directory + base }
    public var isIndex: Bool { base.lowercased() == "index.html" }
    public var isHTML: Bool {
        let name = base.lowercased()
        return name.hasSuffix(".html") || name.hasSuffix(".htm")
    }

    /// Reads the part below the scanned folder. The project's own folder is left out, but a dated one
    /// ("desk-2026-12-01" of project "desk") stays, as it tells two runs apart.
    public init(path: String, project: String, roots: [String]) {
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let base = parts.popLast() ?? path
        let isProject = { (folder: String) in folder.caseInsensitiveCompare(project) == .orderedSame }
        let root = roots
            .map { $0.split(separator: "/", omittingEmptySubsequences: true).map(String.init) }
            .filter { !$0.isEmpty && parts.starts(with: $0) }
            .max { $0.count < $1.count }
        if let root {
            parts.removeFirst(root.count)
            if let first = parts.first, isProject(first) { parts.removeFirst() }
        } else if let index = parts.lastIndex(where: isProject) {
            parts.removeFirst(index + 1)
        } else {
            parts = Array(parts.suffix(1))
        }
        self.init(folders: parts, base: base)
    }
}

/// How File Map names and sorts files: the approved prototype's `resolveName` and `classify`.
public enum FileMapNaming {
    public enum Source: Sendable, Equatable { case pageTitle, firstHeading, folderName, fileName }

    private static let genericTitles: Set<String> = [
        "", "index", "index.htm", "index.html", "home", "document", "untitled", "page", "app", "vite app", "new page",
    ]
    /// Build folders say nothing about the page inside them, so the folder above names it.
    private static let buildFolders: Set<String> = ["dist", "build", "out", "output", "public", "static", "www"]
    private static let words = ["vg": "VG", "mgh": "MGH", "ios": "iOS", "q4": "Q4", "ai": "AI", "3d": "3D"]

    /// `title` and `heading` are the page title and first heading when they are known. Desk Server does not
    /// list them, so a live index.html takes the name of its folder.
    public static func resolveName(
        _ location: FileMapLocation,
        projectName: String,
        title: String? = nil,
        heading: String? = nil
    ) -> (name: String, source: Source) {
        let heading = heading?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if location.isIndex {
            let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !genericTitles.contains(title.lowercased()) { return (title, .pageTitle) }
            if !genericTitles.contains(heading.lowercased()) { return (heading, .firstHeading) }
            let folder = location.folders.last { !buildFolders.contains($0.lowercased()) }
            return (folder.map(humanize) ?? projectName, .folderName)
        }
        if !heading.isEmpty { return (heading, .firstHeading) }
        for (prefix, suffix) in [("SPC - ", ""), ("PL - ", " Plan"), ("DEC - ", "")] {
            if location.base.hasPrefix(prefix), location.base.hasSuffix(".md") {
                let name = location.base.dropFirst(prefix.count).dropLast(3)
                if !name.isEmpty { return (name + suffix, .fileName) }
            }
        }
        return (humanize(location.base), .fileName)
    }

    /// "2026-12-12-vg-masterplan.html" becomes "VG Masterplan".
    public static func humanize(_ slug: String) -> String {
        var text = Substring(slug)
        if let dot = text.lastIndex(of: "."), dot != text.startIndex {
            let ending = text[text.index(after: dot)...]
            if !ending.isEmpty, ending.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) { text = text[..<dot] }
        }
        let date = Array(text.prefix(11))
        if date.count == 11, date.enumerated().allSatisfy({ [4, 7, 10].contains($0.offset) ? $0.element == "-" : $0.element.isASCII && $0.element.isNumber }) {
            text = text.dropFirst(11)
        }
        let name = text
            .split { $0 == "-" || $0 == "_" || $0.isWhitespace }
            .map { words[$0.lowercased()] ?? $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
        return name.isEmpty ? slug : name
    }

    private static let folderKinds: [String: FileMapCategoryKind] = [
        "handovers": .hand, "decisions": .dec, "reports": .rep, "specs": .spec, "plans": .spec, "designs": .spec,
        "trackers": .track, "scoreboards": .track, "prototypes": .html, "websites": .html, "walkthroughs": .html,
        "dashboards": .html, "decks": .html, "tours": .html, "maps": .html,
    ]
    private static let nameKinds: [(kind: FileMapCategoryKind, prefixes: [String], words: Set<String>)] = [
        (.hand, [], ["handover"]),
        (.dec, ["dec - "], ["decision"]),
        (.spec, ["spc - ", "pl - "], ["spec"]),
        (.track, [], ["burndown", "tracker", "checklist", "ledger", "scorecard"]),
        (.rep, [], ["report", "audit", "review", "benchmark", "results"]),
    ]

    /// The nearest known folder decides, then the file name, then the title. A web page that is none of these
    /// is an HTML deliverable.
    public static func classify(_ location: FileMapLocation, name: String) -> FileMapCategoryKind {
        if let kind = location.folders.reversed().lazy.compactMap({ folderKinds[$0.lowercased()] }).first,
           // These folders hold web pages: a note kept beside a prototype is judged by its name.
           kind != .html || location.isHTML
        {
            return kind
        }
        for text in [location.base.lowercased(), name.lowercased()] {
            let found = Set(text.split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init))
            if let match = nameKinds.first(where: { entry in
                entry.prefixes.contains { text.hasPrefix($0) } || !entry.words.isDisjoint(with: found)
            }) {
                return match.kind
            }
        }
        return location.isHTML ? .html : .rep
    }
}

/// Ages and counts as the map shows them.
public enum FileMapFormat {
    public static func age(mtimeMs: Double, nowMs: Double) -> String {
        let hours = max(0, nowMs - mtimeMs) / 3_600_000
        if hours < 1 { return "\(max(1, Int((hours * 60).rounded()))) min ago" }
        if hours < 48 { return "\(Int(hours)) h ago" }
        if hours < 336 { return "\(Int(hours / 24)) days ago" }
        return "\(Int(hours / 168)) weeks ago"
    }

    public static func shortAge(mtimeMs: Double, nowMs: Double) -> String {
        let hours = max(0, nowMs - mtimeMs) / 3_600_000
        if hours < 1 { return "\(max(1, Int((hours * 60).rounded())))m" }
        if hours < 48 { return "\(Int(hours))h" }
        if hours < 336 { return "\(Int(hours / 24))d" }
        return "\(Int(hours / 168))w"
    }

    public static func count(_ count: Int, _ word: String) -> String {
        if count == 1 { return "1 \(word)" }
        return "\(count) \(word)\(word.hasSuffix("ch") || word.hasSuffix("s") ? "es" : "s")"
    }

    public static func files(_ count: Int) -> String { self.count(count, "file") }
}
