import Foundation

/// What Desk says when there is no Desk Server on this Mac to use, written by Claude Fable 5.2 (JND-178). Change
/// the words there, not here.
extension BackendProblem: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .portTaken:
            return "Another program uses port 8765, the address of Desk Server. Desk changed nothing. Quit that program, then connect again."
        case .notAnswering:
            return "A program at Desk Server's address, port 8765, does not answer. It may be Desk Server while it is busy. Desk did not start a second Desk Server. Wait a minute, then connect again."
        case .folderInUse:
            return "Desk Server already runs on this Mac at another address, so Desk cannot connect to it. Desk did not start a second one. Stop the other Desk Server, then connect again."
        case .externalStopped:
            return "Desk Server is not running. On this Mac you start it yourself. Start Desk Server, then connect again."
        case .configUnreadable:
            return "Desk cannot read its settings file, config.json in the folder .desk-v2 in your home folder. Desk did not change it or start Desk Server. Correct the file, then connect again."
        case .cannotSave:
            return "Desk could not save a file it needs, so it did not start Desk Server. Check that the disk has free space and that you can write to the folder .desk-v2 in your home folder."
        case .startingAgain:
            return "Desk Server did not start or it stopped. Desk is starting it again by itself. Your agents keep running. You do not need to do anything."
        case .gaveUp:
            return "Desk Server kept stopping, so Desk no longer starts it by itself. Your agents keep running. Quit and reopen Desk to start it. Desk-server.log in Library/Logs in your home folder says why."
        }
    }

    /// Whether Desk brings it up by itself. The others only matter to a person who is connecting: a server that is
    /// busy or that they stopped themselves already shows as not connected.
    public var needsNotice: Bool {
        switch self {
        case .configUnreadable, .cannotSave, .gaveUp: return true
        case .portTaken, .notAnswering, .folderInUse, .externalStopped, .startingAgain: return false
        }
    }
}
