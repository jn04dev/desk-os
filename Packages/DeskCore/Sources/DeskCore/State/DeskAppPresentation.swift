/// Whether the user can currently see any Desk window (JND-113, A-10 / D-14 / B-09 / C1-07).
///
/// The app targets detect it (macOS: app hidden, every window minimised or fully occluded; iOS: scene
/// not active) and report it through `DeskStore.setAppPresentation(_:)`. The store uses it to apply
/// snapshots at a reduced rate while hidden, and views read `DeskStore.appPresentation` to stop
/// repeating animations nobody can see.
public enum DeskAppPresentation: Sendable, Equatable {
    case visible
    case hidden
}
