/// The words about who sets the size of a terminal, written by Claude Fable 5.2 (JND-178). Change them there, not here.
public enum TerminalSizeCopy {
    #if os(iOS)
    static let fitOn = "This screen sets the terminal size. Tap to stop."
    static let fitOff = "Tap to fit the terminal to this screen."
    #else
    static let fitOn = "This window sets the terminal size. Click to stop."
    static let fitOff = "Click to fit the terminal to this window."
    #endif
    public static let takeOver = "Set Size Here"

    /// What the button above the terminal does.
    public static func button(_ status: TerminalSizeStatus) -> String {
        status == .controlling ? fitOn : fitOff
    }

    /// Nil when nothing is in the way.
    public static func notice(_ status: TerminalSizeStatus) -> String? {
        switch status {
        case .unknown, .watching, .controlling: nil
        case .waiting: "Another window, device or program sets the size now. Desk takes over by itself when it stops. Set Size Here does it at once."
        case .takenOver: "Another program took over the terminal size. Desk no longer sets it."
        case .heldElsewhere: "A program outside Desk sets the terminal size, so Desk does not."
        case .notAllowed: "Desk Server did not let this device set the terminal size. You can still watch."
        }
    }
}
