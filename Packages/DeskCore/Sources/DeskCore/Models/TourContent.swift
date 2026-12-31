import Foundation

/// The words of the guided tour (JND-220), written by Claude Fable 5.2 High and kept word for word (JND-178).
/// The Mac and the iPhone have texts of their own, because their controls differ. Only the Mac has tasks.
public enum TourContent {
    public static func stops(for platform: TourPlatform) -> [TourStop] {
        switch platform {
        case .mac: mac
        case .phone: phone
        }
    }

    private static let mac: [TourStop] = [
        TourStop(
            id: .spaces,
            title: "Spaces in the sidebar",
            body: "Every project is a Space, with an agent, an AI program, that leads the work. The sidebar on the left lists your Spaces, with the ones that wait for you near the top.",
            tips: [
                .init(lead: "How the list is sorted", text: "The inbox sorts itself: Pinned, Needs You, your groups, Working, Settled. Needs You waits for you, and Working has busy agents."),
                .init(lead: "Settle a Space", text: "Point at a Space and click a round icon: Finished, Paused or Dropped. It leaves the inbox, but its agent is not stopped."),
                .init(lead: "Inbox or flat list", text: "Click the list button at the top to switch between the inbox and one flat list of all Spaces."),
                .init(lead: "Pin and group", text: "Right-click a Space and choose Pin to keep it on top. The folder icon with a plus makes a new group. Name it, then drag Spaces onto it."),
            ]
        ),
        TourStop(
            id: .resize,
            title: "Resize the sidebars",
            body: "Drag this edge to make the sidebar wider or narrower. Double-click it to go back to the normal width. The Agenda, the sidebar on the right, has the same edge.",
            task: .init(
                .resizedSidebar,
                prompt: "Drag the edge to the left or to the right.",
                done: "The sidebar has its new width."
            ),
            tips: [
                .init(lead: "Hide a sidebar", text: "A button at the left of the top bar hides and shows the Spaces sidebar. One at the right does the same for the Agenda."),
                .init(lead: "More room for a preview", text: "In Settings, Auto-Hide Sidebars on File Preview hides open sidebars while a preview is open and brings them back after."),
            ]
        ),
        TourStop(
            id: .newSpace,
            title: "Start a new Space",
            body: "The plus opens the New Space window, also with ⌘N. The terminal icon beside it opens a plain terminal: a window for typed commands on your Mac, with no agent.",
            task: .init(
                .openedNewSpace,
                prompt: "Click the plus to open the New Space window, then click Cancel.",
                done: "A Space is created only when you choose Create Space."
            ),
            tips: [
                .init(lead: "What to fill in", text: "Type a label, for example WEB APP, and pick the AI model of the lead agent. The folder and the kickoff brief are optional."),
                .init(lead: "A plain terminal", text: "The terminal icon, or ⌘⇧T, opens a plain terminal in your home folder. No agent runs in it."),
                .init(lead: "Rename or retire", text: "Right-click a Space to rename or retire it. Retire Space ends its agents and closes it. Desk asks before it stops active work."),
            ]
        ),
        TourStop(
            id: .feed,
            title: "Feed and Terminal",
            body: "Feed is the readable view of an agent: messages, what it did, tables and links. Terminal is the text window the agent works in, live, and you can type into it.",
            tips: [
                .init(lead: "Switch views", text: "Click Feed or Terminal at the top of a Space, or press ⌘⌥1 or ⌘⌥2. Desk keeps your place in the Feed and any unsent message."),
                .init(lead: "Project codes", text: "Click a project code in the Feed, for example JND-143. Desk puts it in the message field, ready for your reply."),
                .init(lead: "Drop files on the Feed", text: "Drop files anywhere on the Feed. Desk adds the path, or location, of each file to your message and does not copy or upload it."),
                .init(lead: "Links open in Desk", text: "Click a link to an HTML page, Markdown file or image. It opens inside Desk, beside the Feed."),
            ]
        ),
        TourStop(
            id: .voice,
            title: "Talk to the agent",
            body: "This button starts Live Voice, a voice call with the Space's agent. So does ⌘⇧V. The agent must run on Gemini, Google's AI. When you type, it turns into a send button.",
            tips: [
                .init(lead: "Needs a Gemini agent", text: "Live Voice works when the Space's agent runs on Gemini, Google's AI. With other agents the button shows a crossed-out microphone."),
                .init(lead: "Quiet Standby", text: "Switch on Quiet Standby in Settings to send no sound in a call while nobody speaks close by."),
                .init(lead: "Type during a call", text: "You can still type and send a message during a call. To hang up, press ⌘⇧V again."),
                .init(lead: "Microphone access", text: "Live Voice needs the microphone. Allow Desk in System Settings, under Privacy & Security, then Microphone."),
            ]
        ),
        TourStop(
            id: .agenda,
            title: "The Agenda",
            body: "The right sidebar is the Agenda. Needs You holds what waits for your answer. Today holds your objectives. Live Work lists what agents are doing now and finished today.",
            tips: [
                .init(lead: "Needs You", text: "Permission requests stand here word for word, with Allow and Deny. A long one has Review in place of Allow, so you read it all."),
                .init(lead: "Approvals", text: "Also in Needs You: commands an agent wants to run. Each waits for your yes, with its own Approve and Dismiss buttons."),
                .init(lead: "Decision cards", text: "A decision card is a question from an agent. Open it, then use Send to Agent to comment or Answer with This to decide."),
                .init(lead: "Today and the calendar", text: "Click the circle to check one off, the arrow for sub-tasks, the title for details. The calendar icon shows a month of settled Spaces."),
            ]
        ),
        TourStop(
            id: .stats,
            title: "Live stats",
            body: "These pills show a dot for each Mac, the quota left, which is the AI use your plans still allow, and a 7-day chart of tokens, the units of AI use.",
            task: .init(
                .openedStats,
                prompt: "Click one of the pills. A small window opens. Click anywhere outside it to close it.",
                done: "Each pill has its own details. The token chart also shows the last 30 days."
            ),
            tips: [
                .init(lead: "Rollover", text: "When an agent's context, its working memory, fills up, Rollover starts a fresh agent. It takes over from a short handover note."),
                .init(lead: "What changes", text: "The old agent's tab closes, and the Space keeps its name and place."),
                .init(lead: "When Desk offers it", text: "When the context is half full or after an idle hour, Roll Over shows at the top of the Space. Desk always asks first."),
                .init(lead: "Start it yourself", text: "Use the ... button of the open Space and choose Roll Over Lead. The lead is the agent that leads the Space."),
            ]
        ),
        TourStop(
            id: .roadmap,
            title: "Roadmap and Linear",
            body: "The Roadmap shows your projects from Linear, a separate planning service, as lanes of milestones and issues. It is optional. Desk has no Linear sign-in or setting.",
            tips: [
                .init(lead: "Open the Roadmap", text: "Roadmap is in the top bar, or press ⌘⇧R. My Work and All Linear choose whose work is shown."),
                .init(lead: "Create a Linear key", text: "In Linear's own settings, create a personal API key, a password for programs. It stays with Desk Server, the program Desk talks to."),
                .init(lead: "Add the Keychain item", text: "In Keychain Access on the Desk Server Mac, add a password item named linear-api-key. The account is your Mac user name in lowercase."),
                .init(lead: "Refresh and filter", text: "Refresh the Roadmap in Desk. Then filter by Active, All or Completed, and select an item for details and Open in Linear."),
            ]
        ),
        TourStop(
            id: .fileMap,
            title: "File Map",
            body: "File Map, in the top bar or with ⌘⇧F, shows the files from every project on one map. HTML pages, Markdown files and images open in a preview inside Desk.",
            task: .init(
                .openedFileMap,
                prompt: "Click File Map in the top bar.",
                done: "This is the File Map. Next takes you back to where you were."
            ),
            tips: [
                .init(lead: "Index and search", text: "The Index button opens the same files as a list, beside the map. The Search files field searches both."),
                .init(lead: "Point At", text: "In an image preview, press Point At, draw a box, add a note, and choose Add to Message. The agent knows which part you mean."),
                .init(lead: "Arrange the map", text: "Each project is a sheet with files sorted into categories. Edit lets you move files on the map and create projects and categories."),
                .init(lead: "Only the map changes", text: "Edit changes the map on this device only. Your real files are never moved, renamed or deleted."),
            ]
        ),
        TourStop(
            id: .appearance,
            title: "Dark or light",
            body: "This button switches Desk between its two looks, Studio Dark and Warm Light. ⌘⇧A does the same.",
            task: .init(
                .changedAppearance,
                prompt: "Click the button to change the look. Click it again to go back.",
                done: "Desk has two looks. This button switches between them at any time."
            )
        ),
        TourStop(
            id: .settings,
            title: "Settings",
            body: "Open Settings with ⌘, or with this gear. There you turn features on or off, set up alerts and check for updates.",
            task: .init(
                .openedSettings,
                prompt: "Click the gear to open Settings, then click Done.",
                done: "That is Settings. The gear opens it at any time."
            ),
            tips: [
                .init(lead: "Alerts follow you", text: "Your iPhone stays quiet while you use the Mac, and rings when you leave it."),
                .init(lead: "Agent Memory and changelog", text: "To search past agent sessions, turn on Keep Agent History in Search History & Storage. Full Changelog lists every version's changes."),
                .init(lead: "Keyboard shortcuts", text: "Quick Jump, ⌘K, goes straight to any Space. More shortcuts are listed at the end of Settings."),
                .init(lead: "Open the tour again", text: "Click the ? button in the top bar to go on where you stopped. To start at the first step, choose Take the guided tour in Settings."),
            ]
        ),
        TourStop(
            id: .finish,
            title: "You know your way around",
            body: "Open a Space and tell its agent what you want done, or click the plus to start a new one. The ? button in the top bar opens this tour again."
        ),
    ]

