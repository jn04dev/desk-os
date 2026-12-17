import DeskCore
import SwiftUI

// JND-113 (B-09, B-12, C1-07): how a view knows whether the user can see it.
//
// `MacRootView` puts the app presentation (`DeskStore.appPresentation`) into the environment; each
// container that hides a subtree without removing it (opacity 0 behind Queue / Roadmap / Fleet, under a
// Full Width preview) adds cover with `.deskSurfaceCovered(when:)`. Leaf views read
// `\.deskSurfaceVisibility` and the DeskCore rules (`isOnScreen`, `allowsRepeatingAnimation`).
//
// JND-120: repeating decorations on macOS are Core Animation (`MacMotionDecorationView`), never SwiftUI
// `repeatForever`, which re-renders the whole window every display frame.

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
