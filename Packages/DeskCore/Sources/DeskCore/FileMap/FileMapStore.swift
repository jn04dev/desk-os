import CoreGraphics
import Foundation
import Observation

/// Files the map can narrow to. The kinds are also asked of the server, which searches files not loaded here.
public enum FileMapFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case html = "HTML"
    case pdf = "PDF"
    case images = "Images"
    case sheets = "Sheets"
    case recent = "Last 48h"
    case pinned = "Pinned"
    case autoNamed = "Auto-named"

    public var id: String { rawValue }

    var kind: MasterFileKindFilter {
        switch self {
        case .html: return .html
        case .pdf: return .pdf
        case .images: return .images
        case .sheets: return .sheets
        case .all, .recent, .pinned, .autoNamed: return .all
        }
    }
}

public enum FileMapGrouping: Sendable, CaseIterable { case project, category, recent }

/// A list in the Index under one heading.
public struct FileMapIndexGroup: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    /// Category lists inside a project; one list without a title otherwise.
    public let lists: [(id: String, title: String?, files: [FileMapFile])]
    public var count: Int { lists.reduce(0) { $0 + $1.files.count } }

    public static func == (a: FileMapIndexGroup, b: FileMapIndexGroup) -> Bool {
        a.id == b.id && a.title == b.title && a.lists.elementsEqual(b.lists) { $0 == $1 }
    }
}

public enum FileMapDialog: Sendable, Equatable, Identifiable {
    case newProject
    case editProject(String, category: String?)
    case deleteProject(String)
    case move(String)
    case addFiles(FileMapSpot)
    case reset

    public var id: String { "\(self)" }
}

public struct FileMapToast: Sendable, Equatable, Identifiable {
    public enum Action: Sendable { case undo, redo }

    public let id: Int
    public let text: String
    public let action: Action?
    public let seconds: Double
}

/// A file or a project being dragged.
public struct FileMapDrag: Sendable, Equatable {
    public enum Subject: Sendable, Equatable { case file(String), project(String) }

    public let subject: Subject
    /// The pointer, in the map's window.
    public fileprivate(set) var point: CGPoint
    /// Where the file would go, nil over nothing or over its own place.
    public fileprivate(set) var target: FileMapSpot?
    public fileprivate(set) var isOverOwnPlace = false
    /// Where the project is drawn, and where it would land.
    public fileprivate(set) var cell: FileMapCell?
    public fileprivate(set) var landing: FileMapBoard.Landing?
    /// From the project's top left to the pointer, in world units.
    fileprivate var grip: CGPoint = .zero
}

/// What is under a point of the map.
public struct FileMapHit: Sendable, Equatable {
    public enum Part: Sendable, Equatable { case hub, bay(Int, file: String?), plate }
    public let project: String
    public let part: Part
}

/// What the index hands the map: every file here, and which of them match the current search and kind.
struct MasterFileMapSource {
    var items: [MasterFileItem] = []
    var projects: [MasterFileProject] = []
    var pins: [MasterFilePin] = []
    var roots: [String] = []
    var filter = MasterFileFilter()
    var matches: Set<String> = []
}

/// The File Map: the index laid out as projects on a canvas, with the user's own arrangement on top (JND-188).
/// `MasterFileIndexStore` owns one and hands it every new answer.
///
/// Everything read from the server lives in memory only. `scrub()` drops it the moment private access ends;
/// what stays on the device (`FileMapSaved`) holds digests instead of paths.
@MainActor
@Observable
public final class FileMapStore {
    /// What the camera does after a change to the map.
    enum CameraMove { case follow, still, home }

    // MARK: State the views read

    public private(set) var scene = FileMapScene.empty
    public private(set) var board = FileMapBoard.empty
    public private(set) var edits: FileMapEdits
    /// Paths that match the search and filter, nil without one.
    public private(set) var hits: Set<String>?
    public private(set) var camera = FileMapCamera()
    public private(set) var drag: FileMapDrag?
    public private(set) var toast: FileMapToast?
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    public private(set) var filter: FileMapFilter = .all
    public private(set) var searchWords: [String] = []
    public private(set) var isIndexOpen = false
    /// Position of the last search result that was visited, nil before the first.
    public private(set) var hitStep: Int?
    public private(set) var viewport: CGSize = .zero
    /// The camera at rest in the overview. Clearly closer than this means one project is in focus.
    public private(set) var homeZoom = 1.0

