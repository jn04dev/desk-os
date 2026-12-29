import Foundation

/// One category of changes in a release, such as "Bug Fixes".
public struct ReleaseChangelogSection: Sendable, Equatable {
    public enum Category: Sendable, Equatable, CaseIterable {
        case newFeatures
        case bugFixes
        case improvements
        case other
    }

    /// The changes of one area of the app, such as "Spaces & Sidebar".
    public struct Group: Sendable, Equatable {
        /// Nil for changes that stand right under the category.
        public let area: String?
        public internal(set) var items: [String]

        public init(area: String? = nil, items: [String]) {
            self.area = area
            self.items = items
        }
    }

    public let category: Category
    public let title: String
    public let groups: [Group]

    /// Every change of the category, whatever its area.
    public var items: [String] { groups.flatMap(\.items) }

    /// A category without areas.
    public init(title: String, items: [String]) {
        self.init(title: title, groups: items.isEmpty ? [] : [Group(items: items)])
    }

    public init(title: String, groups: [Group]) {
        self.title = title
        self.groups = groups
        self.category = switch title {
        case ReleaseChangelogParser.newFeaturesTitle: .newFeatures
        case ReleaseChangelogParser.bugFixesTitle: .bugFixes
        case ReleaseChangelogParser.improvementsTitle: .improvements
        default: .other
        }
    }
}

/// One released version and what changed in it.
public struct ReleaseChangelogEntry: Sendable, Equatable, Identifiable {
    public let version: String
    /// `2026-12-27`, or nil while the version is not released yet.
    public let date: String?
    public let sections: [ReleaseChangelogSection]

    public var id: String { version }

    public init(version: String, date: String? = nil, sections: [ReleaseChangelogSection]) {
        self.version = version
        self.date = date
        self.sections = sections
    }
}

/// Reads release notes: the `notes` text of a signed update manifest, and `CHANGELOG.md`.
/// The notes stay one plain `String` in the manifest, so old signatures and old apps keep working.
public enum ReleaseChangelogParser {
    public static let newFeaturesTitle = "New Features"
    public static let bugFixesTitle = "Bug Fixes"
    public static let improvementsTitle = "Improvements"
    /// The title of text that stands under no heading, such as the one-line notes before 1.6.0.
    public static let fallbackTitle = "Changes"

    /// The categories of `notes` in their order. Every line of text ends up in some change or area name, so the
    /// result is empty only when the notes are.
    ///
    /// Inside a category, a line that holds only `**Area**`, or a smaller heading, names the area of the bullets
    /// under it. Notes without areas are flat lists, as before 1.6.0.
    public static func sections(from notes: String) -> [ReleaseChangelogSection] {
        var found: [(title: String, groups: [ReleaseChangelogSection.Group])] = []
        var title = fallbackTitle
        var level = 0
        var area: String?
        var canContinue = false

        /// Where the current area stands in `found`, which gets it when it is new.
        func place() -> (section: Int, group: Int) {
            let section = found.firstIndex { $0.title == title } ?? found.endIndex
            if section == found.endIndex { found.append((title, [])) }
            if let group = found[section].groups.firstIndex(where: { $0.area == area }) { return (section, group) }
            // Changes without an area come first, or they would look like part of the area above them.
            let group = area == nil ? 0 : found[section].groups.endIndex
            found[section].groups.insert(.init(area: area, items: []), at: group)
            return (section, group)
        }

        for line in lines(of: notes) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || isRule(text) {
                canContinue = false
            } else if let heading = heading(text) {
                if heading.level > level, isCategory(title), !isCategory(heading.title) {
                    area = heading.title
                    _ = place()
                } else {
                    (title, level, area) = (heading.title, heading.level, nil)
                }
                canContinue = false
            } else if canContinue, line.first?.isWhitespace == true, bulletText(text) == nil {
                // An indented line goes on with the item above it.
                let (section, group) = place()
                let last = found[section].groups[group].items.endIndex - 1
                found[section].groups[group].items[last] += " " + text
            } else if let name = boldLine(text) {
                area = name
                _ = place()
                canContinue = false
            } else {
                let item = bulletText(text) ?? text
                guard !item.isEmpty else { continue }
                let (section, group) = place()
                found[section].groups[group].items.append(item)
                canContinue = true
            }
        }

