import Foundation

public struct FileMapCategory: Sendable, Equatable, Identifiable {
    /// A `FileMapCategoryKind` for the six shared ones, "c1" for one made here.
    public let id: String
    public let name: String
    /// For the small overview cards.
    public let label: String
    public let symbolName: String
    public let isOwn: Bool
}

public struct FileMapFile: Sendable, Equatable, Identifiable {
    public let item: MasterFileItem
    public let location: FileMapLocation
    public let autoName: String
    let key: String
    /// Where the file belongs by itself.
    public let home: FileMapSpot
    /// Where it is on the map.
    public internal(set) var spot: FileMapSpot

    public var id: String { item.path }
    public var isMoved: Bool { spot != home }

    /// Only files called index.html need another name; the rest keep a readable form of their own.
    public func name(auto: Bool) -> String { location.isIndex && !auto ? location.base : autoName }

    public func isRecent(nowMs: Double) -> Bool { nowMs - item.mtimeMs <= 48 * 3_600_000 }
}

public struct FileMapProject: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// The project's name in the index, nil for one made here.
    public let indexName: String?
    public let isPinned: Bool
    public let categories: [FileMapCategory]
    /// Files by category, pinned first, then newest first.
    public internal(set) var bays: [[FileMapFile]]
    /// Files of this project the index has but this device has not loaded.
    public let unloadedCount: Int

    public var isOwn: Bool { indexName == nil }
    public var files: [FileMapFile] { bays.flatMap { $0 } }
    public var fileCount: Int { bays.reduce(unloadedCount) { $0 + $1.count } }
    public var newestMs: Double? { bays.lazy.flatMap { $0 }.map(\.item.mtimeMs).max() }
}

/// The index as the map reads it. Naming and sorting run once per answer, not once per change on the map.
struct FileMapCatalog: Equatable {
    var files: [FileMapFile] = []
    /// Indexed projects, pinned first, then the most recently active, with how many of their files are loaded.
    var projects: [(id: String, project: MasterFileProject, loaded: Int)] = []

    init() {}

    init(items: [MasterFileItem], projects: [MasterFileProject], roots: [String], keys: FileMapKeys) {
        var ids: [String: String] = [:]
        func id(_ name: String) -> String {
            if let known = ids[name] { return known }
            let made = keys.project(name)
            ids[name] = made
            return made
        }
        files = items.map { item in
            let project = Self.projectName(of: item)
            let location = FileMapLocation(path: item.path, project: project, roots: roots)
            let name = FileMapNaming.resolveName(location, projectName: project).name
            let home = FileMapSpot(project: id(project), category: FileMapNaming.classify(location, name: name).rawValue)
            return FileMapFile(item: item, location: location, autoName: name, key: keys.file(item.path), home: home, spot: home)
        }
        let loaded = Dictionary(grouping: files, by: \.home.project)
        var names: Set<String> = []
        var listed = projects.filter { names.insert($0.name).inserted }
        // An older server may leave out a project whose files it lists.
        for (name, id) in ids.sorted(by: { $0.key < $1.key }) where !names.contains(name) {
            listed.append(MasterFileProject(name: name, count: loaded[id]?.count ?? 0))
        }
        self.projects = listed.map { (id($0.name), $0, loaded[id($0.name)]?.count ?? 0) }
    }

    private static func projectName(of item: MasterFileItem) -> String {
        item.project.isEmpty ? item.sourceRoot.rawValue.capitalized : item.project
    }

    static func == (a: FileMapCatalog, b: FileMapCatalog) -> Bool {
        a.files == b.files && a.projects.elementsEqual(b.projects) { $0 == $1 }
    }
}

/// Everything on the map: the index with the user's edits on top.
public struct FileMapScene: Sendable, Equatable {
    public private(set) var projects: [FileMapProject] = []
    private var places: [String: (project: Int, bay: Int, index: Int)] = [:]
    /// Moved files that are not among the loaded ones.
    private(set) var missingFileCount = 0

    public static let empty = FileMapScene()

    private init() {}

