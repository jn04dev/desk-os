import Foundation

/// Lets a view that stays mounted while the user cannot see it keep drawing what it last showed.
///
/// While hidden, a body that gets its content here observes only `DeskStore.privateContentRevision`, so
/// store updates do not run it. The first run after it is shown again reads current content. A copy taken
/// before private content was locked away is never returned: that body run reads the redacted content.
@MainActor
public final class HiddenContentCache<Content> {
    private var content: Content?
    private var privateContentRevision: UInt64 = 0

    public init() {}

    public func content(isShown: Bool, store: DeskStore, read: () -> Content) -> Content {
        let revision = store.privateContentRevision
        if !isShown, let content, revision == privateContentRevision {
            return content
        }
        let current = read()
        content = current
        privateContentRevision = revision
        return current
    }
}
