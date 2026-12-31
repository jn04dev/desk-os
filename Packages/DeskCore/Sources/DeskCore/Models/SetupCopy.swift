import Foundation

/// The words of the setup of a new Mac (JND-220), written by Claude Fable 5.2 High (JND-178). Change them there, not
/// here. The rows of the system check have theirs in `MacSetupCopy`.
public enum SetupCopy {
    public static let windowTitle = "Set up Desk"
    public static let later = "Finish later"
    public static let skipStep = "Skip this step"
    public static let next = "Next"
    public static let back = "Back"
    public static let checkAgain = "Check again"

    public static func progress(_ step: Int, of total: Int) -> String {
        "Step \(step) of \(total)"
    }

    public enum System {
        public static let title = "Check this Mac"
        public static let intro = "Desk needs two programs, and both are built in. Desk Server links Desk to your agents, the AI programs that do the work. Herdr is the program the agents run in."
        public static let introRemote = "This Intel Mac works as a remote. The agents, the AI programs that do the work, run on another Mac, one with Apple silicon. Connect this Mac to that one to go on."
        public static let connectNote = "Desk is not connected yet. Click Start and connect, and Desk starts Desk Server on this Mac and connects to it."
        public static let connect = "Start and connect"
        public static let connecting = "Starting Desk Server..."
        public static let connected = "Desk is connected to Desk Server on this Mac."
        public static let otherMac = "My agents run on another Mac"
        public static let otherMacNote = "Setup closes and Desk shows the pairing form, which links this Mac to the other one. Setup goes on by itself once this Mac is paired."
        public static let ready = "Desk Server and Herdr are running, and Desk is connected. Click Next to check your agents."
    }

    public enum Agents {
        public static let title = "Your agents"
        public static let intro = "An agent is an AI program that does the work you give it. Desk works with three: Claude Code from Anthropic, Codex from OpenAI and Antigravity from Google. One is enough."
        public static let privacy = "Desk asks each program whether it is signed in. It never opens files with passwords or keys."
        public static let checking = "Checking if it is installed and signed in..."
        public static let notInstalled = "Not installed on this Mac."
        public static let signedIn = "Installed and signed in. Ready to use."
        public static let signedOut = "Installed, but not signed in."
        public static let unknown = "Installed, but Desk could not tell if it is signed in. Click Check again to ask once more."
        public static let installStep = "To install it, copy this command, paste it in Terminal, an app that comes with your Mac, and press Return."
        public static let signInStep = "To sign in, copy this command, paste it in Terminal, an app that comes with your Mac, and press Return. Your browser opens."
        public static let allReady = "You have an agent that is signed in and ready. One is enough."

        /// - Parameter hub: the other Mac's name, or nil before this Mac is paired with it.
        public static func remoteNote(_ hub: String?) -> String {
            guard let hub else { return "Your agents run on another Mac, not on this one. You do not need to install an agent or sign in to one here." }
            return "Your agents run on \(hub), not on this Mac. You do not need to install an agent or sign in to one here."
        }
    }

    public enum How {
        public static let title = "How you work in Desk"
        public static let intro = "This is the idea to remember. You talk to one lead agent, a coordinator, and it gets the work done with other agents."
        public static let startTour = "Start the tour"
        public static let notConnected = "Desk is not connected yet, so there is nothing to show. The tour starts by itself once Desk is connected."

        public static let points: [(lead: String, text: String)] = [
            ("One lead agent", "Tell the lead agent, your coordinator, what you want. It plans the work and hands it out."),
            ("A Space for each project", "Each project has its own Space with its own agent, so several projects can go on at once, side by side."),
            ("You look in where needed", "You do not have to watch every step. Look in where an agent waits for you, for example with a question or a request for permission."),
        ]
    }
}
