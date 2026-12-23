import Foundation

/// Which Mac sidebars are open, and which ones an open file preview has hidden for the time being (JND-137).
///
/// There are only two ways in: the user chooses (`setExpanded`) or a preview opens or closes
/// (`filePreviewChanged`). What was open before the preview is remembered as the sidebars it hid. A sidebar the
/// user shows or hides during the preview leaves that list, so closing the preview respects the choice; one that
/// was closed all along never enters it, so it stays closed.
public struct WorkspaceSidebars: Equatable, Sendable {
    public enum Sidebar: CaseIterable, Sendable {
        /// The Spaces list on the left.
        case spaces
        /// The Agenda rail on the right.
        case agenda
    }

    private var expanded: Set<Sidebar> = [.spaces, .agenda]
    private var hiddenForPreview: Set<Sidebar> = []
    /// Kept here, beside the sidebars, so that a view can move all three in one update.
    public private(set) var isPreviewOpen = false

    public init() {}

    public func isExpanded(_ sidebar: Sidebar) -> Bool {
        expanded.contains(sidebar)
    }

    /// Whether the open preview hid this sidebar, rather than the user.
    public func isHiddenForPreview(_ sidebar: Sidebar) -> Bool {
        hiddenForPreview.contains(sidebar)
    }

    /// The user shows or hides a sidebar.
    public mutating func setExpanded(_ isExpanded: Bool, _ sidebar: Sidebar) {
        guard isExpanded != expanded.contains(sidebar) else { return }
        if isExpanded {
            expanded.insert(sidebar)
        } else {
            expanded.remove(sidebar)
        }
        hiddenForPreview.remove(sidebar)
    }

    /// A file preview opened or closed. Calling it again while one stays open (another file, Split or Full
    /// Width) changes nothing.
    /// - Parameter autoHides: `AutoHideSidebarsSetting` at this moment. It only matters when a preview opens:
    ///   turning it off during a preview never strands the sidebars that preview hid.
    public mutating func filePreviewChanged(isOpen: Bool, autoHides: Bool) {
        guard isOpen != isPreviewOpen else { return }
        isPreviewOpen = isOpen
        if isOpen {
            guard autoHides else { return }
            hiddenForPreview = expanded
            expanded = []
        } else {
            expanded.formUnion(hiddenForPreview)
            hiddenForPreview = []
        }
    }
}

/// "Auto-Hide Sidebars on File Preview": kept in this Mac's own defaults, never sent anywhere.
public enum AutoHideSidebarsSetting {
    public static let key = "desk.mac.settings.autoHideSidebarsOnFilePreview"
    public static let defaultValue = true

    public static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil ? defaultValue : defaults.bool(forKey: key)
    }
}
