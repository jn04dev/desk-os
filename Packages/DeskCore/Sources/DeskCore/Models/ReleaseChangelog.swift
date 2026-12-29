import Foundation

/// One category of changes in a release, such as "Bug Fixes".
public struct ReleaseChangelogSection: Sendable, Equatable {
    public enum Category: Sendable, Equatable, CaseIterable {
        case newFeatures
        case bugFixes
        case improvements
        case other
    }

    public let category: Category
    public let title: String
    public let items: [String]

    public init(title: String, items: [String]) {
        self.title = title
        self.items = items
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

    /// The categories of `notes` in their order. Every line of text ends up in some item, so the result is
    /// empty only when the notes are.
    public static func sections(from notes: String) -> [ReleaseChangelogSection] {
        var titles: [String] = []
        var items: [String: [String]] = [:]
        var title = fallbackTitle
        var canContinue = false

        for line in lines(of: notes) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.isEmpty || isRule(text) {
                canContinue = false
            } else if let heading = headingTitle(text) {
                title = heading
                canContinue = false
            } else if canContinue, line.first?.isWhitespace == true, bulletText(text) == nil {
                // An indented line goes on with the item above it.
                let last = items[title]!.count - 1
                items[title]![last] += " " + text
            } else {
                let item = bulletText(text) ?? text
                guard !item.isEmpty else { continue }
                if items[title] == nil { titles.append(title) }
                items[title, default: []].append(item)
                canContinue = true
            }
        }

        if titles.isEmpty {
            // Only headings or rules: show them as they are, not an empty window.
            let rest = lines(of: notes).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return rest.isEmpty ? [] : [ReleaseChangelogSection(title: fallbackTitle, items: rest.map { headingTitle($0) ?? $0 })]
        }
        return titles.map { ReleaseChangelogSection(title: $0, items: items[$0] ?? []) }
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

    /// `## Bug fixes:` is "Bug Fixes". Nil for a line that is no heading, such as `#12 is fixed`.
    private static func headingTitle(_ line: String) -> String? {
        let marks = line.prefix { $0 == "#" }.count
        let rest = line.dropFirst(marks)
        guard (1...6).contains(marks), rest.first?.isWhitespace == true else { return nil }
        let title = rest.trimmingCharacters(in: CharacterSet(charactersIn: "#:").union(.whitespaces))
        guard !title.isEmpty else { return nil }
        switch title.lowercased() {
        case "new features", "new feature", "features", "new", "added": return newFeaturesTitle
        case "bug fixes", "bug fix", "bugfixes", "fixes", "fixed": return bugFixesTitle
        case "improvements", "improvement", "improved": return improvementsTitle
        default: return title
        }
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
