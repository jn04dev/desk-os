/// The words about the hooks of the agents, written by Claude Fable 5.2 (JND-178). Change them there, not here.
public enum AgentHooksCopy {
    public static let sectionTitle = "Agents after a restart"
    public static let sectionIntro = "After a restart, Herdr can bring an agent back into the conversation it was in. For that it needs a hook, a small addition to the agent's settings files on this Mac. Desk shows you the change and asks first."
    public static let review = "Review Change"
    public static let checkAgain = "Check Again"
    public static let sheetBody = "These are the agent's settings files, with the lines Desk would add or remove. A plus sign marks a line to add. A minus sign marks a line to remove. A file tagged No change stays as it is. Passwords and keys are hidden here. Nothing changes until you click Install Hook."
    public static let truncated = "This file has more changes than shown here. Its path is above."
    public static let install = "Install Hook"
    public static let installing = "Installing hook"
    public static let cancel = "Cancel"
    public static let done = "Close"

    public static func sheetTitle(_ agent: AgentCLI) -> String { "Add the hook for \(agent.displayName)" }

    public static func state(_ state: AgentHookModel.State, _ agent: AgentCLI) -> String {
        switch state {
        case .checking: "Checking"
        case .installed: "Hook installed"
        case .notInstalled: "Hook not installed"
        case .agentMissing: "\(agent.displayName) has no settings folder on this Mac. Start it once, then click Check Again."
        case .serverTooOld: "This Desk Server cannot do this yet. Update Desk Server."
        case .failed: "Desk could not check if the hook is installed."
        }
    }

    public static func change(_ change: AgentHookPreview.File.Change) -> String {
        switch change {
        case .create: "Will be added"
        case .modify: "Will change"
        case .unchanged: "No change"
        }
    }

    public static func outcome(_ outcome: AgentHookModel.Outcome, _ agent: AgentCLI) -> String {
        switch outcome {
        case .installed:
            "The hook is installed for \(agent.displayName). It works for agents started from now on. Agents already running need a new start first."
        case .changedMeanwhile:
            "The files or Herdr changed after this window opened, so Desk installed nothing. The window now shows the new change. Read it and click Install Hook again if you agree."
        case .failed:
            "Desk Server could not finish the install. Some of the files may have changed."
        }
    }
}
