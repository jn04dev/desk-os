import Foundation

/// The words of the Help Tour (JND-201), written by Claude Fable 5.2 High and kept word for word (JND-178).
/// The Mac and the iPhone have texts of their own, because their controls differ.
public enum HelpWizardContent {
    /// Under "Replay Help Tour" in Settings.
    public static let replayNote = "Shows the tour again from the first step."

    public static func steps(for platform: HelpWizardPlatform) -> [HelpWizardStep] {
        switch platform {
        case .mac: mac
        case .phone: phone
        }
    }

    private static let mac: [HelpWizardStep] = [
        HelpWizardStep(
            id: .spaces,
            title: "Spaces in the sidebar",
            summary: "Every project is a Space, with an agent that leads the work. The sidebar on the left lists your Spaces, with the ones that wait for you near the top.",
            tips: [
                .init(lead: "How the list is sorted", text: "The inbox sorts itself: Pinned, Needs You, your groups, Working, Settled. Needs You waits for you, and Working has busy agents."),
                .init(lead: "Settle a Space", text: "Point at a Space and click a round icon: Finished, Paused or Dropped. It leaves the inbox, but its agent is not stopped."),
                .init(lead: "Inbox or flat list", text: "Click the list button at the top to switch between the inbox and one flat list of all Spaces."),
                .init(lead: "Pin and group", text: "Right-click a Space and choose Pin to keep it on top. Click New Group to make and name a group, then drag Spaces onto it."),
            ]
        ),
        HelpWizardStep(
            id: .feed,
            title: "Feed and Terminal",
            summary: "Feed is the readable view of an agent: messages, what it did, tables and links. Terminal is its real terminal, live, and you can type into it.",
            tips: [
                .init(lead: "Switch views", text: "Click Feed or Terminal at the top of a Space, or press ⌥⌘1 or ⌥⌘2. Desk keeps your place in the Feed and any unsent message."),
                .init(lead: "Project codes", text: "Click a project code in the Feed, for example JND-143. Desk puts it in the message field, ready for your reply."),
                .init(lead: "Drop files on the Feed", text: "Drop files anywhere on the Feed. Desk adds the path, or location, of each file to your message and does not copy or upload it."),
                .init(lead: "Links open in Desk", text: "Click a link to an HTML page, Markdown file or image. It opens inside Desk, beside the Feed."),
            ]
        ),
        HelpWizardStep(
            id: .agenda,
            title: "The Agenda",
            summary: "The right sidebar holds what waits for you, your plan for today, and what runs now. A button at the right of the top bar shows and hides it.",
            tips: [
                .init(lead: "Needs You", text: "Permission requests stand here word for word, with Allow and Deny. A long one has Review in place of Allow, so you read it all."),
                .init(lead: "Approvals", text: "Also in Needs You: commands an agent wants to run. Each waits for your yes, with its own Approve and Dismiss buttons."),
                .init(lead: "Decision cards", text: "A decision card is a question from an agent. Open it, then use Send to Agent to comment or Answer with This to decide."),
                .init(lead: "Today", text: "Your objectives. Click the circle to check one off, the arrow to see its sub-tasks, or the title for its details and links."),
                .init(lead: "Live Work and calendar", text: "Live Work lists what agents are doing now and have finished today. The calendar icon at the top shows a month of settled Spaces."),
            ]
        ),
        HelpWizardStep(
            id: .stats,
            title: "Live stats and Rollover",
            summary: "See your Macs, your quota and your tokens, the units of AI use. When an agent's context, its working memory, fills up, Rollover starts a fresh agent.",
            tips: [
                .init(lead: "Stats in the top bar", text: "The middle shows a dot for each Mac, the quota left and a 7-day token chart. Click any for details, and the chart for 30 days."),
                .init(lead: "What changes", text: "A fresh agent takes over from a short handover note. The old agent's tab closes, and the Space keeps its name and place."),
                .init(lead: "When Desk offers it", text: "When the context is half full or after an idle hour, Roll Over shows at the top of the Space. Desk always asks first."),
                .init(lead: "Start it yourself", text: "Use the ... button of the open Space and choose Roll Over Lead. The lead is the agent that leads the Space."),
            ]
        ),
        HelpWizardStep(
            id: .roadmap,
            title: "Roadmap and Linear",
            summary: "The Roadmap shows your projects from Linear, a separate planning service, as lanes of milestones and issues. Desk has no Linear sign-in or setting.",
            tips: [
                .init(lead: "Open the Roadmap", text: "Roadmap is in the top bar, or press ⌘⇧R. My Work and All Linear choose whose work is shown."),
                .init(lead: "Create a Linear key", text: "In Linear's own settings, create a personal API key, a password for programs. It stays with Desk Server, the program Desk talks to."),
                .init(lead: "Add the Keychain item", text: "In Keychain Access on the Desk Server Mac, add a password item named linear-api-key. The account is your Mac user name in lowercase."),
                .init(lead: "Refresh and filter", text: "Refresh the Roadmap in Desk. Then filter by Active, All or Completed, and select an item for details and Open in Linear."),
            ]
        ),
        HelpWizardStep(
            id: .files,
            title: "File Map",
            summary: "File Map, in the top bar or with ⌘⇧F, shows the files from every project on one map. HTML pages, Markdown files and images open in a preview inside Desk.",
            tips: [
                .init(lead: "Index and search", text: "The Index button opens the same files as a list, beside the map. The Search files field searches both."),
                .init(lead: "Point At", text: "In an image preview, press Point At, draw a box, add a note, and choose Add to Message. The agent knows which part you mean."),
                .init(lead: "Arrange the map", text: "Each project is a sheet with files sorted into categories. Edit lets you move files on the map and create projects and categories."),
                .init(lead: "Only the map changes", text: "Edit changes the map on this device only. Your real files are never moved, renamed or deleted."),
            ]
        ),
        HelpWizardStep(
            id: .settings,
            title: "Settings",
            summary: "Pick a theme, Studio Dark or Warm Light, and turn features on or off. Open Settings with ⌘, or the gear at the bottom of the left sidebar.",
            tips: [
                .init(lead: "Live Voice", text: "Press ⌘⇧V to talk to a Space's agent. Switch on Quiet Standby in Settings to send no sound in a call while nobody speaks close by."),
                .init(lead: "Alerts follow you", text: "Your iPhone stays quiet while you use the Mac, and rings when you leave it."),
                .init(lead: "Also in Settings", text: "Turn on Agent Memory to search past agent sessions. Full Changelog lists what changed in every version."),
                .init(lead: "Keyboard shortcuts", text: "Quick Jump, ⌘K, goes straight to any Space. The full list of shortcuts is at the end of Settings."),
                .init(lead: "Open the tour again", text: "Click the ? button in the top bar, or Replay Help Tour in Settings. The tour starts at the first step."),
            ]
        ),
    ]

