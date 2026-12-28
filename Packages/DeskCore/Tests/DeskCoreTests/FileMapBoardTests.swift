import CoreGraphics
import Foundation
import Testing
@testable import DeskCore

/// Repeatable random numbers (SplitMix64), so a failing run can be run again.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("File Map layout (JND-188)")
struct FileMapBoardTests {
    private static let ids = ["a", "b", "c", "d", "e", "f"]

    private static func board(
        _ ids: [String] = ids,
        _ placement: FileMapPlacement = FileMapPlacement(),
        _ geometry: FileMapGeometry = .wide,
        categories: [String: Int] = [:]
    ) -> FileMapBoard {
        FileMapBoard(items: ids.map { .init(id: $0, categoryCount: categories[$0] ?? 6) }, placement: placement, geometry: geometry)
    }

    private static func cells(_ board: FileMapBoard) -> [String: FileMapCell] {
        Dictionary(uniqueKeysWithValues: board.nodes.map { ($0.id, $0.cell) })
    }

    /// Frames of different projects keep their clear space.
    private static func overlaps(_ board: FileMapBoard) -> [String] {
        let frames = board.nodes.map { (id: $0.id, rect: board.frame(of: $0).insetBy(dx: -FileMapGeometry.padding, dy: -FileMapGeometry.padding)) }
        return frames.indices.flatMap { i in
            frames.indices.dropFirst(i + 1).filter { j in
                // Saved places are rounded to a thousandth of a cell.
                let shared = frames[i].rect.intersection(frames[j].rect)
                return !shared.isNull && shared.width > 0 && shared.height > 0
            }.map { "\(frames[i].id) and \(frames[$0].id)" }
        }
    }

    /// The board after `placement` is applied the way the store does it: projects in the saved order.
    private static func reordered(_ board: FileMapBoard, _ placement: FileMapPlacement, categories: [String: Int] = [:]) -> FileMapBoard {
        let ids = placement.order.isEmpty ? board.nodes.map(\.id) : placement.order
        return Self.board(ids, placement, board.geometry, categories: categories)
    }

    // MARK: - Ready-made layouts