    public private(set) var selectedPath: String?
    public private(set) var selectedProject: String?
    public var isEditing = false {
        didSet { if isEditing, !oldValue { showToast(FileMapCopy.editToast.text) } }
    }
    public var grouping: FileMapGrouping = .project
    public var usesAutoNames = true {
        didSet { if usesAutoNames != oldValue { findHits() } }
    }
    public var dialog: FileMapDialog?
    @ObservationIgnored public var reducesMotion = false

    // MARK: Private state

    private struct Step {
        let edits: FileMapEdits
        let move: CameraMove
        let tag: String?
        var at: ContinuousClock.Instant
    }

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var saved: FileMapSaved
    @ObservationIgnored private var catalog = FileMapCatalog()
    @ObservationIgnored private var source: MasterFileMapSource?
    @ObservationIgnored private var undos: [Step] = []
    @ObservationIgnored private var redos: [Step] = []
    @ObservationIgnored private var toastCount = 0
    @ObservationIgnored private var flight: Task<Void, Never>?
    @ObservationIgnored private var edgeScroll: Task<Void, Never>?
    @ObservationIgnored private var isPlaced = false
    /// Where the map was left at each window size, so closing a file preview brings the view back.
    @ObservationIgnored private var cameras: [FileMapGeometry.Kind: FileMapCamera] = [:]

    private var keys: FileMapKeys { FileMapKeys(salt: saved.salt) }

    init(defaults: UserDefaults? = nil, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
        let (saved, isDamaged) = FileMapSaved.load(from: defaults)
        self.saved = saved
        edits = saved.edits
        if isDamaged { showToast(FileMapCopy.badStorage.text, seconds: 8) }
    }

    public var nowMs: Double { now().timeIntervalSince1970 * 1000 }
    /// Moved files the loaded part of the index does not hold.
    var missingFileCount: Int { scene.missingFileCount }

    // MARK: - The index

    /// Takes a new answer, or a new search over the files already here.
    func apply(_ source: MasterFileMapSource) {
        let isSameIndex = self.source.map { $0.items == source.items && $0.projects == source.projects && $0.roots == source.roots } ?? false
        self.source = source
        searchWords = source.filter.search.split(whereSeparator: \.isWhitespace).map(String.init)
        if !isSameIndex {
            catalog = FileMapCatalog(items: source.items, projects: source.projects, roots: source.roots, keys: keys)
            let known = Set(saved.known), new = catalog.projects.map(\.id).filter { !known.contains($0) }
            if !new.isEmpty {
                saved.known += new
                saved.save(to: defaults)
            }
            rebuild(.follow)
        } else {
            findHits()
        }
    }

    /// Forgets everything that came from the server and every trace of what was done with it. The saved
    /// arrangement is read again with the next answer.
    func scrub() {
        flight?.cancel()
        edgeScroll?.cancel()
        flight = nil
        edgeScroll = nil
        source = nil
        catalog = FileMapCatalog()
        undos = []
        redos = []
        canUndo = false
        canRedo = false
        drag = nil
        dialog = nil
        toast = nil
        hits = nil
        hitStep = nil
        searchWords = []
        filter = .all
        selectedPath = nil
        selectedProject = nil
        isEditing = false
        isIndexOpen = false
        isPlaced = false
        cameras = [:]
        saved = FileMapSaved.load(from: defaults).saved
        edits = saved.edits
        scene = .empty
        board = .empty
    }

    /// Also deletes what is saved on this device. For unpairing.
    func erase() {
        FileMapSaved.erase(from: defaults)
        scrub()
    }

    // MARK: - Rebuilding