    init(catalog: FileMapCatalog, edits: FileMapEdits, known: [String]) {
        let shared = FileMapCategoryKind.allCases.map { kind in
            let renamed = edits.names[kind.rawValue]
            return FileMapCategory(
                id: kind.rawValue, name: renamed ?? kind.title, label: renamed ?? kind.shortTitle,
                symbolName: kind.symbolName, isOwn: false
            )
        }
        func categories(_ project: String) -> [FileMapCategory] {
            shared + (edits.categories[project] ?? []).map {
                FileMapCategory(id: $0.id, name: $0.name, label: $0.name, symbolName: "folder", isOwn: true)
            }
        }
        func project(_ id: String, _ name: String, _ index: MasterFileProject?, unloaded: Int) -> FileMapProject {
            let categories = categories(id)
            return FileMapProject(
                id: id, name: name, indexName: index?.name, isPinned: index?.pinned ?? false, categories: categories,
                bays: Array(repeating: [], count: categories.count), unloadedCount: unloaded
            )
        }

        // An indexed project is on the map while it has loaded files or something of the user's.
        let used = Set(edits.assignments.values.map(\.project)).union(edits.categories.keys)
        let rank = Dictionary(known.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        projects = catalog.projects
            .filter { $0.loaded > 0 || used.contains($0.id) }
            .enumerated()
            .sorted { (rank[$0.element.id] ?? .max, $0.offset) < (rank[$1.element.id] ?? .max, $1.offset) }
            .map { _, entry in
                project(
                    entry.id, edits.names[entry.id] ?? entry.project.name, entry.project,
                    unloaded: max(0, entry.project.count - entry.loaded)
                )
            }
        projects += edits.made.map { project($0.id, $0.name, nil, unloaded: 0) }
        if !edits.placement.order.isEmpty {
            let order = Dictionary(edits.placement.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            projects = projects.enumerated()
                .sorted { (order[$0.element.id] ?? .max, $0.offset) < (order[$1.element.id] ?? .max, $1.offset) }
                .map(\.element)
        }

        var spots: [FileMapSpot: (project: Int, bay: Int)] = [:]
        for (index, project) in projects.enumerated() {
            for (bay, category) in project.categories.enumerated() {
                spots[FileMapSpot(project: project.id, category: category.id)] = (index, bay)
            }
        }
        var found = 0
        for var file in catalog.files {
            if let moved = edits.assignments[file.key] {
                found += 1
                if spots[moved] != nil { file.spot = moved }
            }
            guard let place = spots[file.spot] else { continue }
            projects[place.project].bays[place.bay].append(file)
        }
        missingFileCount = edits.assignments.count - found
        for index in projects.indices {
            for bay in projects[index].bays.indices {
                projects[index].bays[bay].sort { a, b in
                    if a.item.isFilePinned != b.item.isFilePinned { return a.item.isFilePinned }
                    return a.item.mtimeMs != b.item.mtimeMs ? a.item.mtimeMs > b.item.mtimeMs : a.id < b.id
                }
                for (position, file) in projects[index].bays[bay].enumerated() { places[file.id] = (index, bay, position) }
            }
        }
    }

    public var fileCount: Int { places.count }
    public var files: [FileMapFile] { projects.flatMap(\.files) }

    public func project(_ id: String) -> FileMapProject? { projects.first { $0.id == id } }

    public func file(_ path: String) -> FileMapFile? {
        places[path].map { projects[$0.project].bays[$0.bay][$0.index] }
    }

    public func category(_ spot: FileMapSpot) -> FileMapCategory? {
        project(spot.project)?.categories.first { $0.id == spot.category }
    }

    /// "Desk, Reports".
    public func title(of spot: FileMapSpot) -> String {
        [project(spot.project)?.name, category(spot)?.name].compactMap { $0 }.joined(separator: ", ")
    }

    public static func == (a: FileMapScene, b: FileMapScene) -> Bool {
        a.projects == b.projects && a.missingFileCount == b.missingFileCount
    }
}

/// The Edit project window while it is open.
public struct FileMapProjectDraft: Sendable, Equatable {
    public struct Row: Sendable, Equatable, Identifiable {
        public let id: Int
        /// Nil for a category that was just added.
        public let category: String?
        public let isOwn: Bool
        public let title: String
        public let symbolName: String
        public var name: String
    }

    public enum Field: Sendable, Hashable { case name, category(Int) }

    public struct Problem: Sendable, Equatable {
        public let field: Field
        public let message: String
    }

    /// Nil for a new project.
    public let projectID: String?
    public var name: String
    public var rows: [Row]
    private var nextRow: Int

    public init() {
        projectID = nil
        name = ""
        rows = []
        nextRow = 0
    }

    public init(_ project: FileMapProject) {
        projectID = project.id
        name = project.name
        rows = project.categories.enumerated().map { index, category in
            Row(
                id: index, category: category.id, isOwn: category.isOwn, title: category.name,
                symbolName: category.symbolName, name: category.name
            )
        }
        nextRow = rows.count
    }

    @discardableResult
    public mutating func addCategory() -> Int {
        rows.append(Row(id: nextRow, category: nil, isOwn: true, title: "", symbolName: "folder", name: ""))
        nextRow += 1
        return nextRow - 1
    }

    public mutating func removeCategory(_ row: Int) { rows.removeAll { $0.id == row && $0.isOwn } }

    /// Files whose category is no longer in the list.
    public func filesWithoutCategory(in scene: FileMapScene) -> Int {
        guard let project = projectID.flatMap(scene.project) else { return 0 }
        let kept = Set(rows.compactMap(\.category))
        return zip(project.categories, project.bays).filter { !kept.contains($0.0.id) }.reduce(0) { $0 + $1.1.count }
    }

    /// Rows that count: a new one left blank is ignored.
    private var filled: [Row] { rows.filter { $0.category != nil || !FileMapEdits.tidy($0.name).isEmpty } }

    public func problem(in scene: FileMapScene) -> Problem? {
        let name = FileMapEdits.tidy(name)
        if name.isEmpty { return Problem(field: .name, message: FileMapCopy.errEmpty.text) }
        let others = scene.projects.filter { $0.id != projectID }
        if others.contains(where: { FileMapEdits.alike($0.name, name) }) {
            return Problem(field: .name, message: FileMapCopy.errProject.text)
        }
        var taken: [String] = []
        for row in filled {
            let name = FileMapEdits.tidy(row.name)
            if name.isEmpty { return Problem(field: .category(row.id), message: FileMapCopy.errEmpty.text) }
            if taken.contains(where: { FileMapEdits.alike($0, name) }) {
                return Problem(field: .category(row.id), message: FileMapCopy.errCategory.text)
            }
            taken.append(name)
            // A shared name shows in every project, so it must be free in all of them.
            if !row.isOwn, name != row.title, let other = others.first(where: { other in
                other.categories.contains { $0.isOwn && FileMapEdits.alike($0.name, name) }
            }) {
                return Problem(field: .category(row.id), message: FileMapCopy.errShared.text(["project": other.name]))
            }
        }
        return nil
    }

    /// `edits` with this window's changes. Call only without a `problem`.
    func applied(to edits: FileMapEdits, project: FileMapProject?) -> FileMapEdits {
        var next = edits
        let name = FileMapEdits.tidy(name)
        guard let project else {
            next.made.append(.init(id: next.nextID("x"), name: name))
            return next
        }
        if let index = next.made.firstIndex(where: { $0.id == project.id }) {
            next.made[index].name = name
        } else {
            next.names[project.id] = name == project.indexName ? nil : name
        }
        for row in filled where !row.isOwn {
            guard let kind = row.category.flatMap(FileMapCategoryKind.init(rawValue:)) else { continue }
            let name = FileMapEdits.tidy(row.name)
            next.names[kind.rawValue] = name == kind.title ? nil : name
        }
        let own = filled.filter(\.isOwn).map { row in
            FileMapEdits.Named(id: row.category ?? next.nextID("c"), name: FileMapEdits.tidy(row.name))
        }
        next.categories[project.id] = own.isEmpty ? nil : own
        let kept = Set(own.map(\.id) + FileMapCategoryKind.allCases.map(\.rawValue))
        next.assignments = next.assignments.filter { $0.value.project != project.id || kept.contains($0.value.category) }
        return next
    }
}
