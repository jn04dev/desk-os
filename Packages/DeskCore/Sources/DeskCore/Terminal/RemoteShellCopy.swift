/// The words about plain terminals, written by Claude Fable 5.2 (JND-178). Change them there, not here.
public enum PlainTerminalCopy {
    public static let modePicker = "Space Type"
    public static let modeAgent = "Agent"
    public static let modeTerminal = "Terminal"
    public static let terminalNote = "A normal command line on your Mac, with no agent. It opens in your home folder unless you enter a folder below."
    public static let newTerminal = "New Terminal"
    /// The label of a new one. The next ones get a number behind it.
    static let spaceLabel = "TERMINAL"
    static let serverTooOld = "Desk Server on your Mac is too old to make a plain terminal. Nothing was made. Update Desk Server on your Mac."
    public static let paste = "Paste"
    public static let pasteSpoken = "Paste Clipboard Into Terminal"
    static let pasteEmpty = "The clipboard has no text."
    static let sendStopped = "Part of the paste did not arrive. Desk typed the text before it and did not send the rest."
    static let readOnlyDesk = "This Space runs Desk Server. From another device you can watch it but not type into it."
    static let readOnlyRetired = "A new agent replaced this one. From another device you can read this terminal but not type into it."
}

/// The words about the biometric check before a paired device uses a plain terminal, written by Claude Fable 5.2
/// (JND-178). Change them there, not here. `NSFaceIDUsageDescription` of the iPhone app belongs to them.
public enum RemoteShellCopy {
    public static let settingTitle = "Require Biometric Unlock for Remote Shell"
    #if os(iOS)
    public static let settingNote = "While this is on, this iPhone and other paired devices need Face ID or Touch ID to open a plain terminal or type into one. Turning this setting off here needs the same check."
    public static let pairAgainNote = "While this is on, this iPhone can only watch plain terminals. To open new ones or type into them, pair it again. Start with Unpair This iPhone below."
    static let needsPairing = "This iPhone can watch but not type here. To type, pair it again: in Settings, tap Unpair This iPhone, then scan a new code."
    static let openNeedsPairing = "No plain terminal was opened. To open one, pair this iPhone again. Open Settings, tap Unpair This iPhone, then scan a new code."
    #else
    public static let settingNote = "While this is on, a paired device needs Face ID or Touch ID to open a plain terminal or type into one. The Mac that runs Desk Server never needs this check."
    public static let pairAgainNote = "While this is on, this Mac can only watch plain terminals. To open new ones or type into them, pair it again."
    static let needsPairing = "This Mac can watch but not type here. Pair it again to type."
    static let openNeedsPairing = "No plain terminal was opened. To open one, pair this Mac again."
    #endif
    static let notSaved = "Desk Server did not save the change. The setting is as it was."

    static let locked = "Use Face ID or Touch ID to type here. You can still watch."
    public static let unlock = "Unlock"
    static let unlocking = "Unlocking this terminal"

    static let cancelled = "You closed the Face ID or Touch ID check. Nothing was sent or changed."
    static let failed = "Desk Server did not accept the Face ID or Touch ID check. Nothing was sent or changed. Try again."
    static let checkUnavailable = "Face ID or Touch ID could not start. Nothing was sent or changed. After too many tries, lock this device and enter its passcode or password. Or check its settings."

    /// After "Desk is trying to", in the question of the system.
    static let askType = "type into this terminal"
    static let askOpen = "open a new plain terminal"
    static let askTurnOff = "turn off this check for plain terminals"

    static func refused(_ refusal: BiometricRefusal) -> String {
        switch refusal {
        case .required, .invalid: failed
        case .hardwareKeyRequired: needsPairing
        }
    }

    /// What to say about a check that did not go through, or nil when `error` is about something else.
    static func problem(_ error: any Error, needsPairing: String = needsPairing) -> String? {
        switch error {
        case DeskAPIError.biometricRefused(.hardwareKeyRequired): needsPairing
        case DeskAPIError.biometricRefused(let refusal): refused(refusal)
        case HardwareKeyError.userCancelled: cancelled
        case HardwareKeyError.authFailed, HardwareKeyError.biometricKeyUnavailable: checkUnavailable
        default: nil
        }
    }
}