    private func rebuild(_ move: CameraMove) {
        let anchor = move == .follow ? focusedNode : nil, origin = anchor.map { board.frame(of: $0).origin }
        scene = FileMapScene(catalog: catalog, edits: edits, known: saved.known)
        if let path = selectedPath, scene.file(path) == nil { selectedPath = nil }
        if let id = selectedProject, scene.project(id) == nil { selectedProject = nil }
        if let dialog, !isAboutSomethingHere(dialog) { self.dialog = nil }
        findHits()
        arrange()
        guard isPlaced else { return placeCamera() }
        if move == .home { return showHome() }
        if let anchor, let origin {
            // The project in view stays where it is while others move around it.
            guard let node = board.node(anchor.id) else { return showHome() }
            let moved = board.frame(of: node).origin
            stopFlight()
            camera.x += moved.x - origin.x
            camera.y += moved.y - origin.y
        }
        if flight == nil, !board.nodes.isEmpty { camera = optics.held(camera) }
    }

    /// The file or project of an open window can leave with a new answer.
    private func isAboutSomethingHere(_ dialog: FileMapDialog) -> Bool {
        switch dialog {
        case .newProject, .reset: true
        case .editProject(let id, _), .deleteProject(let id): scene.project(id) != nil
        case .move(let path): scene.file(path) != nil
        case .addFiles(let spot): scene.category(spot) != nil
        }
    }

    private func arrange() {
        board = FileMapBoard(
            items: scene.projects.map { .init(id: $0.id, categoryCount: $0.categories.count) },
            placement: edits.placement,
            geometry: .forWidth(viewport.width)
        )
        homeZoom = board.nodes.isEmpty ? 1 : optics.home(ignoringIndex: true).zoom
    }

    private func findHits() {
        hitStep = nil
        guard let source, filter != .all || !source.filter.isEmpty else {
            hits = nil
            return
        }
        let words = searchWords.map { (raw: MasterFileIndexFormatter.fold($0), loose: Self.loosened($0)) }
        let now = nowMs, kind = source.filter.kind.kind ?? filter.kind.kind
        hits = Set(scene.projects.flatMap { project in
            zip(project.categories, project.bays).flatMap { category, files in
                files.filter { file in
                    if let kind, file.item.kind != kind { return false }
                    if let only = source.filter.project, file.item.project != only { return false }
                    switch filter {
                    case .recent where !file.isRecent(nowMs: now): return false
                    case .pinned where !file.item.isFilePinned: return false
                    case .autoNamed where !file.location.isIndex: return false
                    default: break
                    }
                    if words.isEmpty || source.matches.contains(file.id) { return true }
                    // The server knows nothing of names given here.
                    let text = "\(file.name(auto: usesAutoNames)) \(project.name) \(category.name) \(file.location.path)"
                    let raw = MasterFileIndexFormatter.fold(text), loose = Self.loosened(text)
                    return words.allSatisfy { raw.contains($0.raw) || (!$0.loose.isEmpty && loose.contains($0.loose)) }
                }.map(\.id)
            }
        })
    }

    /// Without the signs that stand for spaces in file names.
    private static func loosened(_ text: String) -> String {
        MasterFileIndexFormatter.fold(text)
            .split { $0.isWhitespace || "-_/.,&".contains($0) }
            .joined(separator: " ")
    }

    func setFilter(_ filter: FileMapFilter) {
        self.filter = filter
        findHits()
    }

    // MARK: - What a category shows

    /// The files of a category, matches first while there is a search.
    public func files(_ project: FileMapProject, bay: Int) -> [FileMapFile] {
        guard let hits else { return project.bays[bay] }
        return project.bays[bay].filter { hits.contains($0.id) } + project.bays[bay].filter { !hits.contains($0.id) }
    }

    /// The first `count` of them. The selected file always has a place on the map.
    public func shownFiles(_ project: FileMapProject, bay: Int, count: Int) -> [FileMapFile] {
        let files = files(project, bay: bay)
        var shown = Array(files.prefix(max(0, count)))
        if let selectedPath, !shown.isEmpty, !shown.contains(where: { $0.id == selectedPath }),
           let selected = files.first(where: { $0.id == selectedPath })
        {
            shown[shown.count - 1] = selected
        }
        return shown
    }

