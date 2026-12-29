import AppKit
import DeskCore
import SwiftUI

/// The divider on the inner edge of a sidebar: drag it to resize, double-click it for the default width.
///
/// It draws a 1 pt hairline on the seam with the workspace. Every end of a drag or a hover goes through
/// `endDrag` or `syncCursor`, also the ones without an event of their own: a cancelled drag, and a sidebar
/// that closes under the mouse. A closed sidebar stays mounted, so `onDisappear` alone would miss that one.
struct MacEdgeResizeDivider: View {
    static let hitWidth = CGFloat(SidebarWidthPolicy.dividerWidth)

    private struct Drag {
        let start: Double
        let limit: Double
        var width: Double
        var hasResized = false
    }

    let sidebar: WorkspaceSidebars.Sidebar
    /// The widths on screen.
    let fit: SidebarFit
    /// The widths the user chose.
    @Binding var widths: SidebarWidths
    @Binding var isMoving: Bool
    /// The user has settled on a width.
    let onCommit: (WorkspaceSidebars.Sidebar) -> Void

    @Environment(\.deskPalette) private var palette
    /// False while the sidebar is closed or another page covers it.
    @Environment(\.isEnabled) private var isEnabled
    @State private var drag: Drag?
    @State private var isHovering = false
    @State private var cursor = ResizeCursorBalance()
    /// Also goes back to false when the drag is cancelled, which `onEnded` does not report.
    @GestureState private var isPressed = false

    private var isActive: Bool { isHovering || drag != nil }

    var body: some View {
        ZStack(alignment: sidebar == .spaces ? .trailing : .leading) {
            Color.clear
            Rectangle()
                .fill(isActive ? palette.accent.opacity(0.65) : palette.hairline)
                .frame(width: isActive ? 2 : 1)
        }
        .frame(width: Self.hitWidth)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering && isEnabled
            syncCursor()
        }
        .onChange(of: isEnabled) { _, isEnabled in
            if !isEnabled { release() }
        }
        .onDisappear(perform: release)
        .gesture(
            // Global: the divider moves with the drag, and in its own space the mouse would seem to stand still.
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($isPressed) { _, pressed, _ in pressed = true }
                .onChanged { move(by: Double($0.translation.width)) }
                .onEnded { _ in endDrag() }
        )
        .onChange(of: isPressed) { _, pressed in
            if !pressed { endDrag() }
        }
        .onTapGesture(count: 2) {
            let movesAway = fit[sidebar] != SidebarWidthPolicy.defaultWidth(sidebar)
            widths.reset(sidebar)
            onCommit(sidebar)
            // The end of the hover is only reported once the mouse moves.
            if movesAway { release() }
        }
        .accessibilityElement()
        .accessibilityLabel(sidebar == .spaces ? "Resize Spaces sidebar" : "Resize Agenda sidebar")
    }

    private func move(by translation: Double) {
        guard isEnabled else { return }
        var current = drag ?? Drag(start: fit[sidebar], limit: fit.limit(sidebar), width: fit[sidebar])
        let width = SidebarWidthPolicy.dragged(sidebar, from: current.start, translation: translation, limit: current.limit)
        // At a limit the chosen width stays, also one that this window has no room for.
        if width != current.width {
            widths.resize(sidebar, to: width)
            current.width = width
            current.hasResized = true
        }
        drag = current
        isMoving = true
        syncCursor()
    }

    private func endDrag() {
        // The split preview's divider shares `isMoving`, so only a drag of this one may end it.
        guard let ended = drag else { return }
        drag = nil
        isMoving = false
        syncCursor()
        if ended.hasResized { onCommit(sidebar) }
    }

    private func release() {
        isHovering = false
        endDrag()
        syncCursor()
    }

    private func syncCursor() {
        switch cursor.update(isHovering: isHovering, isDragging: drag != nil) {
        case .push: NSCursor.resizeLeftRight.push()
        case .pop: NSCursor.pop()
        case nil: break
        }
    }
}