        if found.isEmpty {
            // Only headings or rules: show them as they are, not an empty window.
            let rest = lines(of: notes).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return rest.isEmpty ? [] : [ReleaseChangelogSection(title: fallbackTitle, items: rest.map { heading($0)?.title ?? $0 })]
        }
        return found.map { ReleaseChangelogSection(title: $0.title, groups: $0.groups) }
    }

    /// Every `## <version>` or `## <version> (<date>)` section of a changelog, in the order of the file.
    public static func entries(inChangelog changelog: String) -> [ReleaseChangelogEntry] {
        versionSections(of: changelog).map {
            ReleaseChangelogEntry(version: $0.version, date: $0.date, sections: sections(from: $0.notes))
        }
    }

    /// The text below the heading of `version`, exactly as `scripts/release_notes.py` puts it in a manifest.
    public static func notes(forVersion version: String, inChangelog changelog: String) -> String? {
        versionSections(of: changelog).first { $0.version == version && !$0.notes.isEmpty }?.notes
    }

    // MARK: - Lines

    private static func versionSections(of changelog: String) -> [(version: String, date: String?, notes: String)] {
        let heading = #/##[ \t]+([0-9]+(?:\.[0-9]+)+)(?:[ \t]+\(([^)]*)\))?[ \t]*/#
        var found: [(version: String, date: String?, lines: [Substring])] = []
        for line in lines(of: changelog) {
            if let match = line.wholeMatch(of: heading) {
                found.append((String(match.1), match.2.map(String.init), []))
            } else if !found.isEmpty {
                found[found.count - 1].lines.append(line)
            }
        }
        return found.map { ($0.version, $0.date, $0.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private static func lines(of text: String) -> [Substring] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    }

    /// `## Bug fixes:` is "Bug Fixes" at level 2. Nil for a line that is no heading, such as `#12 is fixed`.
    private static func heading(_ line: String) -> (level: Int, title: String)? {
        let marks = line.prefix { $0 == "#" }.count
        let rest = line.dropFirst(marks)
        guard (1...6).contains(marks), rest.first?.isWhitespace == true else { return nil }
        let title = rest.trimmingCharacters(in: CharacterSet(charactersIn: "#:").union(.whitespaces))
        guard !title.isEmpty else { return nil }
        switch title.lowercased() {
        case "new features", "new feature", "features", "new", "added": return (marks, newFeaturesTitle)
        case "bug fixes", "bug fix", "bugfixes", "fixes", "fixed": return (marks, bugFixesTitle)
        case "improvements", "improvement", "improved": return (marks, improvementsTitle)
        default: return (marks, title)
        }
    }

    private static func isCategory(_ title: String) -> Bool {
        [newFeaturesTitle, bugFixesTitle, improvementsTitle].contains(title)
    }

    /// `**Spaces & Sidebar**`, with or without a colon, is "Spaces & Sidebar". Nil when the line holds anything else.
    private static func boldLine(_ line: String) -> String? {
        guard let match = line.wholeMatch(of: #/\*\*([^*]+)\*\*[ \t]*:?/#) else { return nil }
        let name = match.1.trimmingCharacters(in: CharacterSet(charactersIn: ":").union(.whitespaces))
        return name.isEmpty ? nil : name
    }

    /// The text of a `- `, `* `, `+ ` or `• ` line, nil for any other line.
    private static func bulletText(_ line: String) -> String? {
        guard let mark = line.first, "-*+•".contains(mark) else { return nil }
        let rest = line.dropFirst()
        guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
        return rest.trimmingCharacters(in: .whitespaces)
    }

    /// A Markdown divider: `---`, `***` or `___`.
    private static func isRule(_ line: String) -> Bool {
        line.count >= 3 && ["-", "*", "_"].contains { mark in line.allSatisfy { String($0) == mark } }
    }
}

/// The changelog that ships inside both apps. Its text is a copy of `CHANGELOG.md`.
public enum ReleaseChangelogCatalog {
    /// Every version, newest first.
    public static let entries = ReleaseChangelogParser.entries(inChangelog: markdown)

    /// The versions this app knows, and the one an update offers, which is usually newer than this app.
    public static func entries(including release: MacReleaseInfo?) -> [ReleaseChangelogEntry] {
        guard let release, !entries.contains(where: { isSame($0.version, release.version) }) else { return entries }
        let sections = ReleaseChangelogParser.sections(from: release.notes)
        guard !sections.isEmpty else { return entries }
        var all = entries
        let place = all.firstIndex { MacReleaseInfo.compareVersions($0.version, release.version) == -1 } ?? all.endIndex
        all.insert(ReleaseChangelogEntry(version: release.version, sections: sections), at: place)
        return all
    }

    /// `1.6` and `1.6.0` are the same version.
    public static func isSame(_ one: String, _ other: String) -> Bool {
        MacReleaseInfo.compareVersions(one, other) == 0
    }
}