    /// Pinned files for the top of the Index, the newest pin first.
    public var pinnedFiles: [FileMapFile] {
        let order = Dictionary(
            (source?.pins ?? []).filter { $0.targetType == .file }.map { ($0.target, $0.createdAt) },
            uniquingKeysWith: { first, _ in first }
        )
        return scene.files
            .filter { $0.item.isFilePinned && hits?.contains($0.id) != false }
            .sorted { a, b in
                let (pinA, pinB) = (order[a.id] ?? "", order[b.id] ?? "")
                return pinA != pinB ? pinA > pinB : a.item.mtimeMs > b.item.mtimeMs
            }
    }

    /// The Index below the pinned files. A pinned file is listed there too, in its own place.
    public var indexGroups: [FileMapIndexGroup] {
        func matching(_ files: [FileMapFile]) -> [FileMapFile] {
            files.filter { hits?.contains($0.id) != false }.sorted { $0.item.mtimeMs > $1.item.mtimeMs }
        }
        switch grouping {
        case .project:
            return board.nodes.compactMap { node in
                guard let project = scene.project(node.id) else { return nil }
                let lists = zip(project.categories, project.bays).compactMap { category, files in
                    let files = matching(files)
                    return files.isEmpty ? nil : (id: category.id, title: category.name as String?, files: files)
                }
                return lists.isEmpty && hits != nil ? nil : FileMapIndexGroup(id: project.id, title: project.name, lists: lists)
            }
        case .category:
            var groups: [(id: String, title: String, files: [FileMapFile])] = []
            var places: [String: Int] = [:]
            for shared in [true, false] {
                for project in scene.projects {
                    for (category, files) in zip(project.categories, project.bays) where category.isOwn != shared {
                        if let place = places[category.id] {
                            groups[place].files += files
                        } else {
                            places[category.id] = groups.count
                            let title = category.isOwn ? "\(project.name), \(category.name)" : category.name
                            groups.append((category.id, title, files))
                        }
                    }
                }
            }
            return groups.compactMap { group in
                let files = matching(group.files)
                return files.isEmpty ? nil : FileMapIndexGroup(id: group.id, title: group.title, lists: [("all", nil, files)])
            }
        case .recent:
            let now = nowMs
            let byAge = Dictionary(grouping: matching(scene.files)) { file -> MasterFileSection.Kind in
                switch MasterFileBucket.recency(mtimeMs: file.item.mtimeMs, nowMs: now) {
                case .last7Days: return .last7Days
                case .last30Days: return .last30Days
                case .last6Months: return .last6Months
                case .pinned, .older, .unknown: return .older
                }
            }
            return MasterFileSection.Kind.allCases.compactMap { kind in
                byAge[kind].map { FileMapIndexGroup(id: kind.rawValue, title: kind.rawValue, lists: [("all", nil, $0)]) }
            }
        }
    }

    // MARK: - Selecting

    public func select(file path: String?) {
        selectedPath = path
        if path != nil { selectedProject = nil }
    }

    public func select(project id: String?) {
        selectedProject = id
        if id != nil { selectedPath = nil }
    }

    /// From the Index or a search: shows the file on the map and marks it.
    public func jump(to path: String) {
        guard let file = scene.file(path) else { return }
        select(file: path)
        if !optics.isWide { setIndexOpen(false) }
        frame(project: file.spot.project)
    }

    public func nextHit() {
        guard let hits else { return }
        let found = scene.projects.flatMap { project in
            project.categories.indices.flatMap { files(project, bay: $0) }
        }.filter { hits.contains($0.id) }
        guard !found.isEmpty else { return }
        let step = ((hitStep ?? -1) + 1) % found.count
        jump(to: found[step].id)
        hitStep = step
    }

    public func setIndexOpen(_ isOpen: Bool) {
        guard isOpen != isIndexOpen else { return }
        let node = optics.isWide ? focusedNode : nil
        isIndexOpen = isOpen
        // A project in view slides beside the Index. The overview holds still.
        if let node { frame(project: node.id) }
    }

    // MARK: - Messages

    public func showToast(_ text: String, action: FileMapToast.Action? = nil, seconds: Double? = nil) {
        toastCount += 1
        toast = FileMapToast(id: toastCount, text: text, action: action, seconds: seconds ?? (action == nil ? 1.8 : 8))
    }

    public func hideToast(_ id: Int) { if toast?.id == id { toast = nil } }

    // MARK: - Changing the map

