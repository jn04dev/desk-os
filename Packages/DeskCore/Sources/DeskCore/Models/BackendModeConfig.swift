import Foundation

/// What `config.json` of Desk Server says about who runs the backend. Desk Server reads the same key, and only
/// there, so this file is the one place that decides it.
public enum BackendModeSetting: Sendable, Equatable {
    /// Desk was never used on this Mac: no settings and no data.
    case newMac
    /// There are settings or data but no word on the mode. Desk Server takes that as `external`, and so does Desk.
    case unset
    case set(DeskBackendMode)
}

public enum BackendModeConfigError: Error, Sendable, Equatable {
    case notAnObject
    case unknownMode
    /// The key is there already. Desk writes the mode once and never changes it.
    case alreadySet
}

/// Reads and adds `backendMode` in the text of `config.json`.
///
/// The file belongs to the person, who may have written it by hand. So Desk adds its one line and leaves every
/// other byte as it is, instead of writing the whole file anew.
public enum BackendModeConfig {
    static let key = "backendMode"

    /// The mode in the file, or nil when the file does not name one.
    public static func mode(in data: Data) throws -> DeskBackendMode? {
        guard let value = try object(data)[key] else { return nil }
        guard let text = value as? String, let mode = DeskBackendMode(rawValue: text) else {
            throw BackendModeConfigError.unknownMode
        }
        return mode
    }

    public static func newFile(mode: DeskBackendMode) -> Data {
        Data("{\n  \"\(key)\": \"\(mode.rawValue)\"\n}\n".utf8)
    }

    public static func adding(_ mode: DeskBackendMode, to data: Data) throws -> Data {
        let before = try object(data)
        guard before[key] == nil else { throw BackendModeConfigError.alreadySet }
        // The file is a JSON object, so its first brace opens it.
        guard let brace = data.firstIndex(of: UInt8(ascii: "{")) else { throw BackendModeConfigError.notAnObject }
        let line = "\n  \"\(key)\": \"\(mode.rawValue)\"" + (before.isEmpty ? "\n" : ",")
        var result = data
        result.insert(contentsOf: Data(line.utf8), at: data.index(after: brace))

        var expected = before
        expected[key] = mode.rawValue
        guard try NSDictionary(dictionary: object(result)).isEqual(to: expected) else {
            throw BackendModeConfigError.notAnObject
        }
        return result
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BackendModeConfigError.notAnObject
        }
        return object
    }
}
