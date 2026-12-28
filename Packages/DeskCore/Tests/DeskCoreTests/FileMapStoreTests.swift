import CoreGraphics
import Foundation
import Testing
@testable import DeskCore

private let nowMs = 1_798_140_000_000.0
private let root = "/Users/demo/scratch"

private func file(
    _ path: String, project: String = "desk", kind: MasterFileKind = .markdown, ageHours: Double = 100, pin: MasterFilePinTarget? = nil
) -> MasterFileItem {
    MasterFileItem(
        id: path, path: "\(root)/\(project)/\(path)", name: (path as NSString).lastPathComponent, project: project, kind: kind,
        mtimeMs: nowMs - ageHours * 3_600_000, pinned: pin != nil, pinKind: pin, sourceRoot: .scratch
    )
}

@Suite("File Map names and categories (JND-188)")
struct FileMapNamingTests {
    private func location(_ path: String) -> FileMapLocation {
        FileMapLocation(path: "\(root)/desk/\(path)", project: "desk", roots: [root])
    }

    @Test("Names come from the title, the heading, the folder or the file name", arguments: [
        ("decks/investor-story-mobile/index.html", nil, nil, "Investor Story Mobile"),
        ("decks/story/index.html", "Vite App", "Investor Story", "Investor Story"),
        ("decks/story/index.html", "The Story", "Other", "The Story"),
        ("prototypes/gantt/dist/index.html", nil, nil, "Gantt"),
        ("index.html", nil, nil, "desk"),
        ("specs/SPC - File Map.md", nil, nil, "File Map"),
        ("PL - File Map.md", nil, nil, "File Map Plan"),
        ("reports/2026-12-12-vg-ios_audit.html", nil, nil, "VG iOS Audit"),
        ("notes/HANDOVER.md", nil, "Desk Server Lead Handover", "Desk Server Lead Handover"),
        ("2026-12-12-.md", nil, nil, "2026-12-12-.md"),
    ] as [(String, String?, String?, String)])
    func names(path: String, title: String?, heading: String?, expected: String) {
        #expect(FileMapNaming.resolveName(location(path), projectName: "desk", title: title, heading: heading).name == expected)
    }

    @Test("The nearest known folder decides, then the file name, then the title", arguments: [
        ("reports/site/index.html", FileMapCategoryKind.rep),
        ("specs/reports/a.md", .rep),
        ("prototypes/map.html", .html),
        ("prototypes/notes.md", .rep),
        ("prototypes/HANDOVER.md", .hand),
        ("DEC - One Window.md", .dec),
        ("SPC - Closings.md", .spec),
        ("BURNDOWN.md", .track),
        ("respected.md", .rep),
        ("landing.html", .html),
        ("photo.png", .rep),
    ])
    func categories(path: String, expected: FileMapCategoryKind) {
        let location = location(path)
        #expect(FileMapNaming.classify(location, name: FileMapNaming.resolveName(location, projectName: "desk").name) == expected)
    }

    @Test("Paths are read below the scanned folder, so folders above it decide nothing")
    func locations() {
        let above = FileMapLocation(path: "/Users/demo/reports/desk/a/b.md", project: "desk", roots: ["/Users/demo/reports"])
        #expect(above.path == "a/b.md")
        let dated = FileMapLocation(path: "\(root)/desk-2026-12-01/b.md", project: "desk", roots: [root])
        #expect(dated.path == "desk-2026-12-01/b.md")
        #expect(FileMapLocation(path: "/elsewhere/desk/x/b.md", project: "desk", roots: [root]).path == "x/b.md")
        #expect(FileMapLocation(path: "\(root)/b.md", project: "Scratch", roots: [root]).path == "b.md")
    }

