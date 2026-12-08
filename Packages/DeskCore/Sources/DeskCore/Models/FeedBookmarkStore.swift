import Foundation

/// A locally saved Feed block bookmark (stored per device in UserDefaults for non-local Spaces;
/// strictly memory-only and scrubbed on privacy lock for `local: true` Spaces).
public struct FeedBookmark: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let spaceKey: String
    public let spaceLabel: String
    public let entryId: String
    public let role: FeedRole
    public let title: String
    public let text: String
    public let commandAndOutput: String?
    public let createdAt: Date
    public let local: Bool

    public init(
        spaceKey: String,
        spaceLabel: String,
        entryId: String,
        role: FeedRole,
        title: String,
        text: String,
        commandAndOutput: String? = nil,
        createdAt: Date = Date(),
        local: Bool = false
    ) {
        self.id = Self.makeId(spaceKey: spaceKey, entryId: entryId)
        self.spaceKey = spaceKey
        self.spaceLabel = spaceLabel
        self.entryId = entryId
        self.role = role
        self.title = title
        self.text = text
        self.commandAndOutput = commandAndOutput
        self.createdAt = createdAt
        self.local = local
    }

    public static func makeId(spaceKey: String, entryId: String) -> String {
        "\(spaceKey)::\(entryId)"
    }
}

/// Pure, privacy-safe storage model for Feed bookmarks.
/// Non-local bookmarks persist in `UserDefaults`; `local: true` bookmarks stay strictly in RAM
/// and are wiped immediately whenever private local Spaces lock.
public struct FeedBookmarkStore: Sendable {
    public static let defaultsKey = "desk.feed.bookmarks.v1"
    public static let maxPersistedBookmarks = 200

    private var persisted: [FeedBookmark]
    private var ephemeralLocal: [FeedBookmark]

    public init(defaults: UserDefaults? = nil) {
        if let defaults,
           let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([FeedBookmark].self, from: data)
        {
            self.persisted = decoded.filter { !$0.local }
        } else {
            self.persisted = []
        }
        self.ephemeralLocal = []
    }

    public func visibleBookmarks(
        canAccessLocalSpaces: Bool,
        privateSpaceKeys: Set<String> = []
    ) -> [FeedBookmark] {
        let safePersisted = canAccessLocalSpaces
            ? persisted
            : persisted.filter { !$0.local && !privateSpaceKeys.contains($0.spaceKey) }
        let combined = canAccessLocalSpaces ? (ephemeralLocal + safePersisted) : safePersisted
        return combined.sorted { $0.createdAt > $1.createdAt }
    }

    public func isBookmarked(
        spaceKey: String,
        entryId: String,
        canAccessLocalSpaces: Bool,
        privateSpaceKeys: Set<String> = []
    ) -> Bool {
        if !canAccessLocalSpaces && privateSpaceKeys.contains(spaceKey) {
            return false
        }
        let targetId = FeedBookmark.makeId(spaceKey: spaceKey, entryId: entryId)
        if persisted.contains(where: { $0.id == targetId && (canAccessLocalSpaces || (!$0.local && !privateSpaceKeys.contains($0.spaceKey))) }) {
            return true
        }
        if canAccessLocalSpaces && ephemeralLocal.contains(where: { $0.id == targetId }) {
            return true
        }
        return false
    }

    /// Removes any persisted bookmarks whose Space has since been classified as private local.
    public mutating func scrubPersistedForPrivateSpaces(
        privateSpaceKeys: Set<String>,
        defaults: UserDefaults? = nil
    ) {
        guard !privateSpaceKeys.isEmpty else { return }
        let before = persisted.count
        persisted.removeAll { $0.local || privateSpaceKeys.contains($0.spaceKey) }
        if persisted.count != before {
            savePersisted(to: defaults)
        }
    }

    /// Toggles bookmark membership; returns `true` if added, `false` if removed.
    @discardableResult
    public mutating func toggle(
        _ bookmark: FeedBookmark,
        canAccessLocalSpaces: Bool,
        defaults: UserDefaults? = nil
    ) -> Bool {
        if bookmark.local {
            guard canAccessLocalSpaces else { return false }
            if let idx = ephemeralLocal.firstIndex(where: { $0.id == bookmark.id }) {
                ephemeralLocal.remove(at: idx)
                return false
            }
            ephemeralLocal.insert(bookmark, at: 0)
            // Defense-in-depth: never leave a matching ID in persisted storage.
            if persisted.contains(where: { $0.id == bookmark.id }) {
                persisted.removeAll { $0.id == bookmark.id }
                savePersisted(to: defaults)
            }
            return true
        } else {
            if let idx = persisted.firstIndex(where: { $0.id == bookmark.id }) {
                persisted.remove(at: idx)
                savePersisted(to: defaults)
                return false
            }
            persisted.insert(bookmark, at: 0)
            if persisted.count > Self.maxPersistedBookmarks {
                persisted = Array(persisted.prefix(Self.maxPersistedBookmarks))
            }
            savePersisted(to: defaults)
            return true
        }
    }

