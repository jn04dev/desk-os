import Foundation

/// Wire models for the Master File Index (JND-148): one recency-ordered list of the files worth opening
/// across every project, with pinned files and projects (`GET /api/files/index`, `/api/files/pins`).
///
/// Decoding is lenient on purpose. A newer Desk Server can add kinds, buckets or roots, and one row this
/// app does not understand must never hide the rest of the list.

public enum MasterFileKind: String, Codable, CaseIterable, Sendable {
    case html, markdown, pdf, image, spreadsheet, deck, folder, other

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MasterFileKind(rawValue: raw) ?? .other
    }

    /// Short label for a row.
    public var displayLabel: String {
        switch self {
        case .html: return "HTML"
        case .markdown: return "Report"
        case .pdf: return "PDF"
        case .image: return "Image"
        case .spreadsheet: return "Sheet"
        case .deck: return "Deck"
        case .folder: return "Folder"
        case .other: return "File"
        }
    }

    /// SF Symbol for a row.
    public var symbolName: String {
        switch self {
        case .html: return "globe"
        case .markdown: return "doc.text"
        case .pdf: return "doc.richtext"
        case .image: return "photo"
        case .spreadsheet: return "tablecells"
        case .deck: return "rectangle.on.rectangle"
        case .folder: return "folder"
        case .other: return "doc"
        }
    }
}

public enum MasterFileBucket: String, Codable, Sendable {
    case pinned
    case last7Days = "last_7d"
    case last30Days = "last_30d"
    case last6Months = "last_6m"
    case older
    /// A bucket this app does not know. Such a file is placed by its modified time.
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MasterFileBucket(rawValue: raw) ?? .unknown
    }

    /// The server's own age limits.
    public static func recency(mtimeMs: Double, nowMs: Double) -> MasterFileBucket {
        let days = (nowMs - mtimeMs) / 86_400_000
        if days <= 7 { return .last7Days }
        if days <= 30 { return .last30Days }
        return days <= 180 ? .last6Months : .older
    }
}

public enum MasterFileSourceRoot: String, Codable, Sendable {
    case vault, scratch, dev, feed, other

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = MasterFileSourceRoot(rawValue: raw) ?? .other
    }
}

public enum MasterFilePinTarget: String, Codable, Sendable {
    case file, project
}

public struct MasterFileItem: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let path: String
    public let name: String
    public let project: String
    public let kind: MasterFileKind
    public let sizeBytes: Double
    public let mtimeMs: Double
    public let bucket: MasterFileBucket
    /// True when the file or its project is pinned; `pinKind` says which.
    public let pinned: Bool
    public let pinKind: MasterFilePinTarget?
    public let sourceRoot: MasterFileSourceRoot
    /// Whether Desk can show the file now, without a cloud download.
    public let previewable: Bool

    public init(
        id: String,
        path: String,
        name: String,
        project: String,
        kind: MasterFileKind = .other,
        sizeBytes: Double = 0,
        mtimeMs: Double = 0,
        bucket: MasterFileBucket = .unknown,
        pinned: Bool = false,
        pinKind: MasterFilePinTarget? = nil,
        sourceRoot: MasterFileSourceRoot = .other,
        previewable: Bool = true
    ) {
        self.id = id
        self.path = path
        self.name = name
        self.project = project
        self.kind = kind
        self.sizeBytes = sizeBytes
        self.mtimeMs = mtimeMs
        self.bucket = bucket
        self.pinned = pinned
        self.pinKind = pinKind
        self.sourceRoot = sourceRoot
        self.previewable = previewable
    }

    /// Only the path is required: without it there is nothing to open.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let path = try c.decode(String.self, forKey: .path)
        let name = try c.decodeIfPresent(String.self, forKey: .name) ?? (path as NSString).lastPathComponent
        self.init(
            id: try c.decodeIfPresent(String.self, forKey: .id) ?? path,
            path: path,
            name: name,
            project: try c.decodeIfPresent(String.self, forKey: .project) ?? "",
            kind: try c.decodeIfPresent(MasterFileKind.self, forKey: .kind) ?? .other,
            sizeBytes: try c.decodeIfPresent(Double.self, forKey: .sizeBytes) ?? 0,
            mtimeMs: try c.decodeIfPresent(Double.self, forKey: .mtimeMs) ?? 0,
            bucket: try c.decodeIfPresent(MasterFileBucket.self, forKey: .bucket) ?? .unknown,
            pinned: try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false,
            pinKind: (try? c.decodeIfPresent(MasterFilePinTarget.self, forKey: .pinKind)) ?? nil,
            sourceRoot: try c.decodeIfPresent(MasterFileSourceRoot.self, forKey: .sourceRoot) ?? .other,
            previewable: try c.decodeIfPresent(Bool.self, forKey: .previewable) ?? true
        )
    }

    /// The file itself is pinned, not only its project.
    public var isFilePinned: Bool { pinKind == .file || (pinKind == nil && bucket == .pinned) }

    func withPin(_ kind: MasterFilePinTarget?, nowMs: Double) -> MasterFileItem {
        MasterFileItem(
            id: id,
            path: path,
            name: name,
            project: project,
            kind: self.kind,
            sizeBytes: sizeBytes,
            mtimeMs: mtimeMs,
            bucket: kind == .file ? .pinned : (bucket == .pinned ? .recency(mtimeMs: mtimeMs, nowMs: nowMs) : bucket),
            pinned: kind != nil,
            pinKind: kind,
            sourceRoot: sourceRoot,
            previewable: previewable
        )
    }
}