    @Test("Ages, counts and filled-in texts")
    func labels() {
        #expect(FileMapFormat.age(mtimeMs: nowMs - 12 * 60_000, nowMs: nowMs) == "12 min ago")
        #expect(FileMapFormat.age(mtimeMs: nowMs - 50 * 3_600_000, nowMs: nowMs) == "2 days ago")
        #expect(FileMapFormat.shortAge(mtimeMs: nowMs - 400 * 3_600_000, nowMs: nowMs) == "2w")
        #expect(FileMapFormat.age(mtimeMs: nowMs + 9000, nowMs: nowMs) == "1 min ago")
        #expect(FileMapFormat.count(2, "match") == "2 matches" && FileMapFormat.files(1) == "1 file")
        #expect(FileMapCopy.swappedToast.text(["a": "{b}", "b": "Desk"]) == "Swapped {b} and Desk")
        for copy in FileMapCopy.allCases { #expect(!copy.text.isEmpty && !copy.text.contains("—")) }
    }
}

@Suite("File Map store (JND-188)")
@MainActor
struct FileMapStoreTests {
    private static let files = [
        file("reports/a.md", ageHours: 1), file("reports/b.md", ageHours: 5), file("specs/c.md"), file("prototypes/map/index.html", kind: .html),
        file("reports/x.md", project: "grove", ageHours: 3), file("SPC - Villas.md", project: "grove"), file("reports/z.md", project: "flora"),
    ]

    private static func source(
        _ items: [MasterFileItem] = files, search: String = "", kind: MasterFileKindFilter = .all, matches: Set<String>? = nil,
        projects: [String] = ["desk", "grove", "flora"]
    ) -> MasterFileMapSource {
        let filter = MasterFileFilter(search: search, kind: kind)
        return MasterFileMapSource(
            items: items,
            projects: projects.map { name in MasterFileProject(name: name, count: items.count { $0.project == name }) },
            pins: items.filter { $0.pinKind == .file }.enumerated().map {
                MasterFilePin(id: "\($0)", targetType: .file, target: $1.path, createdAt: "2026-12-0\($0 + 1)")
            },
            roots: [root], filter: filter,
            matches: matches ?? Set(MasterFileIndexFormatter.filter(items, by: filter, roots: [root]).map(\.path))
        )
    }

    private static func defaults() -> UserDefaults { UserDefaults(suiteName: "FileMap-\(UUID().uuidString)")! }

    private static func store(_ source: MasterFileMapSource = source(), defaults: UserDefaults? = nil, width: Double = 1400) -> FileMapStore {
        let map = FileMapStore(defaults: defaults, now: { Date(timeIntervalSince1970: nowMs / 1000) })
        map.reducesMotion = true
        map.setViewport(CGSize(width: width, height: 800))
        map.apply(source)
        return map
    }

    private static func id(_ name: String, _ map: FileMapStore) throws -> String {
        try #require(map.scene.projects.first { $0.name == name }).id
    }

    private static func path(_ path: String, _ project: String = "desk") -> String { "\(root)/\(project)/\(path)" }

    // MARK: - The scene

    @Test("Every loaded file is on the map once, in its project and category, newest first")
    func scene() throws {
        let map = Self.store()
        #expect(map.scene.projects.map(\.name) == ["desk", "grove", "flora"])
        #expect(map.scene.fileCount == Self.files.count)
        let desk = try #require(map.scene.projects.first)
        #expect(desk.categories.map(\.name) == ["HTML Deliverables", "Specs & Designs", "Trackers & Lists", "Decisions", "Reports", "Handovers"])
        #expect(desk.bays[4].map(\.autoName) == ["A", "B"])
        #expect(desk.bays[0].map(\.autoName) == ["Map"])
        #expect(map.board.nodes.map(\.id) == map.scene.projects.map(\.id))
    }

    @Test("The map keeps its shape when another project becomes the most recent one, also after a restart")
    func stableOrder() {
        let defaults = Self.defaults()
        let map = Self.store(defaults: defaults)
        map.apply(Self.source(projects: ["flora", "new", "grove", "desk"]))
        #expect(map.scene.projects.map(\.name) == ["desk", "grove", "flora"])
        #expect(Self.store(Self.source(projects: ["flora", "grove", "desk"]), defaults: defaults).scene.projects.map(\.name) == ["desk", "grove", "flora"])
    }

    @Test("Files the index has but this device has not loaded are counted at their project")
    func unloadedFiles() {
        var source = Self.source()
        source.projects = [MasterFileProject(name: "desk", count: 40), MasterFileProject(name: "far", count: 9)]
        let map = Self.store(source)
        #expect(map.scene.projects.first?.fileCount == 40)
        #expect(!map.scene.projects.contains { $0.name == "far" })
        #expect(map.scene.projects.contains { $0.name == "grove" }, "listed by its files alone")
    }

