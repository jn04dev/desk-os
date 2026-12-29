import Foundation

/// The words of the setup check, written by Claude Fable 5.2 (JND-178). Change them there, not here.
public enum MacSetupCopy {
    public static let menuItem = "Check This Mac..."
    public static let title = "What this Mac needs"
    public static let remoteBadge = "Remote client"
    public static let checking = "Checking this Mac..."
    public static let allReady = "This Mac has everything it needs to run the agents."
    public static let checkAgain = "Check Again"
    public static let copyCommand = "Copy command"
    public static let copied = "Copied"
    public static let done = "Done"

    public static func intro(_ role: MacHostRole) -> String {
        switch role {
        case .hub:
            return "This Mac can run the agents itself. It needs the three things below to do that. Skip this list if you connect to another Mac that runs the agents."
        case .remoteClient:
            return "This Intel Mac works as a remote. Desk connects to a Mac with Apple silicon that runs the agents. On this Mac, you do not need to install the agents or the programs they run on."
        }
    }

    public static func spoken(_ status: MacSetupItem.Status) -> String {
        switch status {
        case .ready: return "Ready"
        case .needsAttention: return "Needs attention"
        case .missing: return "Missing"
        }
    }

    enum Server {
        static let title = "Desk Server"
        static let ready = "Desk Server is running and answers."
        static let stopped = "Desk Server was used on this Mac before, but it does not answer now."
        static let stoppedStep = "Open Terminal, go to the desk-server folder, and run the command shown below:"
        static let missing = "Desk Server, which connects Desk to your agents, was not found on this Mac."
        static let missingSteps = [
            "Install Node.js 24 or newer from nodejs.org, and pnpm 10 or newer from pnpm.io.",
            "Open Terminal, then download and build Desk Server:",
            "Start Desk Server, and leave that Terminal window open:",
        ]
        static let builtIn = "Connects Desk to your agents. Built in, not running yet. Desk starts it when you connect to this Mac."
        static let builtInStep = "Choose Local Mac (127.0.0.1) in the form above, then click Connect to Local Desk v2."
        static let otherProgram = "Another program answers at port 8765, the address Desk Server uses."
        static let otherProgramStep = "Quit that program, start Desk Server, then click Check Again."
    }

    enum Herdr {
        static let title = "Herdr"
        static let ready = "Herdr is running, and Desk Server is connected to it."
        static let installed = "Herdr is installed. Desk cannot tell if it is running until Desk Server answers."
        static let notRunning = "Herdr is installed, but Desk Server cannot reach it."
        static let notRunningStep = "Open Terminal and start Herdr:"
        static let missing = "Herdr, the program your agents run in, was not found on this Mac."
        static let missingSteps = ["Open Terminal and install Herdr:", "Start Herdr:"]
        static let builtInNotRunning = "Herdr is built into Desk, but it is not running."
        static let builtInNotRunningStep = "Quit Desk and open it again."
    }

    enum Agents {
        static let title = "Agents"
        static let missing = "No agent is installed on this Mac yet, and one of these three is enough."
        /// In the order of `AgentCLI.allCases`.
        static let missingSteps = [
            "To install Claude Code from Anthropic, run this command in Terminal:",
            "To install Codex from OpenAI, run this command in Terminal:",
            "To install Antigravity from Google, run this command in Terminal:",
        ]

        static func ready(_ names: [String]) -> String {
            "Installed on this Mac: \(names.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))))."
        }
    }

    enum Hub {
        static let title = "Mac that runs your agents"
        static let notPaired = "This Mac is not connected to the Mac that runs your agents yet."
        static let notPairedSteps = [
            "Install Tailscale, the private network app, from tailscale.com on both Macs. Sign in to the same account on each.",
            "On the Mac that runs your agents, open Desk, then Settings, and choose Generate Pairing QR.",
            "Copy the pairing link shown there, and paste it into the field Pairing Link or Code in Desk on this Mac.",
        ]
        static let notAnsweringSteps = [
            "Make sure that Mac is awake and Desk Server is running on it.",
            "Make sure Tailscale is connected on both Macs. Tailscale is the private network app that links them.",
        ]

        static func ready(_ hub: String) -> String {
            "This Mac is connected to \(hub), the Mac that runs your agents."
        }

        static func notAnswering(_ hub: String) -> String {
            "This Mac is paired with \(hub), but \(hub) does not answer."
        }
    }
}