    /// Every change is saved, can be undone, and never touches a file. Small steps with one tag, close
    /// together, undo as one.
    private func change(_ message: String, move: CameraMove = .follow, tag: String? = nil, _ body: (inout FileMapEdits) -> Void) {
        var next = edits
        body(&next)
        guard next != edits else { return }
        let time = ContinuousClock.now
        if let tag, let last = undos.last, last.tag == tag, time - last.at < .seconds(1.5) {
            undos[undos.count - 1].at = time
        } else {
            undos.append(Step(edits: edits, move: move, tag: tag, at: time))
            if undos.count > 50 { undos.removeFirst() }
        }
        redos = []
        commit(next, move)
        showToast(message, action: .undo)
    }

    private func commit(_ next: FileMapEdits, _ move: CameraMove) {
        cancelDrag()
        edits = next
        saved.edits = next
        saved.save(to: defaults)
        canUndo = !undos.isEmpty
        canRedo = !redos.isEmpty
        rebuild(move)
    }

    public func undo() {
        guard let step = undos.popLast() else { return }
        redos.append(Step(edits: edits, move: step.move, tag: nil, at: .now))
        commit(step.edits, step.move)
        showToast(FileMapCopy.undoneToast.text, action: .redo)
    }

    public func redo() {
        guard let step = redos.popLast() else { return }
        undos.append(Step(edits: edits, move: step.move, tag: nil, at: .now))
        commit(step.edits, step.move)
        showToast(FileMapCopy.redoneToast.text, action: .undo)
    }

    public func setFormat(_ format: FileMapFormatKind) {
        guard format != .own else { return }
        guard format != edits.placement.format else { return showHome() }
        let name: FileMapCopy = format == .grid ? .fmtGrid : (format == .row ? .fmtRow : .fmtCol)
        change(FileMapCopy.formatToast.text(["format": name.text]), move: .home) {
            $0.placement.format = format
            $0.placement.positions = [:]
        }
    }

    public func setSnap(_ snap: Bool) {
        change((snap ? FileMapCopy.snapOnToast : .snapOffToast).text, move: .still) { $0.placement.snap = snap }
    }

    public var isInOriginalOrder: Bool {
        var original = edits
        original.placement.order = []
        return FileMapScene(catalog: catalog, edits: original, known: saved.known).projects.map(\.id) == scene.projects.map(\.id)
    }

    /// Not for an Own layout: there the places count, not the order.
    public func restoreOrder() {
        guard edits.placement.format != .own else { return }
        change(FileMapCopy.orderToast.text, move: .still) { $0.placement.order = [] }
    }

    public func reset() {
        change(FileMapCopy.resetToast.text, move: .home) { edits in
            // Ids are never used twice, also across an undone Reset.
            let counter = edits.counter
            edits = FileMapEdits()
            edits.counter = counter
        }
    }

    /// Creates or changes a project. Returns what is wrong, if anything.
    public func save(_ draft: FileMapProjectDraft) -> FileMapProjectDraft.Problem? {
        if let problem = draft.problem(in: scene) { return problem }
        let project = draft.projectID.flatMap(scene.project)
        // The project left while its window was open. Its draft must not become a new one.
        if draft.projectID != nil, project == nil { return nil }
        let next = draft.applied(to: edits, project: project)
        let message = project == nil
            ? FileMapCopy.createdToast.text(["name": FileMapEdits.tidy(draft.name)])
            : FileMapCopy.savedToast.text
        change(message) { $0 = next }
        if let project {
            if (scene.project(project.id)?.categories.count ?? 0) > project.categories.count { frame(project: project.id) }
        } else if let made = next.made.last {
            select(project: made.id)
            frame(project: made.id)
        }
        return nil
    }

    public func deleteProject(_ id: String) {
        guard let project = scene.project(id), project.isOwn else { return }
        change(FileMapCopy.deletedToast.text(["name": project.name]), move: .home) { $0.deleteProject(id) }
    }

    public func move(_ path: String, to spot: FileMapSpot) {
        guard let file = scene.file(path), scene.category(spot) != nil, file.spot != spot else { return }
        change((spot == file.home ? FileMapCopy.putBackToast : .movedToast).text(["place": scene.title(of: spot)])) {
            $0.assignments[file.key] = spot == file.home ? nil : spot
        }
        select(file: path)
        reveal(path)
    }

