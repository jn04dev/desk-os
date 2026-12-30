/// The words about the Herdr inside Desk, written by Claude Fable 5.2 (JND-178). Change them there, not here.
public enum HerdrCopy {
    public static let title = "Herdr"
    public static let intro = "Herdr is the program your agents run in. This one is built into Desk, separate from any Herdr you installed."
    public static let statusLabel = "Status"
    public static let versionLabel = "Version"
    public static let reasonLabel = "Reason"
    public static let tryAgain = "Start Herdr"
    public static let rulesToggle = "Get new rules for agent status"
    public static let rulesNote = "The rules tell Herdr if an agent is working, waiting for an answer, or idle. When on, Herdr looks on herdr.dev for new rules by itself. When off, it keeps its rules and does not ask herdr.dev."

    static let backingOffNote = "Herdr ended. Desk Server starts it again by itself. There is nothing to do."
    static let unresponsiveNote = "Herdr is running but does not answer. Desk leaves it alone, because agents may still be working in it."
    static let failedNote = "Herdr ended several times, so Desk Server stopped starting it. The agents in it are not running. Click Start Herdr to start it again."
    /// For the setup check.
    static let checkBuiltIn = "Your agents run in Herdr. It is built into Desk and starts with Desk Server. There is nothing to install."
    static let checkFailedStep = "In Desk Settings, under Herdr, click Start Herdr. Settings opens only when Desk is connected to this Mac."

    public static func state(_ state: EmbeddedHerdrStatus.State) -> String {
        switch state {
        case .starting: "Starting"
        case .running: "Running"
        case .backingOff: "Restarting soon"
        case .unresponsive: "Not answering"
        case .failed: "Stopped"
        case .unknown: "Unknown"
        }
    }

    /// What the state means for the agents, or which version waits for a restart. Nil when all is well.
    public static func note(_ herdr: EmbeddedHerdrStatus) -> String? {
        switch herdr.state {
        case .backingOff: return backingOffNote
        case .unresponsive: return unresponsiveNote
        case .failed: return failedNote
        case .starting, .unknown: return nil
        case .running:
            guard let update = herdr.waitingUpdate else { return nil }
            return "Desk now includes Herdr \(update.bundled). Your agents keep working in Herdr \(update.running). The new version starts after this Mac restarts. A restart ends the running agents, so there is no hurry."
        }
    }

    public static func restarted(_ count: Int) -> String { "Restarts since Desk Server started: \(count)" }

    public static func rules(_ note: HerdrSettingsModel.RulesNote) -> String {
        switch note {
        case .savedForNextStart: "Saved, but not in use yet. Herdr uses this setting the next time it starts."
        case .notSaved: "Desk could not save the setting. The switch shows the old value."
        }
    }
}