    public mutating func remove(id: String, defaults: UserDefaults? = nil) {
        ephemeralLocal.removeAll { $0.id == id }
        let before = persisted.count
        persisted.removeAll { $0.id == id }
        if persisted.count != before {
            savePersisted(to: defaults)
        }
    }

    public mutating func scrubLocalBookmarks(privateSpaceKeys: Set<String> = [], defaults: UserDefaults? = nil) {
        ephemeralLocal.removeAll()
        if !privateSpaceKeys.isEmpty {
            let before = persisted.count
            persisted.removeAll { $0.local || privateSpaceKeys.contains($0.spaceKey) }
            if persisted.count != before {
                savePersisted(to: defaults)
            }
        }
    }

    public mutating func clearAll(defaults: UserDefaults? = nil) {
        ephemeralLocal.removeAll()
        persisted.removeAll()
        defaults?.removeObject(forKey: Self.defaultsKey)
    }

    private func savePersisted(to defaults: UserDefaults?) {
        guard let defaults else { return }
        let clean = persisted.filter { !$0.local }
        if let encoded = try? JSONEncoder().encode(clean) {
            defaults.set(encoded, forKey: Self.defaultsKey)
        }
    }
}

/// Pure text formatters for Feed block context actions: Copy output, Copy command & output,
/// Share as Markdown, and Send to Space snippets.
public enum FeedBlockActionFormatter {
    /// Extracts the clean output text from a single Feed item.
    /// For command-prefixed tool steps (e.g., `$ git status\n...`), strips the leading command line
    /// when output lines follow; otherwise returns the trimmed text.
    public static func extractOutput(from item: FeedItem) -> String {
        extractOutput(fromRawText: item.text)
    }

    /// Extracts concatenated clean output across all items in an activity group.
    public static func extractOutput(from group: FeedActivityGroup) -> String {
        group.items
            .map { extractOutput(fromRawText: $0.text) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    /// Returns the full command + output text for a single Feed item.
    public static func extractCommandAndOutput(from item: FeedItem) -> String {
        item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns the full command + output text across all items in an activity group.
    public static func extractCommandAndOutput(from group: FeedActivityGroup) -> String {
        group.items
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    /// Derives a concise single-line title for a bookmark card (<= 110 chars).
    public static func bookmarkTitle(from text: String) -> String {
        let line = FeedActivityGroup.singleLineSummary(for: text)
        if line.count <= 110 {
            return line
        }
        let end = line.index(line.startIndex, offsetBy: 109)
        return "\(line[..<end].trimmingCharacters(in: .whitespaces))…"
    }

    /// Formats a feed block cleanly as standalone Markdown for Share / Save.
    public static func formatMarkdownShare(
        spaceLabel: String,
        role: FeedRole,
        text: String,
        at: String? = nil
    ) -> String {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let roleHeading: String = {
            switch role {
            case .user: return "User"
            case .assistant: return "Lead"
            case .activity: return "Activity"
            case .system: return "System"
            }
        }()

        var lines: [String] = []
        lines.append("## \(spaceLabel) — \(roleHeading)")
        if let at = at?.trimmingCharacters(in: .whitespacesAndNewlines), !at.isEmpty {
            lines.append("_\(at)_")
        }
        lines.append("")
        if role == .activity && !cleanText.contains("```") {
            lines.append("```text")
            lines.append(cleanText)
            lines.append("```")
        } else {
            lines.append(cleanText)
        }
        return lines.joined(separator: "\n")
    }

    /// Formats a clean handoff snippet for passing a feed block to another Space via `POST /api/prompt`.
    public static func formatSendToSpaceSnippet(
        fromSpaceLabel: String,
        role: FeedRole,
        text: String
    ) -> String {
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let roleTag: String = {
            switch role {
            case .user: return "message"
            case .assistant: return "update"
            case .activity: return "output"
            case .system: return "note"
            }
        }()
        return "From \(fromSpaceLabel) (\(roleTag)):\n\n\(cleanText)"
    }

    private static func extractOutput(fromRawText raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "" }

        let lines = normalized.components(separatedBy: "\n")
        guard lines.count > 1 else { return normalized }

        let first = lines[0].trimmingCharacters(in: .whitespaces)
        let looksLikeCommandHeader = first.hasPrefix("$ ")
            || first.hasPrefix("> ")
            || first.lowercased().hasPrefix("cmd:")
            || first.lowercased().hasPrefix("command:")
            || first.lowercased().hasPrefix("run:")
            || first.lowercased().hasPrefix("tool:")

        if looksLikeCommandHeader {
            let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !rest.isEmpty {
                return rest
            }
        }
        return normalized
    }
}