public struct MasterFileProject: Codable, Sendable, Identifiable, Hashable {
    public var id: String { name }
    public let name: String
    public let count: Int
    public let latestMtimeMs: Double
    public let pinned: Bool

    public init(name: String, count: Int = 0, latestMtimeMs: Double = 0, pinned: Bool = false) {
        self.name = name
        self.count = count
        self.latestMtimeMs = latestMtimeMs
        self.pinned = pinned
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try c.decode(String.self, forKey: .name),
            count: try c.decodeIfPresent(Int.self, forKey: .count) ?? 0,
            latestMtimeMs: try c.decodeIfPresent(Double.self, forKey: .latestMtimeMs) ?? 0,
            pinned: try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        )
    }
}

public struct MasterFilePin: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let targetType: MasterFilePinTarget
    /// Absolute path of a file, or a project name.
    public let target: String
    public let label: String
    public let createdAt: String

    public init(id: String, targetType: MasterFilePinTarget, target: String, label: String = "", createdAt: String = "") {
        self.id = id
        self.targetType = targetType
        self.target = target
        self.label = label
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            targetType: try c.decode(MasterFilePinTarget.self, forKey: .targetType),
            target: try c.decode(String.self, forKey: .target),
            label: try c.decodeIfPresent(String.self, forKey: .label) ?? "",
            createdAt: try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        )
    }
}

/// Decodes a list and leaves out the entries it cannot read.
private struct LenientList<Element: Decodable>: Decodable {
    private struct Entry: Decodable {
        let value: Element?
        init(from decoder: Decoder) throws {
            value = try? Element(from: decoder)
        }
    }

    let elements: [Element]

    init(from decoder: Decoder) throws {
        elements = try [Entry](from: decoder).compactMap(\.value)
    }
}

public struct MasterFileIndexResponse: Decodable, Sendable, Equatable {
    public let generatedAt: Double
    /// Files that match the request, before its limit.
    public let totalCount: Int
    /// Every indexed project, whatever the filters.
    public let projects: [MasterFileProject]
    public let pins: [MasterFilePin]
    public let items: [MasterFileItem]
    public let rootsScanned: [String]
    public let devDriveMounted: Bool
    /// Files the server left out because its index was full.
    public let omittedCount: Int
    /// Folders whose scan ran out of time.
    public let partialRoots: [String]

    public init(
        generatedAt: Double,
        totalCount: Int? = nil,
        projects: [MasterFileProject] = [],
        pins: [MasterFilePin] = [],
        items: [MasterFileItem] = [],
        rootsScanned: [String] = [],
        devDriveMounted: Bool = false,
        omittedCount: Int = 0,
        partialRoots: [String] = []
    ) {
        self.generatedAt = generatedAt
        self.totalCount = totalCount ?? items.count
        self.projects = projects
        self.pins = pins
        self.items = items
        self.rootsScanned = rootsScanned
        self.devDriveMounted = devDriveMounted
        self.omittedCount = omittedCount
        self.partialRoots = partialRoots
    }