    @Test("Grid, Horizontal and Vertical put projects on whole cells in order, without overlap")
    func readyMadeLayouts() {
        let grid = Self.board()
        #expect(grid.nodes.map(\.spot) == ["A1", "B1", "C1", "A2", "B2", "C2"])
        #expect(grid.nodes.map(\.cell) == [0, 15, 30, 0, 15, 30].enumerated().map { FileMapCell($1, $0 < 3 ? 0 : 12) })
        let row = Self.board(Self.ids, FileMapPlacement(format: .row))
        #expect(row.nodes.map(\.spot) == ["A1", "B1", "C1", "D1", "E1", "F1"])
        let column = Self.board(Self.ids, FileMapPlacement(format: .col))
        #expect(column.nodes.map(\.spot) == ["A1", "A2", "A3", "A4", "A5", "A6"])
        for board in [grid, row, column] { #expect(Self.overlaps(board).isEmpty) }
        #expect(Self.board(Self.ids, FileMapPlacement(), .slim).nodes.map(\.spot) == ["A1", "B1", "A2", "B2", "A3", "B3"])
    }

    @Test("A project with more categories pushes the next row down")
    func tallProject() {
        let board = Self.board(categories: ["b": 9])
        #expect(board.nodes[1].height == 904)
        #expect(board.nodes[3].cell.y > 12)
        #expect(Self.overlaps(board).isEmpty)
    }

    @Test("Many projects spread sideways instead of making one long strip", arguments: [FileMapGeometry.wide, .mid, .slim])
    func manyProjects(geometry: FileMapGeometry) {
        #expect(geometry.gridColumns(projects: geometry.columns * 3) == geometry.columns)
        let board = Self.board((0..<80).map { "p\($0)" }, FileMapPlacement(), geometry)
        #expect(Self.overlaps(board).isEmpty)
        let shape = board.bounds.width / board.bounds.height
        #expect((0.35...2.4).contains(shape), "\(shape)")
    }

    @Test("An empty map has no projects and nothing to land on")
    func emptyBoard() {
        #expect(FileMapBoard.empty.nodes.isEmpty && FileMapBoard.empty.bounds == .zero)
        #expect(FileMapBoard.empty.land("a", at: FileMapCell(0, 0)) == nil)
        #expect(FileMapBoard.empty.move("a", to: .init(cell: FileMapCell(0, 0), swap: nil)) == nil)
    }

    // MARK: - Landing

    @Test("A clear place is taken as it is, a mostly covered project swaps, a grazed one is cleared")
    func landing() throws {
        let board = Self.board()
        let far = FileMapCell(60, 3)
        #expect(board.land("a", at: far) == .init(cell: far, swap: nil))
        #expect(board.land("a", at: FileMapCell(16, 1)) == .init(cell: FileMapCell(15, 0), swap: "b"))
        let grazed = try #require(board.land("c", at: FileMapCell(41, 9)))
        #expect(grazed.swap == nil)
        #expect(grazed.cell == FileMapCell(45, 9) || grazed.cell == FileMapCell(44, 9), "\(grazed.cell)")
        let placement = try #require(board.move("c", to: grazed))
        #expect(Self.overlaps(Self.reordered(board, placement)).isEmpty)
    }

    @Test("A swap keeps a ready-made layout and changes the order; any other move makes the layout the user's own")
    func moveKeepsOrLeavesTheLayout() throws {
        let board = Self.board()
        let onNeighbour = try #require(board.land("a", at: FileMapCell(15, 0)))
        let swapped = try #require(board.move("a", to: onNeighbour))
        #expect(swapped.format == .grid && swapped.positions.isEmpty)
        #expect(swapped.order == ["b", "a", "c", "d", "e", "f"])

        let inTheOpen = try #require(board.land("a", at: FileMapCell(50, 0)))
        let moved = try #require(board.move("a", to: inTheOpen))
        #expect(moved.format == .own)
        #expect(moved.positions["a"] == FileMapCell(50, 0))
        #expect(moved.positions["b"] == FileMapCell(15, 0))
        #expect(moved.order == ["b", "c", "a", "d", "e", "f"])
        #expect(board.move("a", to: .init(cell: FileMapCell(0, 0), swap: nil)) == nil, "back in its own place")
    }

    @Test("Moving keeps what was saved for projects that are not on the map right now")
    func absentProjectsKeepTheirPlace() throws {
        let saved = FileMapPlacement(format: .own, order: ["gone", "a", "b"], positions: [
            "a": FileMapCell(0, 0), "b": FileMapCell(15, 0), "gone": FileMapCell(90, 4),
        ])
        let board = Self.board(["a", "b"], saved)
        let next = try #require(board.move("a", to: .init(cell: FileMapCell(0, 20), swap: nil)))
        #expect(next.positions["gone"] == FileMapCell(90, 4))
        #expect(next.order == ["b", "a", "gone"])
    }

    @Test("On a narrower window projects are shown clear of each other while the saved places stay")
    func narrowWindowKeepsSavedPlaces() throws {
        // Fits the wide plan, where a project is 14 cells wide and 11 tall; the slim plan is 12 tall.
        let saved = FileMapPlacement(format: .own, order: ["a", "b", "c"], positions: [
            "a": FileMapCell(0, 0), "b": FileMapCell(0, 11), "c": FileMapCell(30, 0),
        ])
        let slim = Self.board(["a", "b", "c"], saved, .slim)
        #expect(Self.overlaps(slim).isEmpty)
        #expect(try #require(slim.node("b")).cell.y > 11)
        let next = try #require(slim.move("c", to: .init(cell: FileMapCell(45, 0), swap: nil)))
        #expect(next.positions["b"] == FileMapCell(0, 11))
    }

    // MARK: - Arrow keys

    @Test("Arrows swap with the next project that way, and move into open space at the edge")
    func arrows() throws {
        let board = Self.board()
        #expect(board.nudge("a", .right, fine: false) == .init(cell: FileMapCell(15, 0), swap: "b"))
        #expect(board.nudge("a", .down, fine: false) == .init(cell: FileMapCell(0, 12), swap: "d"))
        #expect(board.nudge("a", .left, fine: false) == .init(cell: FileMapCell(-15, 0), swap: nil))
        #expect(board.nudge("a", .up, fine: false) == .init(cell: FileMapCell(0, -12), swap: nil))
        // A project is 13.75 cells wide with its clear space, so there is room for one small step, not two.
        #expect(board.nudge("a", .right, fine: true) == .init(cell: FileMapCell(1, 0), swap: nil))
        let stepped = try #require(board.move("a", to: .init(cell: FileMapCell(1, 0), swap: nil)))
        #expect(Self.reordered(board, stepped).nudge("a", .right, fine: true) == nil)
    }

    @Test("With Grid snapping back on, an arrow puts a free-floating project back on the grid", arguments: FileMapDirection.allCases)
    func arrowSnapsAgain(direction: FileMapDirection) throws {
        var placement = FileMapPlacement(format: .own, snap: false, order: ["a"], positions: ["a": FileMapCell(3.37, -2.61)])
        let free = try #require(Self.board(["a"], placement).nudge("a", direction, fine: false)).cell
        #expect(free.x != free.x.rounded() && free.y != free.y.rounded(), "free-floating keeps the exact place")
        placement.snap = true
        for fine in [false, true] {
            let cell = try #require(Self.board(["a"], placement).nudge("a", direction, fine: fine)).cell
            #expect(cell.x == cell.x.rounded() && cell.y == cell.y.rounded(), "\(cell)")
        }
    }

    // MARK: - Labels

    @Test("Column letters go on after Z, the same for the ruler and the zoom buttons")
    func columnLabels() {
        #expect([0, 1, 25, 26, 27, 51, 52, 701, 702].map(FileMapLabels.column) == ["A", "B", "Z", "AA", "AB", "AZ", "BA", "ZZ", "AAA"])
        let row = Self.board((0..<60).map { "p\($0)" }, FileMapPlacement(format: .row))
        #expect(row.columnStarts.count == 60)
        #expect(Set(row.nodes.map(\.spot)).count == 60)
        for node in row.nodes {
            #expect(node.spot == FileMapLabels.column(node.column) + "1")
            #expect(row.columnStarts[node.column] == Double(row.frame(of: node).minX))
        }
    }

    // MARK: - Any arrangement

    @Test("500 random changes never make two projects overlap", arguments: [UInt64(1), 7, 2026], [FileMapGeometry.wide, .slim])
    func randomChanges(seed: UInt64, geometry: FileMapGeometry) {
        var random = SeededGenerator(state: seed)
        var categories: [String: Int] = ["c": 8, "f": 13]
        var ids = Self.ids + ["g", "h"]
        var board = Self.board(ids, FileMapPlacement(), geometry, categories: categories)
        for step in 0..<500 {
            var placement = board.placement
            let id = ids.randomElement(using: &random)!
            switch Int.random(in: 0..<12, using: &random) {
            case 0: placement.snap.toggle()
            case 1:
                placement.format = [.grid, .row, .col].randomElement(using: &random)!
                placement.positions = [:]
            case 2: categories[id] = Int.random(in: 6...14, using: &random)
            case 3 where ids.count < 14: ids.append("n\(step)")
            case 4...6:
                if let landing = board.nudge(id, FileMapDirection.allCases.randomElement(using: &random)!, fine: Bool.random(using: &random)),
                   let next = board.move(id, to: landing) { placement = next }
            default:
                let near = board.nodes.randomElement(using: &random)!.cell
                var cell = FileMapCell(near.x + .random(in: -16...16, using: &random), near.y + .random(in: -14...14, using: &random))
                if placement.snap { cell = FileMapCell(cell.x.rounded(), cell.y.rounded()) }
                guard let landing = board.land(id, at: cell) else {
                    Issue.record("step \(step): nowhere to land")
                    continue
                }
                if let next = board.move(id, to: landing) { placement = next }
            }
            let rank = placement.order.enumerated().reduce(into: [String: Int]()) { $0[$1.element] = $1.offset }
            ids = ids.enumerated().sorted { (rank[$0.element] ?? .max, $0.offset) < (rank[$1.element] ?? .max, $1.offset) }.map(\.element)
            board = Self.board(ids, placement, geometry, categories: categories)
            let overlaps = Self.overlaps(board)
            #expect(overlaps.isEmpty, "seed \(seed), step \(step): \(overlaps)")
            #expect(Set(board.nodes.map(\.id)) == Set(ids))
            if !overlaps.isEmpty { return }
        }
    }

    // MARK: - Camera

    @Test("Fit all shows every project; the opening view keeps names readable; a close-up is clearly closer", arguments: [
        CGSize(width: 2000, height: 800), CGSize(width: 1440, height: 900), CGSize(width: 1024, height: 768), CGSize(width: 640, height: 900), CGSize(width: 320, height: 640),
    ])
    func cameras(size: CGSize) throws {
        let board = Self.board(Self.ids, FileMapPlacement(), .forWidth(size.width))
        let optics = FileMapOptics(board: board, width: size.width, height: size.height)
        let whole = optics.whole(), offset = optics.worldOffset(whole)
        for node in board.nodes {
            let rect = board.frame(of: node)
            #expect(offset.x + rect.minX * whole.zoom >= 0 && offset.x + rect.maxX * whole.zoom <= size.width + 1)
            #expect(offset.y + rect.minY * whole.zoom >= 0 && offset.y + rect.maxY * whole.zoom <= size.height + 1)
        }
        // Also with so few projects that all of them fit close up.
        for count in 1...board.nodes.count {
            let board = Self.board(Array(Self.ids.prefix(count)), FileMapPlacement(), .forWidth(size.width))
            let optics = FileMapOptics(board: board, width: size.width, height: size.height), home = optics.home()
            #expect(optics.focused(home, homeZoom: home.zoom) == nil)
            for node in board.nodes {
                #expect(optics.focused(optics.closeUp(node), homeZoom: home.zoom)?.id == node.id)
            }
        }
    }

    @Test("The bars at the bottom take two rows where one is too narrow, and the map leaves room for them", arguments: [
        (390.0, false, true), (720, false, false), (900, false, false), (900, true, true), (1100, true, true), (1180, true, false),
    ])
    func stackedBars(width: Double, isIndexOpen: Bool, stacks: Bool) {
        let optics = FileMapOptics(board: Self.board(), width: width, height: 800, isIndexOpen: isIndexOpen)
        #expect(optics.stacksBars == stacks)
        #expect(optics.insets().bottom == (stacks ? 116 : 64))
    }

    @Test("Zooming keeps the point under the pointer, within the limits")
    func zoomAnchor() {
        let optics = FileMapOptics(board: Self.board(), width: 1200, height: 800)
        let start = optics.home(), point = CGPoint(x: 300, y: 620)
        let before = optics.world(at: point, start), closer = optics.zoomed(start, by: 1.7, at: point)
        let after = optics.world(at: point, closer)
        #expect(abs(before.x - after.x) < 0.001 && abs(before.y - after.y) < 0.001)
        #expect(optics.zoomed(start, by: 1000, at: point).zoom == FileMapOptics.maximumZoom)
        #expect(optics.zoomed(start, by: 0.0001, at: point).zoom == optics.minimumZoom)
    }
}
