import Foundation
import Testing

/// Pins how the iPhone shelf is kept apart from the workspace behind it. SwiftUI cannot run inside
/// `swift test`, so these read the source.
@Suite("iPhone shelf stays isolated from the workspace")
struct IOSShelfIsolationGuardTests {
    private static let workspaceFile = "DeskApp/Views/MainWorkspaceView.swift"

    @Test("Dragging, opening or resizing the shelf never runs MainWorkspaceView.body")
    func workspaceBodyReadsNoShelfState() throws {
        let workspace = try MacSourceGuard.structSource(named: "MainWorkspaceView", in: Self.workspaceFile)
        #expect(!workspace.contains("@GestureState"))
        #expect(!workspace.contains("GeometryReader"))
        #expect(!workspace.contains("onGeometryChange"))

        let start = try #require(workspace.range(of: "var body: some View {"))
        let end = try #require(workspace.range(of: "private func openShelf("))
        let body = workspace[start.upperBound..<end.lowerBound]
        #expect(!body.contains("shelf."))
        #expect(!body.contains("$shelf"))
    }

    @Test("ShelfContainer stores built children, so a drag does not build them again")
    func containerStoresChildren() throws {
        let container = try MacSourceGuard.structSource(named: "ShelfContainer", in: Self.workspaceFile)
        #expect(container.contains("private let workspace: Workspace"))
        #expect(container.contains("private let drawer: Drawer"))
        #expect(container.contains("@GestureState"))
        // Only the width: the height changes with every keyboard frame.
        #expect(container.contains("proxy.size.width"))
        #expect(!container.contains("size.height"))
    }
}