    // MARK: - Search

    @Test("Search takes the server's matches and also finds names given on the map")
    func search() throws {
        let map = Self.store()
        #expect(map.hits == nil)
        map.apply(Self.source(search: "villas"))
        #expect(map.hits == [Self.path("SPC - Villas.md", "grove")])
        var draft = FileMapProjectDraft(try #require(map.scene.projects.first { $0.name == "grove" }))
        draft.name = "Vitality Grove"
        #expect(map.save(draft) == nil)
        map.apply(Self.source(search: "vitality report"))
        #expect(map.hits == [Self.path("reports/x.md", "grove")])
        map.apply(Self.source(search: "nothing like this"))
        #expect(map.hits == [])
    }

    @Test("Filters: last 48 hours, pinned, auto-named and kinds")
    func filters() {
        let pinned = file("specs/p.md", pin: .file)
        let items = Self.files + [pinned, file("specs/q.md", project: "flora", pin: .project)]
        let map = Self.store(Self.source(items))
        map.setFilter(.recent)
        #expect(map.hits?.count == 3)
        map.setFilter(.pinned)
        #expect(map.hits == [pinned.path])
        map.setFilter(.autoNamed)
        #expect(map.hits == [Self.path("prototypes/map/index.html")])
        map.setFilter(.html)
        #expect(map.hits == [Self.path("prototypes/map/index.html")])
        map.apply(Self.source(items, kind: .html))
        #expect(map.hits == [Self.path("prototypes/map/index.html")])
        map.setFilter(.all)
        map.apply(Self.source(items))
        #expect(map.hits == nil)
    }

    @Test("A search in one project marks nothing in the others")
    func projectFilter() {
        let map = Self.store()
        map.apply(MasterFileMapSource(
            items: Self.files, roots: [root], filter: MasterFileFilter(project: "grove"),
            matches: [Self.path("reports/x.md", "grove"), Self.path("SPC - Villas.md", "grove")]
        ))
        #expect(map.hits == [Self.path("reports/x.md", "grove"), Self.path("SPC - Villas.md", "grove")])
    }

    @Test("A project the server names twice is on the map once")
    func namedTwice() throws {
        let map = Self.store(Self.source(projects: ["desk", "grove", "flora", "desk"]))
        #expect(map.scene.projects.count == 3 && map.board.nodes.count == 3)
        map.setSnap(false)
        map.nudge(map.board.nodes[2].id, .down)
        #expect(map.edits.placement.format == .own && map.board.nodes.count == 3)
    }

    @Test("When a file or project leaves with a new answer, its window closes and its draft makes no new project")
    func vanished() throws {
        let map = Self.store(), flora = try #require(map.scene.projects.first { $0.name == "flora" })
        let rest = Self.source(Self.files.filter { $0.project != "flora" }, projects: ["desk", "grove"])
        var draft = FileMapProjectDraft(flora)
        draft.name = "Flora Farms"
        map.dialog = .editProject(flora.id, category: nil)
        map.apply(rest)
        #expect(map.dialog == nil)
        #expect(map.save(draft) == nil)
        #expect(map.scene.projects.map(\.name).sorted() == ["desk", "grove"] && !map.canUndo)

        map.apply(Self.source())
        map.dialog = .move(Self.path("reports/z.md", "flora"))
        map.apply(rest)
        #expect(map.dialog == nil)
        map.dialog = .newProject
        map.apply(Self.source())
        #expect(map.dialog == .newProject)
    }

    @Test("Next result goes round the matches and shows each on the map")
    func nextHit() async throws {
        let map = Self.store()
        map.apply(Self.source(search: "reports"))
        var seen: [String?] = []
        for _ in 0..<5 {
            map.nextHit()
            await map.waitForCamera()
            seen.append(map.selectedPath)
            let project = try #require(map.selectedPath.flatMap(map.scene.file)).spot.project
            #expect(map.focusedNode?.id == project)
        }
        #expect(Set(seen.prefix(4)).count == 4 && seen[4] == seen[0])
    }

    @Test("The Index lists pinned files first and every file under its project, category or age")
    func indexGroups() {
        let items = Self.files + [file("specs/old-pin.md", ageHours: 1, pin: .file), file("specs/new-pin.md", ageHours: 900, pin: .file)]
        let map = Self.store(Self.source(items))
        #expect(map.pinnedFiles.map(\.location.base) == ["new-pin.md", "old-pin.md"])
        for grouping in FileMapGrouping.allCases {
            map.grouping = grouping
            #expect(map.indexGroups.reduce(0) { $0 + $1.count } == items.count, "\(grouping)")
        }
        #expect(map.indexGroups.map(\.title) == ["Last 7 Days", "Last 6 Months"])
        map.grouping = .project
        #expect(map.indexGroups.first?.lists.map(\.title) == ["HTML Deliverables", "Specs & Designs", "Reports"])
        map.apply(Self.source(items, search: "villas"))
        #expect(map.pinnedFiles.isEmpty)
        #expect(map.indexGroups.map(\.title) == ["grove"])
    }

    // MARK: - Edits

    @Test("A moved file goes to its new category, can be put back, and stays moved after a restart")
    func moveFile() throws {
        let defaults = Self.defaults()
        let map = Self.store(defaults: defaults)
        let path = Self.path("reports/a.md"), flora = try Self.id("flora", map)
        let spot = FileMapSpot(project: flora, category: "dec")
        map.move(path, to: spot)
        #expect(map.scene.file(path)?.spot == spot)
        #expect(map.toast?.text == "Moved to flora, Decisions" && map.toast?.action == .undo)
        #expect(map.selectedPath == path)
        #expect(Self.store(defaults: defaults).scene.file(path)?.spot == spot)

        let home = try #require(map.scene.file(path)).home
        map.move(path, to: home)
        #expect(map.toast?.text == "Put back in desk, Reports")
        #expect(map.edits.assignments.isEmpty)
        map.undo()
        #expect(map.scene.file(path)?.spot == spot)
        map.undo()
        #expect(map.scene.file(path)?.isMoved == false && !map.canUndo && map.canRedo)
        map.redo()
        #expect(map.scene.file(path)?.spot == spot)
        #expect(map.toast?.text == "Redone" && map.toast?.action == .undo)
    }

    @Test("Create, rename and delete a project with its own category; its files go back")
    func projects() throws {
        let map = Self.store()
        var draft = FileMapProjectDraft()
        #expect(map.save(draft)?.message == "Enter a name.")
        draft.name = " DESK "
        #expect(map.save(draft)?.message == "Another project already has this name.")
        draft.name = "  Reading   list "
        #expect(map.save(draft) == nil)
        let made = try #require(map.scene.projects.last)
        #expect(made.name == "Reading list" && made.isOwn && map.selectedProject == made.id)

        var edit = FileMapProjectDraft(made)
        let row = edit.addCategory()
        edit.rows[edit.rows.count - 1].name = "reports"
        #expect(map.save(edit) == .init(field: .category(row), message: "Another category in this project already has this name."))
        edit.rows[edit.rows.count - 1].name = "To read"
        edit.addCategory()
        #expect(map.save(edit) == nil)
        let changed = try #require(map.scene.project(made.id))
        #expect(changed.categories.map(\.name).suffix(1) == ["To read"] && changed.categories.count == 7)

        let spot = FileMapSpot(project: made.id, category: changed.categories[6].id)
        map.add([Self.path("reports/a.md"), Self.path("specs/c.md")], to: spot)
        #expect(map.toast?.text == "Added 2 files to Reading list, To read")
        #expect(map.scene.project(made.id)?.fileCount == 2)

        // A shared name must be free in every project.
        var desk = FileMapProjectDraft(try #require(map.scene.projects.first))
        desk.rows[4].name = "To Read"
        #expect(map.save(desk)?.message == "A category you made in Reading list already has this name.")

        var without = FileMapProjectDraft(try #require(map.scene.project(made.id)))
        without.removeCategory(6)
        without.removeCategory(0)
        #expect(without.rows.count == 6, "only the user's own categories can go")
        #expect(without.filesWithoutCategory(in: map.scene) == 2)

        map.deleteProject(made.id)
        #expect(map.scene.project(made.id) == nil)
        #expect(map.scene.file(Self.path("specs/c.md"))?.isMoved == false)
        map.undo()
        #expect(map.scene.project(made.id)?.fileCount == 2)
        map.deleteProject(try Self.id("desk", map))
        #expect(map.scene.projects.contains { $0.name == "desk" }, "an indexed project cannot be deleted")
    }

    @Test("Renaming a shared category shows everywhere; giving the first name back leaves nothing saved")
    func renames() throws {
        let map = Self.store()
        var draft = FileMapProjectDraft(map.scene.projects[0])
        draft.name = "Desk"
        draft.rows[0].name = "Pages"
        #expect(map.save(draft) == nil)
        #expect(map.scene.projects.allSatisfy { $0.categories[0].name == "Pages" && $0.categories[0].label == "Pages" })
        draft = FileMapProjectDraft(map.scene.projects[0])
        draft.name = "desk"
        draft.rows[0].name = "HTML Deliverables"
        #expect(map.save(draft) == nil)
        #expect(map.edits.names.isEmpty)
    }

    @Test("Layouts, Grid snapping, order and Reset each undo in one step")
    func layoutChanges() throws {
        let map = Self.store(), blank = map.edits
        map.setFormat(.row)
        #expect(map.toast?.text == "Tidied into Horizontal layout")
        #expect(map.board.nodes.map(\.spot) == ["A1", "B1", "C1"])
        map.setSnap(false)
        map.nudge(map.board.nodes[0].id, .right)
        #expect(map.toast?.text == "Swapped desk and grove")
        #expect(map.edits.placement.format == .row && !map.isInOriginalOrder)
        map.restoreOrder()
        #expect(map.isInOriginalOrder)
        let arranged = map.edits
        map.nudge(map.board.nodes[0].id, .down)
        #expect(map.edits.placement.format == .own)
        let own = map.edits
        map.restoreOrder()
        #expect(map.edits == own)
        map.undo()
        map.reset()
        #expect(map.edits == blank)
        map.undo()
        #expect(map.edits == arranged)
        while map.canUndo { map.undo() }
        #expect(map.edits == blank)
        while map.canRedo { map.redo() }
        #expect(map.edits == blank && map.toast?.text == "Redone", "Reset was the last step")
    }

    @Test("Small steps close together undo as one")
    func fineSteps() throws {
        let map = Self.store(), id = map.board.nodes[2].id, start = map.board.nodes[2].cell
        for _ in 0..<4 { map.nudge(id, .right, fine: true) }
        #expect(map.board.node(id)?.cell == FileMapCell(start.x + 4, start.y))
        #expect(map.selectedProject == id)
        map.undo()
        #expect(map.board.node(id)?.cell == start && !map.canUndo)
    }

    // MARK: - Dragging

    private static func center(_ id: String, bay: Int? = nil, _ map: FileMapStore) throws -> CGPoint {
        let node = try #require(map.board.node(id)), rect = map.board.frame(of: node), offset = map.optics.worldOffset(map.camera)
        let part = bay.map(map.metrics.bayRect) ?? map.metrics.hubRect(projectHeight: node.height)
        return CGPoint(x: offset.x + rect.minX * map.camera.zoom + part.midX, y: offset.y + rect.minY * map.camera.zoom + part.midY)
    }

    @Test("Dragging a file's card moves it to the category under the pointer", arguments: [1400.0, 600])
    func dragFile(width: Double) throws {
        let map = Self.store(width: width)
        // The overview of a narrow window shows counts only; there is a card to pick up once zoomed in.
        while map.metrics.detail == .counts { map.zoom(by: 1.2, at: map.optics.middle) }
        let desk = try Self.id("desk", map), grove = try Self.id("grove", map)
        let from = try Self.center(desk, bay: 4, map)
        #expect(map.beginDrag(at: from))
        #expect(map.drag?.subject == .file(Self.path("reports/a.md")) && map.drag?.isOverOwnPlace == true)
        map.updateDrag(to: try Self.center(grove, bay: 3, map))
        #expect(map.drag?.target == FileMapSpot(project: grove, category: "dec"))
        // On a title the file keeps its category.
        map.updateDrag(to: try Self.center(grove, map))
        #expect(map.drag?.target == FileMapSpot(project: grove, category: "rep"))
        map.endDrag()
        #expect(map.scene.file(Self.path("reports/a.md"))?.spot == FileMapSpot(project: grove, category: "rep"))
        #expect(map.drag == nil)
    }

    @Test("Dragging a title moves the project; Esc leaves it where it was; empty space picks up nothing")
    func dragProject() throws {
        let map = Self.store(), id = map.board.nodes[0].id, before = map.edits
        let from = try Self.center(id, map)
        #expect(map.beginDrag(at: from))
        map.updateDrag(to: CGPoint(x: from.x + 40, y: from.y + 500))
        #expect(map.drag?.landing != nil && map.drag?.cell != map.board.nodes[0].cell)
        map.cancelDrag()
        #expect(map.edits == before)

        #expect(map.beginDrag(at: from))
        map.updateDrag(to: CGPoint(x: from.x + 2, y: from.y + 1))
        map.endDrag()
        #expect(map.edits == before && map.selectedProject == id, "held still")

        #expect(map.beginDrag(at: from))
        map.updateDrag(to: try Self.center(map.board.nodes[1].id, map))
        #expect(map.drag?.landing?.swap == map.board.nodes[1].id)
        map.endDrag()
        #expect(map.board.nodes[1].id == id)
        #expect(!map.beginDrag(at: CGPoint(x: 1399, y: 799)))
    }

    @Test("Opening a file beside the map changes the floor plan and closing it brings the view back")
    func splitView() throws {
        let map = Self.store()
        map.frame(project: map.board.nodes[1].id)
        let camera = map.camera, id = map.board.nodes[1].id
        map.setViewport(CGSize(width: 620, height: 800))
        #expect(map.board.geometry.kind == .slim && map.focusedNode?.id == id)
        map.setViewport(CGSize(width: 1400, height: 800))
        #expect(map.camera == camera && map.focusedNode?.id == id)
    }

    // MARK: - Saving and privacy

    @Test("What is saved names no file and no indexed project")
    func savedDataHoldsNoPaths() throws {
        let defaults = Self.defaults(), map = Self.store(defaults: defaults)
        let grove = try Self.id("grove", map)
        map.move(Self.path("reports/a.md"), to: FileMapSpot(project: grove, category: "dec"))
        map.nudge(grove, .down)
        let everything = String(decoding: try #require(defaults.data(forKey: FileMapSaved.defaultsKey)), as: UTF8.self)
        for secret in ["demo", "scratch", "reports", "a.md", "desk", "grove", "flora"] {
            #expect(!everything.localizedCaseInsensitiveContains(secret), "\(secret)")
        }
        #expect(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("desk.fileMap") } == [FileMapSaved.defaultsKey])
        // Another device makes other digests of the same path.
        #expect(FileMapKeys(salt: "a").file("/x") != FileMapKeys(salt: "b").file("/x"))
    }

    @Test("A lock drops every file, name, search, selection and undo step at once; the arrangement returns with the files")
    func scrub() throws {
        let defaults = Self.defaults(), map = Self.store(defaults: defaults)
        let path = Self.path("reports/a.md"), spot = FileMapSpot(project: try Self.id("grove", map), category: "dec")
        map.move(path, to: spot)
        map.undo()
        map.redo()
        map.setIndexOpen(true)
        map.isEditing = true
        map.dialog = .move(path)
        map.apply(Self.source(search: "a"))
        #expect(map.beginDrag(at: try Self.center(spot.project, map)))

        map.scrub()
        #expect(map.scene == .empty && map.board.nodes.isEmpty && map.hits == nil && map.searchWords.isEmpty)
        #expect(map.selectedPath == nil && map.selectedProject == nil && map.dialog == nil && map.toast == nil && map.drag == nil)
        #expect(!map.canUndo && !map.canRedo && !map.isIndexOpen && !map.isEditing)
        #expect(map.pinnedFiles.isEmpty && map.indexGroups.isEmpty)
        map.undo()
        #expect(map.scene == .empty)

        map.apply(Self.source())
        #expect(map.scene.file(path)?.spot == spot)
        map.erase()
        #expect(defaults.data(forKey: FileMapSaved.defaultsKey) == nil)
        map.apply(Self.source())
        #expect(map.scene.file(path)?.isMoved == false)
    }

    @Test("Damaged pieces of saved edits are dropped, the rest is kept")
    func damagedPieces() throws {
        let keys = FileMapKeys(salt: "s"), desk = keys.project("desk"), moved = keys.file(Self.path("reports/a.md"))
        let json = """
        {"version":1,"salt":"s","known":["\(desk)"],"edits":{
          "counter":"many",
          "made":[{"id":"x4","name":" Mine "},{"id":"x4","name":"Twice"},{"id":"y1","name":"Bad"},{"id":"x5","name":" "},7],
          "categories":{"\(desk)":[{"id":"c9","name":"Extra"},{"id":3}],"nowhere":[{"id":"c1","name":"Lost"}]},
          "names":{"rep":"Findings","\(desk)":"","other":"x"},
          "assignments":{"\(moved)":{"project":"x4","category":"dec"},"\(keys.file("/b"))":{"project":"x4","category":"c9"},"/private/path":{"project":"x4","category":"dec"}},
          "placement":{"format":"own","snap":"yes","order":["x4","x4",5,"ghost"],"positions":{"x4":{"x":3,"y":4},"\(desk)":{"x":1e9,"y":0},"z":{"x":0,"y":0}}}}}
        """
        let defaults = Self.defaults()
        defaults.set(Data(json.utf8), forKey: FileMapSaved.defaultsKey)
        let map = Self.store(defaults: defaults), edits = map.edits
        #expect(map.toast == nil)
        #expect(edits.made == [.init(id: "x4", name: "Mine")])
        #expect(edits.categories == [desk: [.init(id: "c9", name: "Extra")]])
        #expect(edits.names == ["rep": "Findings"])
        #expect(edits.assignments == [moved: FileMapSpot(project: "x4", category: "dec")])
        #expect(edits.counter == 9)
        #expect(edits.placement == FileMapPlacement(format: .own, snap: true, order: ["x4"], positions: ["x4": FileMapCell(3, 4)]))
        #expect(map.scene.file(Self.path("reports/a.md"))?.spot.project == "x4")
    }

    @Test("Unreadable edits start a fresh map, say so, and are set aside", arguments: ["not json", #"{"version":2,"salt":"s","edits":{}}"#])
    func unreadable(text: String) {
        let defaults = Self.defaults()
        defaults.set(Data(text.utf8), forKey: FileMapSaved.defaultsKey)
        let map = FileMapStore(defaults: defaults)
        #expect(map.edits == FileMapEdits())
        #expect(map.toast?.text == "Your saved edits could not be read, so this is the original map.")
        #expect(defaults.data(forKey: FileMapSaved.damagedKey) == Data(text.utf8))
        map.erase()
        #expect(defaults.data(forKey: FileMapSaved.damagedKey) == nil)
    }
}

@Suite("File Map with the live index (JND-188)")
@MainActor
struct FileMapIndexTests {
    private nonisolated static func answer(_ names: [String], total: Int) -> Data {
        let rows = names.map { #"{"path":"/Users/demo/scratch/desk/\#($0)","project":"desk","kind":"html","mtimeMs":1798139000000}"# }
        return Data("""
        {"ok":true,"generatedAt":1798140000000,"totalCount":\(total),"projects":[{"name":"desk","count":\(total)}],
         "pins":[],"items":[\(rows.joined(separator: ","))],"rootsScanned":["/Users/demo/scratch"]}
        """.utf8)
    }

    private func makeStore(
        defaults: UserDefaults? = nil, handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)
    ) async throws -> (store: MasterFileIndexStore, transport: MockHTTPTransport) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "http://127.0.0.1:8765")!, bearerToken: DeskProtocolConstants.localLoopbackToken,
            localUnlockSecret: nil, device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = handler
        let store = MasterFileIndexStore(
            api: DeskAPIClient(auth: auth, transport: transport), searchDebounce: .milliseconds(1), defaults: defaults
        )
        store.map.setViewport(CGSize(width: 1400, height: 800))
        return (store, transport)
    }

    private nonisolated static func limit(_ request: URLRequest) -> String? {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "limit" }?.value
    }

    @Test("The map holds the loaded files, marks matches at once, and gains files only the server found")
    func liveSearch() async throws {
        let (store, _) = try await makeStore { request in
            request.url?.query?.contains("q=plan") == true
                ? (Self.answer(["plan.html", "old-plan.html"], total: 2), 200)
                : (Self.answer(["plan.html", "other.html"], total: 2), 200)
        }
        await store.load().value
        #expect(store.map.scene.fileCount == 2 && store.map.hits == nil)
        store.searchText = "plan"
        #expect(store.map.scene.fileCount == 2 && store.map.hits?.count == 1)
        await store.waitForFetch()
        #expect(store.map.scene.fileCount == 3 && store.map.hits?.count == 2)
        // The kind is one choice, wherever it is made.
        store.selectMapFilter(.recent)
        store.selectKind(.pdf)
        #expect(store.map.filter == .pdf)
        store.selectKind(.all)
        #expect(store.map.filter == .all)
        store.selectMapFilter(.pinned)
        #expect(store.map.filter == .pinned && store.kindFilter == .all)
        store.clearFilters()
        await store.waitForFetch()
        #expect(store.map.hits == nil)
        store.selectMapFilter(.recent)
        #expect(store.kindFilter == .all && store.map.filter == .recent)
        store.selectMapFilter(.html)
        #expect(store.kindFilter == .html)
    }

    @Test("A moved file that fell off the first page is fetched, once")
    func movedFileIsFetched() async throws {
        let defaults = UserDefaults(suiteName: "FileMapIndex-\(UUID().uuidString)")!
        let (first, _) = try await makeStore(defaults: defaults) { _ in (Self.answer(["old.html", "new.html"], total: 2), 200) }
        await first.load().value
        let path = "/Users/demo/scratch/desk/old.html"
        let spot = FileMapSpot(project: try #require(first.map.scene.projects.first).id, category: "dec")
        first.map.move(path, to: spot)

        let (store, transport) = try await makeStore(defaults: defaults) { request in
            Self.limit(request) == "10000" ? (Self.answer(["new.html", "old.html"], total: 900), 200) : (Self.answer(["new.html"], total: 900), 200)
        }
        await store.load().value
        await store.waitForFetch()
        #expect(store.map.scene.file(path)?.spot == spot)
        #expect(transport.recordedRequests.map(Self.limit) == ["500", "10000"])

        transport.handler = { _ in (Self.answer(["new.html"], total: 900), 200) }
        await store.load().value
        await store.waitForFetch()
        #expect(transport.recordedRequests.count == 3, "a file that is gone is not asked for again and again")
    }

    @Test("A locked answer and a reset empty the map", arguments: [true, false])
    func lockEmptiesTheMap(byServer: Bool) async throws {
        let (store, transport) = try await makeStore { _ in (Self.answer(["secret.html"], total: 1), 200) }
        await store.load().value
        store.map.select(file: store.map.scene.files.first?.id)
        var draft = FileMapProjectDraft()
        draft.name = "Secret plans"
        #expect(store.map.save(draft) == nil)
        store.searchText = "secret"
        store.map.showToast("secret")
        if byServer {
            transport.handler = { _ in (Data(#"{"ok":false,"locked":true,"error":"Unlock first"}"#.utf8), 403) }
            await store.load().value
        } else {
            store.reset()
        }
        #expect(store.map.scene == .empty && store.map.selectedPath == nil && store.map.toast == nil)
        #expect(store.map.hits == nil && store.map.searchWords.isEmpty)
        // Nor does anything come back while it stays locked.
        store.searchText = "secret plans"
        #expect(store.map.scene == .empty && store.map.hits == nil)
        await store.waitForFetch()
        if byServer { #expect(store.map.scene == .empty && store.map.hits == nil) }
    }

    @Test("Locking private Spaces empties the map; unpairing also deletes the saved arrangement")
    func deskStoreLockAndUnpair() async throws {
        let (store, _) = try await HeldTransport.makeStore(
            applying: HiddenModePrivacyTests.fleet(tag: "0", policy: .timeout15m, generatedAt: 1_000, vaultPreview: false)
        )
        let map = store.masterFiles.map
        func fill() {
            map.setViewport(CGSize(width: 1400, height: 800))
            map.apply(MasterFileMapSource(items: [file("reports/a.md")], projects: [MasterFileProject(name: "desk", count: 1)], roots: [root]))
        }
        fill()
        map.setFormat(.row)
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        #expect(map.scene == .empty)
        fill()
        #expect(map.edits.placement.format == .row)
        await store.unpair()
        #expect(map.scene == .empty)
        fill()
        #expect(map.edits.placement.format == .grid)
        await store.snapshotStream.stop()
    }
}
