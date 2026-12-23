import DeskCore
import SwiftUI

// JND-113 (D-09, D-14): how a view knows whether the user can see it.
//
// `RootView` puts the app presentation (`DeskStore.appPresentation`) into the environment; each
// container that hides a subtree without removing it (opacity 0, like the Feed behind the
// Terminal or Files tab) adds cover with `.deskSurfaceCovered(when:)`. Leaf views read
// `\.deskSurfaceVisibility` and the DeskCore rules (`isOnScreen`, `allowsRepeatingAnimation`).
//
// Repeating decorations are Core Animation (`MotionDecorationView`), never SwiftUI `repeatForever`, which
// updates the whole hosting view every display frame.

private struct DeskSurfaceVisibilityKey: EnvironmentKey {
    static let defaultValue: DeskSurfaceVisibility = .visible
}

extension EnvironmentValues {
    var deskSurfaceVisibility: DeskSurfaceVisibility {
        get { self[DeskSurfaceVisibilityKey.self] }
        set { self[DeskSurfaceVisibilityKey.self] = newValue }
    }
}

private struct DeskSurfaceCoverModifier: ViewModifier {
    let isHidden: Bool
    @Environment(\.deskSurfaceVisibility) private var parent

    func body(content: Content) -> some View {
        content.environment(\.deskSurfaceVisibility, parent.covered(when: isHidden))
    }
}

extension View {
    /// Marks this subtree as not visible while `hidden` is true (it stays mounted but cannot be seen).
    func deskSurfaceCovered(when hidden: Bool) -> some View {
        modifier(DeskSurfaceCoverModifier(isHidden: hidden))
    }
}
