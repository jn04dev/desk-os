import Foundation

/// Keeps Krisp from treating Desk's voice and agent processes as meetings to record, and tells the Mac
/// audio engine when Krisp is the microphone.
///
/// The only write is `excludeDesk`, which must be called from an explicit user action. It backs the file up
/// first and writes nothing unless the file looks exactly as expected.
public enum KrispGuardHelper {
    public static let exclusionKey = "BLOCKED_USER_APPS"
    public static let deskProcessNames = ["agy", "ghostty", "desk", "desk-audio-bridge", "node", "sshd-session"]

    public enum Status: Equatable, Sendable {
        case notInstalled
        case excluded
        case needsExclusion(missing: [String])
        case unreadable
    }

    public enum GuardError: Error, LocalizedError, Equatable, Sendable {
        case notInstalled
        case unexpectedFormat

        public var errorDescription: String? {
            switch self {
            case .notInstalled:
                return "Krisp's settings file was not found."
            case .unexpectedFormat:
                return "Krisp's settings file is not in the expected format, so nothing was changed."
            }
        }
    }

    public static func isKrispDevice(_ name: String) -> Bool {
        name.range(of: "krisp", options: .caseInsensitive) != nil
    }

    public static var defaultConfigURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/Krisp/userConfigs.json")
    }

    public static func status(at url: URL = defaultConfigURL) -> Status {
        guard FileManager.default.fileExists(atPath: url.path) else { return .notInstalled }
        guard let data = try? Data(contentsOf: url), let config = try? parse(data) else { return .unreadable }
        let missing = missingNames(config.excluded)
        return missing.isEmpty ? .excluded : .needsExclusion(missing: missing)
    }

    /// Adds Desk's process names to Krisp's exclusion list. Returns the backup made, or nil when every
    /// name was already there and nothing was written.
    @discardableResult
    public static func excludeDesk(at url: URL = defaultConfigURL, now: Date = Date()) throws -> URL? {
        let file = url.resolvingSymlinksInPath()
        let manager = FileManager.default
        guard manager.fileExists(atPath: file.path) else { throw GuardError.notInstalled }
        let original = try Data(contentsOf: file)
        let config = try parse(original)
        let missing = missingNames(config.excluded)
        guard !missing.isEmpty else { return nil }

        var root = config.root
        root[exclusionKey] = config.excluded + missing
        let merged = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let backup = file.deletingLastPathComponent()
            .appendingPathComponent("userConfigs.backup-\(formatter.string(from: now)).json")
        try original.write(to: backup, options: .withoutOverwriting)

        let permissions = try manager.attributesOfItem(atPath: file.path)[.posixPermissions]
        if let permissions {
            try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: backup.path)
        }
        try merged.write(to: file, options: .atomic)
        if let permissions {
            try manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        }
        return backup
    }

    private static func missingNames(_ excluded: [String]) -> [String] {
        deskProcessNames.filter { !excluded.contains($0) }
    }

    private static func parse(_ data: Data) throws -> (root: [String: Any], excluded: [String]) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw GuardError.unexpectedFormat
        }
        if let value = root[exclusionKey] {
            guard let excluded = value as? [String] else { throw GuardError.unexpectedFormat }
            return (root, excluded)
        }
        // The list living somewhere deeper means a layout this code does not know.
        if containsKey(root) { throw GuardError.unexpectedFormat }
        return (root, [])
    }

    private static func containsKey(_ value: Any) -> Bool {
        if let object = value as? [String: Any] {
            return object[exclusionKey] != nil || object.values.contains(where: containsKey)
        }
        if let list = value as? [Any] { return list.contains(where: containsKey) }
        return false
    }
}