    private enum CodingKeys: String, CodingKey {
        case generatedAt, totalCount, projects, pins, items, rootsScanned, devDriveMounted, omittedCount, partialRoots
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            // File ages are counted from this time, so a missing one becomes now.
            generatedAt: try c.decodeIfPresent(Double.self, forKey: .generatedAt) ?? Date().timeIntervalSince1970 * 1000,
            totalCount: try c.decodeIfPresent(Int.self, forKey: .totalCount),
            projects: try c.decodeIfPresent(LenientList<MasterFileProject>.self, forKey: .projects)?.elements ?? [],
            pins: try c.decodeIfPresent(LenientList<MasterFilePin>.self, forKey: .pins)?.elements ?? [],
            // Required: any other JSON answer must not read as an empty index.
            items: try c.decode(LenientList<MasterFileItem>.self, forKey: .items).elements,
            rootsScanned: try c.decodeIfPresent([String].self, forKey: .rootsScanned) ?? [],
            devDriveMounted: try c.decodeIfPresent(Bool.self, forKey: .devDriveMounted) ?? false,
            omittedCount: try c.decodeIfPresent(Int.self, forKey: .omittedCount) ?? 0,
            partialRoots: try c.decodeIfPresent([String].self, forKey: .partialRoots) ?? []
        )
    }

    /// The same index with `pins` in force, so a pin shows at once and not after the next fetch.
    public func applying(pins: [MasterFilePin]) -> MasterFileIndexResponse {
        let files = Set(pins.filter { $0.targetType == .file }.map(\.target))
        let pinnedProjects = Set(pins.filter { $0.targetType == .project }.map { $0.target.lowercased() })
        return MasterFileIndexResponse(
            generatedAt: generatedAt,
            totalCount: totalCount,
            projects: projects.map {
                MasterFileProject(
                    name: $0.name,
                    count: $0.count,
                    latestMtimeMs: $0.latestMtimeMs,
                    pinned: pinnedProjects.contains($0.name.lowercased())
                )
            },
            pins: pins,
            items: items.map { item in
                let kind: MasterFilePinTarget? = files.contains(item.path)
                    ? .file
                    : (pinnedProjects.contains(item.project.lowercased()) ? .project : nil)
                return item.withPin(kind, nowMs: generatedAt)
            },
            rootsScanned: rootsScanned,
            devDriveMounted: devDriveMounted,
            omittedCount: omittedCount,
            partialRoots: partialRoots
        )
    }
}

public enum MasterFileIndexFetchResult: Sendable, Equatable {
    case loaded(MasterFileIndexResponse)
    /// The server has no such route: it is older than the Master File Index.
    case unsupportedServer
    /// Private local access is locked on this device.
    case locked
}

public struct MasterFilePinRequest: Encodable, Sendable, Equatable {
    public let targetType: MasterFilePinTarget
    public let target: String
    public let label: String?

    public init(targetType: MasterFilePinTarget, target: String, label: String? = nil) {
        self.targetType = targetType
        self.target = target
        self.label = label
    }
}

/// Answer to adding or removing a pin. `pins` is nil when the server did not list them.
public struct MasterFilePinResponse: Decodable, Sendable, Equatable {
    public let pins: [MasterFilePin]?

    private enum CodingKeys: String, CodingKey { case pins }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pins = try c.decodeIfPresent(LenientList<MasterFilePin>.self, forKey: .pins)?.elements
    }
}

/// The kind pills above the list.
public enum MasterFileKindFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case html = "HTML"
    case reports = "Reports"
    case pdf = "PDF"
    case images = "Images"
    case sheets = "Sheets"

    public var id: String { rawValue }

    /// The one kind this pill shows, nil for All.
    public var kind: MasterFileKind? {
        switch self {
        case .all: return nil
        case .html: return .html
        case .reports: return .markdown
        case .pdf: return .pdf
        case .images: return .image
        case .sheets: return .spreadsheet
        }
    }
}

/// What the list is narrowed to.
public struct MasterFileFilter: Sendable, Equatable {
    /// The server refuses a longer search text.
    static let maxQueryLength = 200

    public var search: String
    public var project: String?
    public var kind: MasterFileKindFilter

    public init(search: String = "", project: String? = nil, kind: MasterFileKindFilter = .all) {
        var text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        // Counted in UTF-16 units, as the server counts.
        while text.utf16.count > Self.maxQueryLength { text.removeLast() }
        self.search = text
        self.project = project
        self.kind = kind
    }

    public var isEmpty: Bool { search.isEmpty && project == nil && kind == .all }

    public func queryItems(limit: Int, refresh: Bool) -> [URLQueryItem] {
        var query: [URLQueryItem] = []
        if !search.isEmpty { query.append(URLQueryItem(name: "q", value: search)) }
        if let project { query.append(URLQueryItem(name: "project", value: project)) }
        if let kind = kind.kind { query.append(URLQueryItem(name: "kind", value: kind.rawValue)) }
        query.append(URLQueryItem(name: "limit", value: String(limit)))
        if refresh { query.append(URLQueryItem(name: "refresh", value: "1")) }
        return query
    }
}
