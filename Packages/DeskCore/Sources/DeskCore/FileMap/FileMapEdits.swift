import CryptoKit
import Foundation

/// A category of a project.
public struct FileMapSpot: Codable, Sendable, Hashable {
    public let project: String
    public let category: String

    public init(project: String, category: String) {
        self.project = project
        self.category = category
    }
}

/// What the user changed on the map: new projects and categories, names, where files were moved, and where
/// projects sit. It lies on top of the index and never changes a file.
///
/// Nothing here says which file or indexed project is meant: both are known by a `FileMapKeys` digest only.
public struct FileMapEdits: Codable, Sendable, Equatable {
    public struct Named: Codable, Sendable, Equatable {
        public let id: String
        public var name: String
    }

    static let maxNameLength = 40

    /// Counts up, so a new project or category never takes the id of a deleted one.
    var counter = 0
    /// Projects made here, "x1", "x2".
    var made: [Named] = []
    /// Categories made here, "c3", by project.
    var categories: [String: [Named]] = [:]
    /// New names for indexed projects and for the six shared categories.
    var names: [String: String] = [:]
    /// Moved files, by file key.
    var assignments: [String: FileMapSpot] = [:]
    public internal(set) var placement = FileMapPlacement()

    public init() {}

    static func tidy(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.prefix(maxNameLength).trimmingCharacters(in: .whitespaces)
    }

    static func alike(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    mutating func nextID(_ prefix: String) -> String {
        counter += 1
        return "\(prefix)\(counter)"
    }

    /// Takes a project the user made off the map. Its files go back to where they came from.
    mutating func deleteProject(_ id: String) {
        made.removeAll { $0.id == id }
        categories[id] = nil
        placement.positions[id] = nil
        placement.order.removeAll { $0 == id }
        assignments = assignments.filter { $0.value.project != id }
    }

    // MARK: - Reading saved edits

    private enum CodingKeys: String, CodingKey { case counter, made, categories, names, assignments, placement }
    private enum PlacementKeys: String, CodingKey { case format, snap, order, positions }

    /// Leaves out what cannot be read instead of failing.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    /// Checks saved edits piece by piece: a damaged piece is dropped, the rest is kept.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var ids: Set<String> = []
        func isOwnID(_ id: String, _ prefix: Character) -> Bool {
            let digits = id.dropFirst()
            return id.first == prefix && (1...6).contains(digits.count) && digits.allSatisfy { $0.isASCII && $0.isNumber }
        }
        func read(_ list: [Lossy<Named>], _ prefix: Character) -> [Named] {
            list.compactMap(\.value).compactMap { entry in
                let name = Self.tidy(entry.name)
                guard isOwnID(entry.id, prefix), !name.isEmpty, ids.insert(entry.id).inserted else { return nil }
                return Named(id: entry.id, name: name)
            }
        }
        made = read((try? c.decode([Lossy<Named>].self, forKey: .made)) ?? [], "x")
        let places = Set(made.map(\.id))
        func isProject(_ id: String) -> Bool { places.contains(id) || FileMapKeys.isProjectKey(id) }
        let shared = Set(FileMapCategoryKind.allCases.map(\.rawValue))

        for (project, list) in (try? c.decode([String: Lossy<[Lossy<Named>]>].self, forKey: .categories)) ?? [:] where isProject(project) {
            let kept = read(list.value ?? [], "c")
            if !kept.isEmpty { categories[project] = kept }
        }
        for (id, name) in (try? c.decode([String: Lossy<String>].self, forKey: .names)) ?? [:] {
            guard shared.contains(id) || FileMapKeys.isProjectKey(id), let name = name.value.map(Self.tidy), !name.isEmpty else { continue }
            names[id] = name
        }
        for (file, spot) in (try? c.decode([String: Lossy<FileMapSpot>].self, forKey: .assignments)) ?? [:] {
            guard FileMapKeys.isFileKey(file), let spot = spot.value, isProject(spot.project),
                  shared.contains(spot.category) || categories[spot.project]?.contains(where: { $0.id == spot.category }) == true
            else { continue }
            assignments[file] = spot
        }
        counter = max((try? c.decode(Int.self, forKey: .counter)) ?? 0, ids.compactMap { Int($0.dropFirst()) }.max() ?? 0)

        guard let p = try? c.nestedContainer(keyedBy: PlacementKeys.self, forKey: .placement) else { return }
        placement.snap = (try? p.decode(Bool.self, forKey: .snap)) ?? true
        var seen: Set<String> = []
        placement.order = ((try? p.decode([Lossy<String>].self, forKey: .order)) ?? [])
            .compactMap(\.value).filter { isProject($0) && seen.insert($0).inserted }
        let format = (try? p.decode(FileMapFormatKind.self, forKey: .format)) ?? .grid
        guard format == .own else {
            placement.format = format
            return
        }
        for (id, cell) in (try? p.decode([String: Lossy<FileMapCell>].self, forKey: .positions)) ?? [:] {
            let far = 2 * FileMapBoard.limit
            guard isProject(id), let cell = cell.value, abs(cell.x) <= far, abs(cell.y) <= far else { continue }
            placement.positions[id] = cell
        }
        if !placement.positions.isEmpty { placement.format = .own }
    }
}

/// Turns file paths and project names into digests, so that what is saved on this device names neither.
/// The salt is made on the device, so a digest cannot be matched against a list of likely paths from elsewhere.
public struct FileMapKeys: Sendable, Equatable {
    let salt: String

    static func makeSalt() -> String { UUID().uuidString }

    func project(_ name: String) -> String { "p" + digest("project\n" + name) }
    func file(_ path: String) -> String { "f" + digest("file\n" + path) }

    private func digest(_ text: String) -> String {
        SHA256.hash(data: Data((salt + text).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func isProjectKey(_ id: String) -> Bool { isKey(id, "p") }
    static func isFileKey(_ id: String) -> Bool { isKey(id, "f") }
    private static func isKey(_ id: String, _ prefix: Character) -> Bool {
        id.first == prefix && id.count == 25 && id.dropFirst().allSatisfy(\.isHexDigit)
    }
}

/// The map as kept on this device in `UserDefaults`.
struct FileMapSaved: Codable, Equatable {
    static let defaultsKey = "desk.fileMap.v1"
    /// A copy of saved edits that could not be read. Work is never thrown away.
    static let damagedKey = "desk.fileMap.v1.damaged"

    var version = 1
    var salt = FileMapKeys.makeSalt()
    /// Indexed projects in the order this device first saw them, so the map keeps its shape when another
    /// project becomes the most recent one.
    var known: [String] = []
    var edits = FileMapEdits()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        guard version == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c, debugDescription: "unknown version")
        }
        salt = try c.decode(String.self, forKey: .salt)
        known = ((try? c.decode([String].self, forKey: .known)) ?? []).filter(FileMapKeys.isProjectKey)
        edits = try c.decode(FileMapEdits.self, forKey: .edits)
    }

    static func load(from defaults: UserDefaults?) -> (saved: FileMapSaved, isDamaged: Bool) {
        guard let data = defaults?.data(forKey: defaultsKey) else { return (FileMapSaved(), false) }
        if let saved = try? JSONDecoder().decode(FileMapSaved.self, from: data) { return (saved, false) }
        defaults?.set(data, forKey: damagedKey)
        return (FileMapSaved(), true)
    }

    func save(to defaults: UserDefaults?) {
        guard let defaults, let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    static func erase(from defaults: UserDefaults?) {
        defaults?.removeObject(forKey: defaultsKey)
        defaults?.removeObject(forKey: damagedKey)
    }
}