    public func add(_ paths: Set<String>, to spot: FileMapSpot) {
        let files = paths.compactMap(scene.file).filter { $0.spot != spot }
        guard !files.isEmpty, scene.category(spot) != nil else { return }
        let words: KeyValuePairs = ["files": FileMapFormat.files(files.count), "place": scene.title(of: spot)]
        change(FileMapCopy.addedToast.text(words)) { edits in
            for file in files { edits.assignments[file.key] = spot == file.home ? nil : spot }
        }
    }

    private func moveProject(_ id: String, to landing: FileMapBoard.Landing, tag: String? = nil) -> Bool {
        guard let placement = board.move(id, to: landing), let name = scene.project(id)?.name else { return false }
        let message = landing.swap.flatMap(scene.project).map {
            FileMapCopy.swappedToast.text(["a": name, "b": $0.name])
        } ?? FileMapCopy.projectMovedToast.text(["name": name])
        change(message, move: .still, tag: tag) { $0.placement = placement }
        select(project: id)
        return true
    }

    /// Moves a project with the keyboard or a VoiceOver action, and keeps it in view.
    public func nudge(_ id: String, _ direction: FileMapDirection, fine: Bool = false) {
        guard let landing = board.nudge(id, direction, fine: fine),
              moveProject(id, to: landing, tag: fine ? "nudge \(id)" : nil),
              let node = board.node(id)
        else { return }
        let inset = optics.insets(), zoom = camera.zoom, frame = board.frame(of: node).insetBy(dx: -FileMapGeometry.padding, dy: -FileMapGeometry.padding)
        let fits = frame.width * zoom < viewport.width - inset.left - inset.right - 12
            && frame.height * zoom < viewport.height - inset.top - inset.bottom
        let origin = board.frame(of: node).origin
        fly(to: optics.revealing(fits ? frame : board.geometry.hub.offsetBy(dx: origin.x, dy: origin.y), camera))
    }

    // MARK: - Camera

    public var optics: FileMapOptics {
        FileMapOptics(board: board, width: viewport.width, height: viewport.height, isIndexOpen: isIndexOpen, hasResultBar: hits != nil)
    }

    public var metrics: FileMapMetrics { FileMapMetrics(zoom: camera.zoom, geometry: board.geometry) }
    public var focusedNode: FileMapBoard.Node? { board.nodes.isEmpty ? nil : optics.focused(camera, homeZoom: homeZoom) }

    public func setViewport(_ size: CGSize) {
        guard size.width > 0, size.height > 0, size != viewport else { return }
        let old = board.geometry.kind, kind = FileMapGeometry.forWidth(size.width).kind
        guard isPlaced, kind != old else {
            let isAtHome = isPlaced && flight == nil && camera == optics.home()
            viewport = size
            arrange()
            if isAtHome { camera = optics.home() }
            return placeCamera()
        }
        // Another floor plan: show the same project, or what was in view when this size was last used.
        let anchor = focusedNode?.id ?? selectedPath.flatMap(scene.file)?.spot.project
        cancelDrag()
        flight?.cancel()
        flight = nil
        cameras[old] = camera
        viewport = size
        arrange()
        if let last = cameras[kind] {
            camera = optics.held(last)
        } else if let node = anchor.flatMap(board.node) {
            camera = optics.closeUp(node)
        } else {
            camera = optics.home()
        }
    }

    /// The first camera, once there is both a window and a map.
    private func placeCamera() {
        guard !isPlaced, viewport.width > 0, !board.nodes.isEmpty else { return }
        isPlaced = true
        camera = optics.home()
    }

    public func showHome() { fly(to: optics.home()) }
    public func fitAll() { fly(to: optics.whole()) }

    public func frame(project id: String) {
        guard let node = board.node(id) else { return }
        fly(to: optics.closeUp(node))
    }

