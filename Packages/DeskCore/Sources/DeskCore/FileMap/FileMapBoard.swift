import CoreGraphics
import Foundation

public enum FileMapFormatKind: String, Codable, CaseIterable, Sendable {
    /// Three ready-made layouts, and `own` once a project was moved by hand.
    case grid, row, col, own
}

/// Where projects sit, as it is saved.
public struct FileMapPlacement: Codable, Sendable, Equatable {
    public var format: FileMapFormatKind = .grid
    public var snap = true
    /// Project ids in the order they are laid out in. Empty for the original order.
    public var order: [String] = []
    /// Used by `own` only.
    public var positions: [String: FileMapCell] = [:]

    public init(format: FileMapFormatKind = .grid, snap: Bool = true, order: [String] = [], positions: [String: FileMapCell] = [:]) {
        self.format = format
        self.snap = snap
        self.order = order
        self.positions = positions
    }
}

public enum FileMapDirection: CaseIterable, Sendable {
    case left, right, up, down

    var step: (x: Double, y: Double) {
        switch self {
        case .left: return (-1, 0)
        case .right: return (1, 0)
        case .up: return (0, -1)
        case .down: return (0, 1)
        }
    }
}

/// Every project's place, worked out from a saved placement. Projects never overlap, whatever was saved.
public struct FileMapBoard: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public let id: String
        public let categoryCount: Int

        public init(id: String, categoryCount: Int = 6) {
            self.id = id
            self.categoryCount = categoryCount
        }
    }

    public struct Node: Sendable, Equatable, Identifiable {
        public let id: String
        public let height: Double
        public fileprivate(set) var cell: FileMapCell
        public fileprivate(set) var column = 0
        public fileprivate(set) var row = 0
        public var spot: String { FileMapLabels.spot(column: column, row: row) }
    }

    /// Where a dropped project goes. With `swap`, that project takes its place.
    public struct Landing: Sendable, Equatable {
        public let cell: FileMapCell
        public let swap: String?
    }

    /// How far from the middle a project can be placed, in cells.
    public static let limit = 600.0
    private static let tolerance = 0.002

    public let geometry: FileMapGeometry
    public let placement: FileMapPlacement
    /// In the order of keys 1 to 9 and the Index.
    public private(set) var nodes: [Node]
    /// Left edges of the columns and top edges of the rows, in world units.
    public private(set) var columnStarts: [Double] = []
    public private(set) var rowStarts: [Double] = []
    /// Everything from the first project to the last, without frames.
    public private(set) var bounds: CGRect = .zero

    public static let empty = FileMapBoard(items: [], placement: FileMapPlacement(), geometry: .wide)

    public init(items: [Item], placement: FileMapPlacement, geometry: FileMapGeometry) {
        self.geometry = geometry
        self.placement = placement
        nodes = items.map { Node(id: $0.id, height: geometry.height(categories: $0.categoryCount), cell: FileMapCell(0, 0)) }
        guard !nodes.isEmpty else { return }
        if placement.format == .own { arrangeOwn() } else { arrangeFormat() }

        let columns = Self.lanes(nodes.map(\.cell.x), near: 7), rows = Self.lanes(nodes.map(\.cell.y), near: 5)
        for index in nodes.indices {
            nodes[index].column = columns[nodes[index].cell.x] ?? 0
            nodes[index].row = rows[nodes[index].cell.y] ?? 0
        }
        columnStarts = Self.starts(columns).map { $0 * geometry.cellWidth }
        rowStarts = Self.starts(rows).map { $0 * geometry.cellHeight }
        bounds = nodes.dropFirst().reduce(frame(of: nodes[0])) { $0.union(frame(of: $1)) }
    }

    public func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

    public func origin(of cell: FileMapCell) -> CGPoint {
        CGPoint(x: cell.x * geometry.cellWidth, y: cell.y * geometry.cellHeight)
    }

    /// The project without the frame around it.
    public func frame(of node: Node) -> CGRect {
        CGRect(origin: origin(of: node.cell), size: CGSize(width: geometry.width, height: node.height))
    }

    // MARK: - Arranging

    private mutating func arrangeFormat() {
        let columns = switch placement.format {
        case .row: nodes.count
        case .col: 1
        default: geometry.gridColumns(projects: nodes.count)
        }
        var y = 0.0
        for start in stride(from: 0, to: nodes.count, by: columns) {
            let line = start..<min(start + columns, nodes.count)
            for index in line { nodes[index].cell = FileMapCell(Double(index - start) * FileMapGeometry.columnStep, y) }
            let tallest = nodes[line].map(\.height).max() ?? 0
            y += ((tallest + geometry.rowGap) / geometry.cellHeight).rounded(.up)
        }
    }

    private mutating func arrangeOwn() {
        var done: [Node] = []
        // A project that grew, or a narrower window, never makes two overlap: the lower one moves down.
        let placed = nodes.compactMap { node -> Node? in
            guard let cell = placement.positions[node.id] else { return nil }
            var node = node
            node.cell = cell
            return node
        }.sorted { ($0.cell.y, $0.cell.x) < ($1.cell.y, $1.cell.x) }
        for var node in placed {
            while let other = done.first(where: { clash(node, at: node.cell, with: $0) }) {
                let y = other.cell.y + geometry.neededRows(height: other.height)
                node.cell.y = placement.snap ? y.rounded(.up) : y
            }
            done.append(node)
        }
        // A new project takes the first free place.
        let left = done.map(\.cell.x).min() ?? 0, top = done.map(\.cell.y).min() ?? 0
        var next = 0
        for var node in nodes where placement.positions[node.id] == nil {
            repeat {
                node.cell = FileMapCell(left + Double(next % 3) * FileMapGeometry.columnStep, top + Double(next / 3) * 12)
                next += 1
            } while done.contains { clash(node, at: node.cell, with: $0) }
            done.append(node)
        }
        let cells = Dictionary(done.map { ($0.id, $0.cell) }) { first, _ in first }
        for index in nodes.indices { nodes[index].cell = cells[nodes[index].id]! }
    }

    /// Whether `node` at `cell` would touch `other`, the clear space between frames included.
    func clash(_ node: Node, at cell: FileMapCell, with other: Node) -> Bool {
        abs(cell.x - other.cell.x) < geometry.neededColumns - Self.tolerance
            && cell.y < other.cell.y + geometry.neededRows(height: other.height) - Self.tolerance
            && other.cell.y < cell.y + geometry.neededRows(height: node.height) - Self.tolerance
    }

    /// Groups nearly equal values: projects roughly in line share a column letter or a row number.
    private static func lanes(_ values: [Double], near: Double) -> [Double: Int] {
        var lanes: [Double: Int] = [:], from = -Double.infinity, lane = -1
        for value in Set(values).sorted() {
            if value >= from + near {
                from = value
                lane += 1
            }
            lanes[value] = lane
        }
        return lanes
    }

    private static func starts(_ lanes: [Double: Int]) -> [Double] {
        Dictionary(grouping: lanes.keys) { lanes[$0]! }.sorted { $0.key < $1.key }.map { $0.value.min()! }
    }

    /// Left to right, then down.
    private static func reading(_ positions: [String: FileMapCell]) -> [String] {
        let rows = lanes(positions.values.map(\.y), near: 5)
        return positions.sorted { a, b in
            let (rowA, rowB) = (rows[a.value.y]!, rows[b.value.y]!)
            if rowA != rowB { return rowA < rowB }
            return a.value.x != b.value.x ? a.value.x < b.value.x : a.key < b.key
        }.map(\.key)
    }

    // MARK: - Moving

    /// Where a project lands: right there if it is clear, in the place of a project it mostly covers (they
    /// swap), or at the nearest clear spot.
    public func land(_ id: String, at cell: FileMapCell) -> Landing? {
        guard let node = node(id) else { return nil }
        let others = nodes.filter { $0.id != id }
        let hit = others.filter { clash(node, at: cell, with: $0) }
        guard !hit.isEmpty else { return Landing(cell: cell, swap: nil) }

        func cover(_ other: Node) -> Double {
            let width = geometry.width / geometry.cellWidth
            let a = node.height / geometry.cellHeight, b = other.height / geometry.cellHeight
            let wide = max(0, width - abs(cell.x - other.cell.x))
            let tall = max(0, min(cell.y + a, other.cell.y + b) - max(cell.y, other.cell.y))
            return wide * tall / (width * min(a, b))
        }
        if let most = hit.max(by: { cover($0) < cover($1) }), cover(most) > 0.35 {
            return Landing(cell: most.cell, swap: most.id)
        }

        let low: (Double) -> Double = { placement.snap ? $0.rounded(.down) : $0 }
        let high: (Double) -> Double = { placement.snap ? $0.rounded(.up) : $0 }
        var xs = [cell.x], ys = [cell.y]
        for other in others {
            xs += [low(other.cell.x - geometry.neededColumns), high(other.cell.x + geometry.neededColumns)]
            ys += [
                low(other.cell.y - geometry.neededRows(height: node.height)),
                high(other.cell.y + geometry.neededRows(height: other.height)),
            ]
        }
        var best: FileMapCell?, nearest = Double.infinity
        for x in Set(xs) {
            for y in Set(ys) {
                let distance = hypot((x - cell.x) * geometry.cellWidth, (y - cell.y) * geometry.cellHeight)
                let spot = FileMapCell(x, y)
                // Ties are settled by place, so the same drop always lands the same way.
                let wins = distance < nearest || (distance == nearest && best.map { (y, x) < ($0.y, $0.x) } == true)
                if wins, !others.contains(where: { clash(node, at: spot, with: $0) }) {
                    nearest = distance
                    best = spot
                }
            }
        }
        // Below the lowest project there is always room, so `best` is set.
        return best.map { Landing(cell: $0, swap: nil) }
    }

    /// The placement after the move, nil when nothing changes. A swap inside a ready-made layout keeps that
    /// layout; any other move makes the layout the user's own.
    public func move(_ id: String, to landing: Landing) -> FileMapPlacement? {
        guard let node = node(id) else { return nil }
        let isOwn = placement.format == .own
        // The others keep their saved places, not where a narrow window pushed them, unless that is where
        // this one now goes.
        var positions: [String: FileMapCell] = [:]
        for other in nodes {
            var saved = other
            if isOwn, let cell = placement.positions[other.id] { saved.cell = cell }
            positions[other.id] = other.id != id && clash(node, at: landing.cell, with: saved) ? other.cell : saved.cell
        }
        var order = nodes.map(\.id)
        if let swap = landing.swap, let a = order.firstIndex(of: id), let b = order.firstIndex(of: swap) {
            positions[id] = landing.cell
            positions[swap] = node.cell
            order.swapAt(a, b)
        } else {
            guard hypot(landing.cell.x - node.cell.x, landing.cell.y - node.cell.y) >= Self.tolerance else { return nil }
            positions[id] = landing.cell
        }

        // Projects without loaded files right now keep what was saved for them.
        let present = Set(order), absent = placement.order.filter { !present.contains($0) }
        var next = placement
        if landing.swap != nil, !isOwn {
            next.order = order + absent
            return next
        }
        positions = positions.mapValues { $0.mapped { ($0 * 1000).rounded() / 1000 } }
        next.format = .own
        next.order = Self.reading(positions) + absent
        next.positions = (isOwn ? placement.positions : [:]).merging(positions) { $1 }
        return next
    }

    /// Arrow keys on a title: swap with the next project that way, or move one place into open space.
    /// `fine` moves a little. Nil when something is in the way.
    public func nudge(_ id: String, _ direction: FileMapDirection, fine: Bool) -> Landing? {
        guard let node = node(id) else { return nil }
        let (dx, dy) = direction.step, others = nodes.filter { $0.id != id }
        // With Grid snapping on, a project left between the lines by Free-floating goes back onto them.
        func place(_ value: Double) -> Double {
            min(Self.limit, max(-Self.limit, placement.snap ? value.rounded() : value))
        }
        if fine {
            let step = placement.snap ? 1 : 0.25
            let cell = FileMapCell(place(node.cell.x + dx * step), place(node.cell.y + dy * step))
            return others.contains { clash(node, at: cell, with: $0) } ? nil : Landing(cell: cell, swap: nil)
        }
        func distance(_ other: Node) -> Double {
            dx != 0 ? abs(other.cell.x - node.cell.x) : abs(other.cell.y - node.cell.y)
        }
        let inLine = others.filter { other in
            if dx != 0 {
                return node.cell.y < other.cell.y + geometry.neededRows(height: other.height)
                    && other.cell.y < node.cell.y + geometry.neededRows(height: node.height)
                    && (other.cell.x - node.cell.x) * dx > 1
            }
            return abs(other.cell.x - node.cell.x) < geometry.neededColumns && (other.cell.y - node.cell.y) * dy > 1
        }
        if let next = inLine.min(by: { distance($0) < distance($1) }) { return Landing(cell: next.cell, swap: next.id) }
        let down = ((node.height + geometry.rowGap) / geometry.cellHeight).rounded(.up)
        return land(id, at: FileMapCell(place(node.cell.x + dx * FileMapGeometry.columnStep), place(node.cell.y + dy * down)))
    }
}