    private static let phone: [TourStop] = [
        TourStop(
            id: .spaces,
            title: "Spaces in the menu",
            body: "Every project is a Space, with an agent, an AI program, that leads the work. The button with three lines at the top left opens the menu, where Spaces is the first tab.",
            tips: [
                .init(lead: "How the list is sorted", text: "The inbox sorts itself: Pinned, Needs You, your groups, Working, Settled. Needs You waits for you, and Working has busy agents."),
                .init(lead: "Settle a Space", text: "Tap Finished, Paused or Dropped under a Space, or Settle in its ... button. It leaves the inbox, but its agent is not stopped."),
                .init(lead: "Inbox or flat list", text: "Tap the list button at the top to switch between the inbox and one flat list of all Spaces."),
                .init(lead: "Pin and group", text: "Tap the folder icon with a plus at the top to make and name a group. Pin and Move to Group are in the ... button of a Space's row."),
            ]
        ),
        TourStop(
            id: .feed,
            title: "Feed and Terminal",
            body: "Feed is the readable view of an agent: messages, what it did, tables and links. Terminal is the text window the agent works in, live, and you can type into it.",
            tips: [
                .init(lead: "Switch views", text: "Tap Feed or Terminal at the top of a Space. Both show the same agent."),
                .init(lead: "Nothing is lost", text: "Switching keeps your place in the Feed and any message you have not sent yet."),
                .init(lead: "Project codes", text: "Tap a project code in the Feed, for example JND-143. Desk puts it in the message field, ready for your reply."),
                .init(lead: "Links open in Desk", text: "Tap a link to an HTML page, Markdown file or image. It opens full screen inside Desk."),
            ]
        ),
        TourStop(
            id: .voice,
            title: "Talk to the agent",
            body: "The microphone button starts Live Voice, a voice call with the Space's agent. The agent must run on Gemini, Google's AI. When you type, it turns into a send button.",
            tips: [
                .init(lead: "Needs a Gemini agent", text: "Live Voice works when the Space's agent runs on Gemini, Google's AI. With other agents the button shows a crossed-out microphone."),
                .init(lead: "Quiet Standby", text: "Switch on Quiet Standby in Settings & Pairing to send no sound in a call while nobody speaks close by."),
                .init(lead: "Type during a call", text: "You can still type and send a message during a call. The call goes on."),
                .init(lead: "Microphone access", text: "Live Voice needs the microphone. Allow it in the iPhone's Settings app, under Desk."),
            ]
        ),
        TourStop(
            id: .agenda,
            title: "The Agenda",
            body: "The checklist button opens the Agenda. Needs You holds what waits for you. Today holds your objectives. Live Work lists what agents are doing now and finished today.",
            tips: [
                .init(lead: "Needs You", text: "Tap a permission request to read it word for word. Then choose Allow or Deny."),
                .init(lead: "Approvals", text: "Also in Needs You: commands an agent wants to run. Each waits for your yes, with its own Approve and Dismiss buttons."),
                .init(lead: "Decision cards", text: "A decision card is a question from an agent. Open it, then use Send to Agent to comment or Answer with This to decide."),
                .init(lead: "Today and the calendar", text: "Tap the circle to check one off, the arrow for sub-tasks, the title for details. The calendar icon shows a month of settled Spaces."),
            ]
        ),
        TourStop(
            id: .stats,
            title: "Live stats",
            body: "Fleet, the last tab of the menu, shows each of your Macs, the quotas, which are the AI use your plans still allow, and the daily tokens, the units of AI use.",
            tips: [
                .init(lead: "Rollover", text: "When an agent's context, its working memory, fills up, Rollover starts a fresh agent. It takes over from a short handover note."),
                .init(lead: "What changes", text: "The old agent's tab closes, and the Space keeps its name and place."),
                .init(lead: "When Desk offers it", text: "When the context is half full or after an idle hour, Roll Over shows in a strip under the top of the screen. Desk always asks first."),
                .init(lead: "Start it yourself", text: "Use the ... button of the open Space and choose Roll Over Lead. The lead is the agent that leads the Space."),
            ]
        ),
        TourStop(
            id: .roadmap,
            title: "Roadmap and Linear",
            body: "Roadmap, in the menu, shows projects from Linear, a separate planning service, as lanes of milestones and issues. It is optional. Desk has no Linear sign-in or setting.",
            tips: [
                .init(lead: "Open the Roadmap", text: "Roadmap is a tab of the menu. My Work and All Linear choose whose work is shown."),
                .init(lead: "Create a Linear key", text: "In Linear's own settings, create a personal API key, a password for programs. It stays with Desk Server, the program Desk talks to."),
                .init(lead: "Add the Keychain item", text: "In Keychain Access on the Desk Server Mac, add a password item named linear-api-key. The account is your Mac user name in lowercase."),
                .init(lead: "Refresh and filter", text: "Refresh the Roadmap in Desk. Then filter by Active, All or Completed, and select an item for details and Open in Linear."),
            ]
        ),
        TourStop(
            id: .fileMap,
            title: "File Map",
            body: "File Map, a tab of the menu, shows the files from every project on one map. HTML pages, Markdown files and images open in a preview inside Desk.",
            tips: [
                .init(lead: "Index and search", text: "The list icon opens the Index: the same files as a list, over the map. The Search files field searches both."),
                .init(lead: "Point At", text: "In an image preview, press Point At, draw a box, add a note, and choose Add to Message. The agent knows which part you mean."),
                .init(lead: "Arrange the map", text: "Each project is a sheet of files in categories. Tap the pencil icon, Edit, to move files on the map and create projects and categories."),
                .init(lead: "Only the map changes", text: "Edit changes the map on this device only. Your real files are never moved, renamed or deleted."),
            ]
        ),
        TourStop(
            id: .settings,
            title: "Settings & Pairing",
            body: "Pick a theme, Studio Dark or Warm Light, and turn features on or off. Settings & Pairing is at the bottom of the menu.",
            tips: [
                .init(lead: "Alerts follow you", text: "This iPhone stays quiet while you use your Mac, and rings when you leave the Mac."),
                .init(lead: "Agent Memory", text: "Agent Memory searches past agent sessions. It is off by default. To turn it on, tap Search History & Storage, then Keep Agent History."),
                .init(lead: "Full Changelog", text: "Full Changelog lists what changed in every version. Find it in Settings & Pairing."),
                .init(lead: "Open the tour again", text: "Tap the ? button to go on where you stopped. To start at the first step, tap Take the guided tour in Settings & Pairing."),
            ]
        ),
        TourStop(
            id: .finish,
            title: "You know your way around",
            body: "Open a Space and write or talk to its agent. The ? button in the top bar opens this tour again."
        ),
    ]
}
