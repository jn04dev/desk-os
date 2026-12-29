/// The words of the quit dialogs, written by Claude Fable 5.2 (JND-178). Change them there, not here.
public enum QuitCopy {
    public enum Reminder {
        public static let title = "Quitting Desk does not stop your agents"
        public static let body = "Your agents keep working and are still there when you open Desk again. To stop them too, choose Quit and Stop All Agents in the Desk menu."
        /// When Desk runs Desk Server on this Mac itself.
        public static let bodyBuiltInServer = "Your agents keep working and Desk Server keeps running, so an iPhone paired with this Mac stays connected. To stop them all, choose Quit and Stop All Agents in the Desk menu."
        public static let quit = "Quit Desk"
        public static let cancel = "Cancel"
        public static let checkbox = "Don't remind me again"
        public static let settingsToggle = "Show a reminder when you quit Desk"
        public static let settingsNote = "Each time you quit Desk, a reminder says your agents keep working and names the menu item that stops them."
    }

    public enum Stop {
        public static let menuItem = "Quit and Stop All Agents..."
        public static let title = "Quit Desk and stop all agents?"
        public static let confirm = "Quit and Stop All Agents"
        public static let cancel = "Cancel"
        public static let progress = "Stopping agents..."

        /// `hub` is the Mac the agents run on, or nil for this one. `stopsServer`: Desk runs Desk Server on this Mac
        /// itself, so that ends too.
        public static func body(hub: String?, stopsServer: Bool = false) -> String {
            guard let hub else {
                if stopsServer {
                    return "This stops the agents Desk manages on this Mac, including agents working now. A stopped agent does not finish its task. Files it already saved stay. Desk Server stops too, so an iPhone cannot connect to this Mac until you open Desk again."
                }
                return "This stops the agents Desk manages on this Mac, including agents working now. A stopped agent does not finish its task. Files it already saved stay. If one of your Spaces runs Desk Server itself, that Space keeps running."
            }
            return "This stops the agents Desk manages on \(hub), including agents working now. They stop on that Mac, for every device that uses them. A stopped agent does not finish its task. Files it already saved stay. The Space that runs Desk Server keeps running, and private Spaces may too."
        }
    }

    /// What Desk says when it cannot claim that all agents stopped.
    public struct StopFailure: Sendable, Equatable {
        public static let stay = "Stay in Desk"
        public static let quitAnyway = "Quit Desk Only"

        public let title: String
        public let body: String

        /// The agents stopped, but Desk's own Desk Server did not.
        public static let serverStillRunning = StopFailure(
            title: "Desk Server did not stop",
            body: "Your agents stopped. Desk is still open. Stay in Desk to try again, or quit and leave Desk Server running. Leaving it running does no harm. Desk connects to it when you open Desk again."
        )

        private init(title: String, body: String) {
            self.title = title
            self.body = body
        }

        /// Nil when the agents stopped, so Desk has nothing to explain and quits.
        public init?(_ outcome: StopAllAgentsOutcome) {
            switch outcome {
            case .stopped:
                return nil
            case .notConnected:
                title = "Desk is not connected, so no agent was stopped"
                body = "Desk has no connection to Desk Server, so it could not send the request. Desk is still open. Try again when Desk is connected, or quit Desk and leave the agents running."
            case .serverTooOld:
                title = "This Desk Server cannot stop agents yet"
                body = "No agent was stopped. Update Desk Server to stop all agents at once. Until then, close Spaces one at a time in Desk, or quit Desk and leave the agents running."
            case .unconfirmed:
                title = "Desk cannot tell if the agents stopped"
                body = "Desk asked Desk Server to stop the agents but got no clear answer. Some may have stopped and some may still be running. Look at the Spaces in Desk to see which still run."
            case .partlyStopped(let stopped, let failed):
                title = "Some agents did not stop"
                body = "Stopped: \(stopped). Did not stop: \(failed). Desk is still open. You can stay in Desk, or quit Desk and leave the rest running."
            case .refused(let message):
                title = "Desk Server may not have stopped the agents"
                body = "Some agents may still be running. Desk is still open. Desk Server said: \(message)"
            }
        }
    }
}