    private static let phone: [HelpWizardStep] = [
        HelpWizardStep(
            id: .spaces,
            title: "Spaces in the menu",
            summary: "Every project is a Space, with an agent that leads the work. The button with three lines at the top left opens the menu, where Spaces is the first tab.",
            tips: [
                .init(lead: "How the list is sorted", text: "The inbox sorts itself: Pinned, Needs You, your groups, Working, Settled. Needs You waits for you, and Working has busy agents."),
                .init(lead: "Settle a Space", text: "Tap Finished, Paused or Dropped under a Space, or Settle in its ... button. It leaves the inbox, but its agent is not stopped."),
                .init(lead: "Inbox or flat list", text: "Tap the list button at the top to switch between the inbox and one flat list of all Spaces."),
                .init(lead: "Pin and group", text: "Tap New Group to make and name a group. Pin and Move to Group are in the ... button of a Space's row."),
            ]
        ),
        HelpWizardStep(
            id: .feed,
            title: "Feed and Terminal",
            summary: "Feed is the readable view of an agent: messages, what it did, tables and links. Terminal is its real terminal, live, and you can type into it.",
            tips: [
                .init(lead: "Switch views", text: "Tap Feed or Terminal at the top of a Space. Both show the same agent."),
                .init(lead: "Nothing is lost", text: "Switching keeps your place in the Feed and any message you have not sent yet."),
                .init(lead: "Project codes", text: "Tap a project code in the Feed, for example JND-143. Desk puts it in the message field, ready for your reply."),
                .init(lead: "Links open in Desk", text: "Tap a link to an HTML page, Markdown file or image. It opens full screen inside Desk."),
            ]
        ),
        HelpWizardStep(
            id: .agenda,
            title: "The Agenda",
            summary: "The Agenda holds what waits for you, your plan for today, and what runs now. Open it with the checklist button at the top.",
            tips: [
                .init(lead: "Needs You", text: "Permission requests stand here word for word. Choose Allow or Deny for each one."),
                .init(lead: "Approvals", text: "Also in Needs You: commands an agent wants to run. Each waits for your yes, with its own Approve and Dismiss buttons."),
                .init(lead: "Decision cards", text: "A decision card is a question from an agent. Open it, then use Send to Agent to comment or Answer with This to decide."),
                .init(lead: "Today", text: "Your objectives. Tap the circle to check one off, the arrow to see its sub-tasks, or the title for its details and links."),
                .init(lead: "Live Work and Calendar", text: "Live Work lists what agents are doing now and have finished today. The Calendar button shows a month of settled Spaces."),
            ]
        ),
        HelpWizardStep(
            id: .stats,
            title: "Live stats and Rollover",
            summary: "See your Macs, your quota and your tokens, the units of AI use. When an agent's context, its working memory, fills up, Rollover starts a fresh agent.",
            tips: [
                .init(lead: "Stats under Fleet", text: "Fleet, the last tab of the menu, is all your Macs together. It shows each Mac, the quotas and the daily tokens."),
                .init(lead: "What changes", text: "A fresh agent takes over from a short handover note. The old agent's tab closes, and the Space keeps its name and place."),
                .init(lead: "When Desk offers it", text: "When the context is half full or after an idle hour, Roll Over shows in a strip under the top of the screen. Desk always asks first."),
                .init(lead: "Start it yourself", text: "Use the ... button of the open Space and choose Roll Over Lead. The lead is the agent that leads the Space."),
            ]
        ),
        HelpWizardStep(
            id: .roadmap,
            title: "Roadmap and Linear",
            summary: "The Roadmap shows your projects from Linear, a separate planning service, as lanes of milestones and issues. Desk has no Linear sign-in or setting.",
            tips: [
                .init(lead: "Open the Roadmap", text: "Roadmap is a tab of the menu. My Work and All Linear choose whose work is shown."),
                .init(lead: "Create a Linear key", text: "In Linear's own settings, create a personal API key, a password for programs. It stays with Desk Server, the program Desk talks to."),
                .init(lead: "Add the Keychain item", text: "In Keychain Access on the Desk Server Mac, add a password item named linear-api-key. The account is your Mac user name in lowercase."),
                .init(lead: "Refresh and filter", text: "Refresh the Roadmap in Desk. Then filter by Active, All or Completed, and select an item for details and Open in Linear."),
            ]
        ),
        HelpWizardStep(
            id: .files,
            title: "File Map",
            summary: "File Map, a tab of the menu, shows the files from every project on one map. HTML pages, Markdown files and images open in a preview inside Desk.",
            tips: [
                .init(lead: "Index and search", text: "The Index button opens the same files as a list, over the map. The Search files field searches both."),
                .init(lead: "Point At", text: "In an image preview, press Point At, draw a box, add a note, and choose Add to Message. The agent knows which part you mean."),
                .init(lead: "Arrange the map", text: "Each project is a sheet with files sorted into categories. Edit lets you move files on the map and create projects and categories."),
                .init(lead: "Only the map changes", text: "Edit changes the map on this device only. Your real files are never moved, renamed or deleted."),
            ]
        ),
        HelpWizardStep(
            id: .settings,
            title: "Settings & Pairing",
            summary: "Pick a theme, Studio Dark or Warm Light, and turn features on or off. Settings & Pairing is at the bottom of the menu.",
            tips: [
                .init(lead: "Live Voice", text: "Talk to the agent of a Space. Switch on Quiet Standby in Settings & Pairing to send no sound in a call while nobody speaks close by."),
                .init(lead: "Alerts follow you", text: "This iPhone stays quiet while you use your Mac, and rings when you leave the Mac."),
                .init(lead: "Agent Memory", text: "Agent Memory searches past agent sessions. It is off by default, so turn it on in Settings & Pairing."),
                .init(lead: "Full Changelog", text: "Full Changelog lists what changed in every version. Find it in Settings & Pairing."),
                .init(lead: "Open the tour again", text: "Tap the ? button in the top bar, or Replay Help Tour in Settings & Pairing. The tour starts at the first step."),
            ]
        ),
    ]
}