    /// Slides the map only when the file would sit under a control or off screen.
    public func reveal(_ path: String) {
        guard let file = scene.file(path), let node = board.node(file.spot.project),
              let bay = scene.project(node.id)?.categories.firstIndex(where: { $0.id == file.spot.category })
        else { return }
        guard metrics.detail != .counts else { return frame(project: node.id) }
        let origin = board.frame(of: node).origin, place = board.geometry.bayOrigin(bay)
        fly(to: optics.revealing(CGRect(
            x: origin.x + place.x, y: origin.y + place.y,
            width: board.geometry.bayWidth, height: board.geometry.bayHeight
        ), camera))
    }

    public func pan(by distance: CGSize) {
        stopFlight()
        guard !board.nodes.isEmpty else { return }
        camera.x -= distance.width / camera.zoom
        camera.y -= distance.height / camera.zoom
        camera = optics.held(camera)
    }

    public func zoom(by factor: Double, at point: CGPoint) {
        stopFlight()
        guard !board.nodes.isEmpty, factor > 0, factor.isFinite else { return }
        camera = optics.held(optics.zoomed(camera, by: factor, at: point))
    }

    /// The buttons and keys: a smooth step around the middle of the map.
    public func zoomStep(in isIn: Bool) {
        guard !board.nodes.isEmpty else { return }
        fly(to: optics.zoomed(camera, by: isIn ? 1.4 : 1 / 1.4, at: optics.middle))
    }

    public func stopFlight() {
        flight?.cancel()
        flight = nil
    }

