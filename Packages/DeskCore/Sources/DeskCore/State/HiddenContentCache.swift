import Foundation

/// Something outside `DeskStore` that holds a copy of private content and must drop it on a lock.
@MainActor
protocol PrivateContentHolder: AnyObject {
    func dropPrivateContent()
}

/// Lets a view that stays mounted while the user cannot see it keep drawing what it last showed.
///
/// While hidden, a body that gets its content here observes only `DeskStore.privateContentRevision`, so
/// store updates do not run it. The first run after it is shown again reads current content. A copy taken
/// before private content was locked away is dropped by the lock itself (the store knows every cache that
/// has asked it for content), so none is left even if the body never runs again.
@MainActor
public final class HiddenContentCache<Content>: PrivateContentHolder {
    private var content: Content?
    private var privateContentRevision: UInt64 = 0
    private weak var store: DeskStore?

    public init() {}

    public func content(isShown: Bool, store: DeskStore, read: () -> Content) -> Content {
        if self.store !== store {
            self.store = store
            content = nil
            store.registerPrivateContentHolder(self)
        }
        let revision = store.privateContentRevision
        if !isShown, let content, revision == privateContentRevision {
            return content
        }
        let current = read()
        content = current
        privateContentRevision = revision
        return current
    }

    func dropPrivateContent() {
        content = nil
    }

    /// Read by tests.
    var holdsContent: Bool { content != nil }
}
