import CoreGraphics
import Foundation
import Testing
@testable import DeskCore

private let nowMs = 1_798_140_000_000.0
private let root = "/Users/demo/scratch"

/// The index at the size of a real Mac (JND-210): 545 projects and 10,000 files, newest first. The first 500
/// files, one page, touch 150 of the projects.
enum FileMapScale {
    static let projectCount = 545
    static let fileCount = 10_000

    private static let shapes = [
        "reports/2026-12-01-night-run-%d.md", "specs/SPC - Feature %d.md", "prototypes/board-%d/index.html",
        "decisions/DEC - Choice %d.md", "handovers/lane-%d/HANDOVER.md", "trackers/checklist-%d.xlsx", "renders/view-%d.png",
    ]

    static func project(_ number: Int) -> String { String(format: "project-%03d", number) }

    static let items: [MasterFileItem] = (0..<fileCount).map { number in
        let name = project(number < 500 ? number % 150 : number % projectCount)
        let path = String(format: shapes[number % shapes.count], number)
        return MasterFileItem(
            id: "\(number)", path: "\(root)/\(name)/\(path)", name: (path as NSString).lastPathComponent, project: name,
            kind: .markdown, mtimeMs: nowMs - Double(number) * 60_000, sourceRoot: .scratch
        )
    }

    static func source(_ limit: Int = fileCount) -> MasterFileMapSource {
        let page = Array(items.prefix(limit)), counts = Dictionary(items.map { ($0.project, 1) }, uniquingKeysWith: +)
        return MasterFileMapSource(
            items: page,
            projects: (0..<projectCount).map { MasterFileProject(name: project($0), count: counts[project($0)] ?? 0) },
            roots: [root], matches: Set(page.map(\.path))
        )
    }
}

@Suite("File Map at 545 projects and 10,000 files (JND-210)", .serialized)
@MainActor
struct FileMapScaleTests {
    private static func store(width: Double = 1600, height: Double = 950) -> FileMapStore {
        let map = FileMapStore(now: { Date(timeIntervalSince1970: nowMs / 1000) })
        map.reducesMotion = true
        map.setViewport(CGSize(width: width, height: height))
        return map
    }

    private static func timed(_ name: String, _ body: () -> Void) -> Duration {
        let took = ContinuousClock().measure(body)
        print("BENCH \(name) \(took)")
        return took
    }

    /// Projects whose frame is in the window: what the map builds views for.
    private static func inView(_ map: FileMapStore) -> Int {
        let optics = map.optics
        let topLeft = optics.world(at: .zero, map.camera)
        let bottomRight = optics.world(at: CGPoint(x: optics.width, y: optics.height), map.camera)
        let window = CGRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
            .insetBy(dx: -200, dy: -200)
        return map.board.nodes.filter { map.board.frame(of: $0).intersects(window) }.count
    }

    @Test("The whole index becomes a map and an Index list without a stall", .timeLimit(.minutes(2)))
    func build() {
        let map = Self.store(), source = FileMapScale.source()
        let apply = Self.timed("apply-10000") { map.apply(source) }
        #expect(map.scene.projects.count == FileMapScale.projectCount)
        #expect(map.scene.fileCount == FileMapScale.fileCount)
        #expect(Set(map.board.nodes.map(\.cell)).count == FileMapScale.projectCount, "no two projects share a place")
        var groups: [FileMapIndexGroup] = []
        let index = Self.timed("index-groups") { groups = map.indexGroups }
        #expect(groups.count == FileMapScale.projectCount)
        _ = Self.timed("land") {
            _ = map.board.land(map.board.nodes[0].id, at: map.board.nodes[300].cell.mapped { $0 + 0.5 })
        }
        print("BENCH home-zoom \(map.camera.zoom) in-view \(Self.inView(map))")
        // Generous: a shared CI runner builds without optimisation.
        #expect(apply < .seconds(5))
        #expect(index < .seconds(1))
    }

    @Test("The opening view shows readable projects, not every one of them as a speck", arguments: [
        CGSize(width: 1600, height: 950), CGSize(width: 1180, height: 760), CGSize(width: 720, height: 800), CGSize(width: 390, height: 780),
    ])
    func opening(size: CGSize) {
        for limit in [500, FileMapScale.fileCount] {
            let map = Self.store(width: size.width, height: size.height)
            map.apply(FileMapScale.source(limit))
            print("BENCH opening \(Int(size.width)) files \(limit) zoom \(map.camera.zoom) in-view \(Self.inView(map))")
            #expect(!map.metrics.isTiny, "projects show more than a speck")
            #expect(Self.inView(map) <= 40)
            #expect(Self.inView(map) >= 1, "the canvas is not blank")
        }
    }
}