    private func fly(to target: FileMapCamera) {
        stopFlight()
        guard !board.nodes.isEmpty, viewport.width > 0, target != camera else { return }
        guard !reducesMotion else {
            camera = target
            return
        }
        let start = camera, began = ContinuousClock.now
        flight = Task { [weak self] in
            while !Task.isCancelled, let self {
                let part = min(1, (ContinuousClock.now - began) / .milliseconds(420))
                self.camera = start.moved(towards: target, by: 1 - pow(1 - part, 4))
                if part >= 1 {
                    self.flight = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    /// Waits for the camera to arrive. Read by tests.
    func waitForCamera() async { await flight?.value }

    // MARK: - Dragging

    public func hit(at point: CGPoint) -> FileMapHit? {
        let offset = optics.worldOffset(camera), metrics = metrics, frame = FileMapGeometry.padding * camera.zoom
        for node in board.nodes {
            let rect = board.frame(of: node)
            let local = CGPoint(
                x: point.x - offset.x - (rect.minX * camera.zoom).rounded(),
                y: point.y - offset.y - (rect.minY * camera.zoom).rounded()
            )
            let size = CGSize(width: rect.width * camera.zoom, height: rect.height * camera.zoom)
            guard CGRect(origin: .zero, size: size).insetBy(dx: -frame, dy: -frame).contains(local) else { continue }
            if metrics.hubRect(projectHeight: node.height).contains(local) { return FileMapHit(project: node.id, part: .hub) }
            guard let project = scene.project(node.id), !metrics.isTiny,
                  let bay = project.categories.indices.first(where: { metrics.bayRect($0).contains(local) })
            else { return FileMapHit(project: node.id, part: .plate) }
            return FileMapHit(project: node.id, part: .bay(bay, file: file(in: project, bay: bay, at: local, metrics)))
        }
        return nil
    }

    private func file(in project: FileMapProject, bay: Int, at local: CGPoint, _ metrics: FileMapMetrics) -> String? {
        switch metrics.detail {
        case .counts: return nil
        case .newest: return shownFiles(project, bay: bay, count: 1).first?.id
        case .files:
            let origin = metrics.bayRect(bay).origin, point = CGPoint(x: local.x - origin.x, y: local.y - origin.y)
            let shown = shownFiles(project, bay: bay, count: metrics.cardsPerBay)
            return shown.indices.first { metrics.cardRect($0).contains(point) }.map { shown[$0].id }
        }
    }

    /// The dotted handle on a project's title. A finger on it drags at once, without the hold.
    public func isOnHandle(_ point: CGPoint) -> Bool {
        guard metrics.detail != .counts, let hit = hit(at: point), hit.part == .hub, let node = board.node(hit.project) else { return false }
        let left = optics.worldOffset(camera).x + (board.frame(of: node).minX * camera.zoom).rounded()
            + metrics.hubRect(projectHeight: node.height).minX
        return point.x < left + 36
    }

    /// Picks up what is under `point`: a file's card, or a project by its title. False over anything else,
    /// which pans the map.
    @discardableResult
    public func beginDrag(at point: CGPoint) -> Bool {
        guard drag == nil, let hit = hit(at: point) else { return false }
        switch hit.part {
        case .hub:
            guard let node = board.node(hit.project) else { return false }
            let world = optics.world(at: point, camera), origin = board.frame(of: node).origin
            var drag = FileMapDrag(subject: .project(node.id), point: point)
            drag.grip = CGPoint(x: world.x - origin.x, y: world.y - origin.y)
            self.drag = drag
        case .bay(_, let file?):
            drag = FileMapDrag(subject: .file(file), point: point)
        case .bay, .plate:
            return false
        }
        stopFlight()
        aim()
        return true
    }

    public func updateDrag(to point: CGPoint) {
        guard drag != nil else { return }
        drag?.point = point
        aim()
        scrollAtEdge()
    }

    private func aim() {
        guard var drag else { return }
        switch drag.subject {
        case .project(let id):
            guard let node = board.node(id) else { return cancelDrag() }
            let world = optics.world(at: drag.point, camera), geometry = board.geometry
            let cell = FileMapCell((world.x - drag.grip.x) / geometry.cellWidth, (world.y - drag.grip.y) / geometry.cellHeight)
            let snap = edits.placement.snap
            // Held still, or brought back: it keeps its exact place, even one that is off the grid.
            let isStill = snap && camera.zoom * hypot(
                (cell.x - node.cell.x) * geometry.cellWidth, (cell.y - node.cell.y) * geometry.cellHeight
            ) < 5
            let place = isStill ? node.cell : cell.mapped {
                min(FileMapBoard.limit, max(-FileMapBoard.limit, snap ? $0.rounded() : $0))
            }
            if place != drag.cell {
                drag.cell = place
                drag.landing = board.land(id, at: place)
            }
        case .file(let path):
            guard let file = scene.file(path) else { return cancelDrag() }
            let spot = spot(at: drag.point, for: file)
            drag.isOverOwnPlace = spot == file.spot
            drag.target = drag.isOverOwnPlace ? nil : spot
        }
        self.drag = drag
    }

    /// Dropped on a project's title, a file keeps its category where that project has it.
    private func spot(at point: CGPoint, for file: FileMapFile) -> FileMapSpot? {
        guard let hit = hit(at: point), let project = scene.project(hit.project) else { return nil }
        switch hit.part {
        case .bay(let bay, _): return FileMapSpot(project: project.id, category: project.categories[bay].id)
        case .hub:
            let hasCategory = project.categories.contains { $0.id == file.spot.category }
            return FileMapSpot(project: project.id, category: hasCategory ? file.spot.category : file.home.category)
        case .plate: return nil
        }
    }

    public func endDrag() {
        guard let drag else { return }
        cancelDrag()
        switch drag.subject {
        case .file(let path): if let target = drag.target { move(path, to: target) }
        case .project(let id): if let landing = drag.landing, !moveProject(id, to: landing) { select(project: id) }
        }
    }

    public func cancelDrag() {
        edgeScroll?.cancel()
        edgeScroll = nil
        if drag != nil { drag = nil }
    }

    /// Held near an edge, the map moves along.
    private func scrollAtEdge() {
        guard edgeScroll == nil, edgeStep != nil else { return }
        edgeScroll = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            while !Task.isCancelled, let self, let step = self.edgeStep {
                self.camera.x += step.width / self.camera.zoom
                self.camera.y += step.height / self.camera.zoom
                self.camera = self.optics.held(self.camera)
                self.aim()
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { self?.edgeScroll = nil }
        }
    }

    private var edgeStep: CGSize? {
        guard let point = drag?.point else { return nil }
        let inset = optics.insets(), step = 10.0
        let x = point.x < inset.left + 6 ? -step : (point.x > viewport.width - inset.right - 6 ? step : 0)
        let y = point.y < inset.top - 14 ? -step : (point.y > viewport.height - 40 ? step : 0)
        return x == 0 && y == 0 ? nil : CGSize(width: x, height: y)
    }
}
