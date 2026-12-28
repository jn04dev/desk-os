import CoreGraphics
import DeskCore
import XCTest

/// Which bars must be there and may not touch each other, at any size (JND-188). Shared with the iOS harness.
@MainActor
enum FileMapLayoutChecks {
    /// Every bar inside the window and clear of the others.
    static func check(
        _ frames: [String: CGRect], in size: CGSize, _ situation: String, isIndexOpen: Bool = false,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let window = CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5)
        let place = "\(situation) at \(Int(size.width)) x \(Int(size.height))"
        XCTAssertTrue(Set(frames.keys).isSuperset(of: ["search", "tools", "zoom"]), "\(place): only \(frames.keys.sorted())", file: file, line: line)
        XCTAssertEqual(frames["index"] != nil, isIndexOpen, "\(place): Index", file: file, line: line)
        for (name, frame) in frames {
            XCTAssertTrue(window.contains(frame), "\(place): \(name) leaves the window: \(frame)", file: file, line: line)
            XCTAssertTrue(frame.width > 30 && frame.height > 14, "\(place): \(name) has no room", file: file, line: line)
        }
        // Without room beside it the Index lies over all of the map and the bars at the bottom, not over a part.
        // A message lies over the map only.
        if isIndexOpen, size.width < 900 {
            XCTAssertGreaterThan(frames["index"]?.width ?? 0, size.width - 20, "\(place): the Index covers a part", file: file, line: line)
        }
        let covered: Set<String> = isIndexOpen && size.width < 900 ? ["dock", "zoom", "toast"] : ["toast"]
        let apart = frames.filter { !covered.contains($0.key) }.sorted { $0.key < $1.key }
        for (index, one) in apart.enumerated() {
            for other in apart.dropFirst(index + 1) {
                XCTAssertFalse(
                    one.value.insetBy(dx: 0.5, dy: 0.5).intersects(other.value),
                    "\(place): \(one.key) \(one.value) lies over \(other.key) \(other.value)", file: file, line: line
                )
            }
        }
    }

    /// The projects of the map: whole in the overview unless there is too much for the window, and never over
    /// each other.
    static func checkProjects(_ map: FileMapStore, _ situation: String, file: StaticString = #filePath, line: UInt = #line) {
        let nodes = map.board.nodes
        XCTAssertEqual(nodes.count, FileMapFixture.files.count, situation, file: file, line: line)
        for (index, one) in nodes.enumerated() {
            let frame = map.board.frame(of: one).insetBy(dx: -FileMapGeometry.padding, dy: -FileMapGeometry.padding)
            for other in nodes.dropFirst(index + 1) {
                let otherFrame = map.board.frame(of: other).insetBy(dx: -FileMapGeometry.padding, dy: -FileMapGeometry.padding)
                XCTAssertFalse(frame.intersects(otherFrame), "\(situation): two projects overlap", file: file, line: line)
            }
            // Cards stay in their category, and categories in their project, at this zoom.
            let metrics = map.metrics, size = CGSize(width: map.board.geometry.width * metrics.zoom, height: one.height * metrics.zoom)
            guard !metrics.isTiny, let project = map.scene.project(one.id) else { continue }
            for bay in project.categories.indices {
                let rect = metrics.bayRect(bay)
                XCTAssertTrue(
                    CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1).contains(rect), "\(situation): category \(bay) of \(project.name)",
                    file: file, line: line
                )
                guard metrics.detail == .files else { continue }
                for card in 0..<metrics.cardsPerBay {
                    XCTAssertTrue(
                        CGRect(origin: .zero, size: rect.size).contains(metrics.cardRect(card)), "\(situation): card \(card)",
                        file: file, line: line
                    )
                }
            }
        }
    }

    /// The middle of a file's card in the window, from the top left.
    static func point(of path: String, _ map: FileMapStore) -> CGPoint? {
        let metrics = map.metrics, offset = map.optics.worldOffset(map.camera)
        guard let file = map.scene.file(path), let node = map.board.node(file.spot.project), let project = map.scene.project(node.id),
              let bay = project.categories.firstIndex(where: { $0.id == file.spot.category }) else { return nil }
        let origin = map.board.frame(of: node).origin, rect = metrics.bayRect(bay)
        var point = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.45)
        if metrics.detail == .files {
            guard let index = map.shownFiles(project, bay: bay, count: metrics.cardsPerBay).firstIndex(where: { $0.id == path }) else { return nil }
            let card = metrics.cardRect(index)
            point = CGPoint(x: rect.minX + card.midX * 0.8, y: rect.minY + card.midY)
        }
        return CGPoint(x: offset.x + origin.x * metrics.zoom + point.x, y: offset.y + origin.y * metrics.zoom + point.y)
    }

    /// The middle of a project's title.
    static func point(ofTitle name: String, _ map: FileMapStore) -> CGPoint? {
        guard let project = map.scene.projects.first(where: { $0.name == name }), let node = map.board.node(project.id) else { return nil }
        let origin = map.board.frame(of: node).origin, offset = map.optics.worldOffset(map.camera), hub = map.metrics.hubRect(projectHeight: node.height)
        return CGPoint(x: offset.x + origin.x * map.camera.zoom + hub.midX, y: offset.y + origin.y * map.camera.zoom + hub.midY)
    }
}
