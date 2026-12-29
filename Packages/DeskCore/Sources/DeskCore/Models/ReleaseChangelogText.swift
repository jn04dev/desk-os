// Generated from CHANGELOG.md by `python3 scripts/release_notes.py sync`. Do not edit.

extension ReleaseChangelogCatalog {
    static let markdown = ##"""
# Changelog

What changed in each release of Desk for Mac and iPhone, newest first.

After an edit, run `python3 scripts/release_notes.py sync`, which copies this file into the apps.

## 1.6.0

### New Features

- Inbox sidebar: Spaces are sorted into Pinned, Needs You and Working. A Flat List switch brings back the single list.
- Settle a Space as Finished, Paused or Dropped with one tap. Its agent is not touched, and the Space comes back by itself.
- Calendar: a month view of settled Spaces in the agenda, with a jump to each one.
- Sidebar groups: drag Spaces into groups that you name. A Space that waits for you still shows under Needs You.
- Needs You panel on the Mac: floats over other apps while Desk is in the background, and never takes the keyboard.
- Decision cards show checked facts and what changed since you last looked. You can write to the agent without deciding yet, and Mac and iPhone share the draft.
- Approvals in the agenda: commands that wait for your approval, each with its own Approve and Dismiss buttons.
- File Map: the Files page is now a map of every project, with an Index that you can search beside it. Changes to the map never change a file.
- Tables can be copied or shared as a PNG picture.
- Alerts that follow you: the iPhone stays quiet while you use the Mac, and rings when you leave it.
- Needs You widget for the iPhone Home Screen and Lock Screen. The text of private Spaces never reaches it.
- Quiet Standby: during a Live Voice call, Desk sends no microphone sound until somebody speaks close by. Off by default.
- Point At: draw a box on an image in the preview and add the file, the place and a note to your message.
- Agent Memory: search past agent sessions and set storage limits in Settings. Off by default.
- Full Changelog: read what changed in every version, in Settings on Mac and iPhone.

### Bug Fixes

- The Mac Feed no longer flashes older messages for a moment and jumps back.
- Permission requests in the agenda are shown word for word, so a table or a link can no longer hide part of a request.
- Long permission requests in the Mac agenda show Review in place of Allow, so you see the whole request first.
- HTML previews load responsive images and images that a page adds by script.
- Agent Memory leaves out Codex sessions that changed files in private folders.
- Unpair erases the sign-ins on the device at once, also while the iPhone switches hosts.
- Confirm cards for Live Voice tasks show the whole text, and wait their turn in place of replacing each other.

### Improvements

- The Mac update window is larger and lists the changes by category.
- Tables show as real tables in the agenda, the Decision Queue, the Roadmap, bookmarks and the artifact viewers.
- Tables keep line breaks in their cells, have clearer headers and rows, and scroll sideways when they are wide.
- A short "Copied" sign confirms a copy on Mac and iPhone.
- An alert goes away on every device where Desk runs once its question is answered.

## 1.5.7 (2026-12-27)

### New Features

- Live Voice calls carry on when the iPhone moves between Wi-Fi and the mobile network.
- Voice and Speaking Rate pickers for Gemini Live, when the server offers them.
- Companion Host on iPhone: pair a second host, and Desk moves to it when the first one stops answering.
- Progress pill under the Space title on iPhone, for work that Live Voice handed over.
- Krisp settings on the Mac: keep Krisp from recording Desk.

### Bug Fixes

- Old private messages no longer turn off Live Voice in a public Space.
- Apple voice processing stays off on the Mac while Krisp is the microphone.

### Improvements

- The iPhone message field is a native text view, which keeps dictation and input methods intact while you type.
- A locked microphone says why Live Voice is off in a private Space.

## 1.5.6 (2026-12-26)

### New Features

- Markdown tables show as native tables on Mac and iPhone, also while a reply is still arriving.
- Token usage in the Mac header opens a chart of the last 7 days, which expands to 30.

### Improvements

- Very large tables load only the rows near the visible part, which saves a lot of memory.

## 1.5.5 (2026-12-25)

### New Features

- Live Work in the agenda: what is in motion now and what finished today.
- Files is a page of its own, with the files of every project, search and pins.
- Drag a link out of the Mac Feed, or drop files anywhere on it to add their paths to your message.
- Click a reference code in the Feed to start a reply about it.

### Bug Fixes

- A mute tapped while a Live Voice call connects is kept.
- The agenda shows the reason the server gives when an action fails.
- Open questions get a reply field in place of Allow and Deny.
- Live Voice errors on the Mac are always shown, and an outdated Gemini Space can be refreshed with one tap.

## 1.5.4 (2026-12-24)

### New Features

- Auto-Hide Sidebars on File Preview: a Mac setting that makes room when a file opens beside the Feed.

### Bug Fixes

- Content of private Spaces is cleared from memory as soon as Desk locks.
- The connection renews an expired session by itself, without a new pairing.
- The Mac Feed is drawn again when a Space goes away and comes back.

### Improvements

- Both Mac sidebars slide in step with the Feed.
- Feed updates send far less data, and the Roadmap answers taps faster.
- Desk reconnects at once after a dropped connection, a wake or a network change.
- An answered approval card goes away on tap.

## 1.5.3 (2026-12-21)

### Bug Fixes

- Links to HTML and Markdown files in the Feed open inside Desk again, on Mac and iPhone.
- Feed text no longer overlaps when the Mac agenda sidebar closes.

## 1.5.2 (2026-12-21)

### New Features

- Select words and sentences in the Feed. On the Mac, a selection is copied when you release the mouse.

### Improvements

- Live Voice explains problems in plain words, and offers a Space that works with one tap.
- Larger Live Voice controls with clear labels.

## 1.5.1 (2026-12-18)

### New Features

- One taller Mac header with each Mac mini, quotas and 7-day token use.
- Agenda items open a detail window with links and actions.
- Agenda button in the top bar of the iPhone.

### Improvements

- Mac sidebars open and close smoothly, without laying out the Feed again.
- The Mac sidebar on the right shows only the agenda.
- Jump to Latest is always there on iPhone when you have scrolled up.

## 1.5.0 (2026-12-18)

### New Features

- Status strip in the Mac header: Mac minis, providers and a 7-day token chart.
- Agenda sidebar on the Mac that folds away, with approvals that you can undo.

## 1.4.10 (2026-12-18)

### Bug Fixes

- The Feed keeps your place on iPhone when you read back while a reply arrives.
- The Mac Feed keeps its place when a file preview opens beside it.

### Improvements

- Much lower processor use on the Mac while agents work.
- Animations pause in Low Power Mode.

## 1.4.9 (2026-12-17)

### Improvements

- Long replies are drawn much faster while they arrive.
- Smooth 120 Hz scrolling on iPhones that support it.
- Desk uses less processor time when it is idle or hidden.
- Live Voice audio no longer waits for the screen.

## 1.4.8 (2026-12-15)

### Bug Fixes

- The Mac Feed no longer goes blank while an agent uses tools.

## 1.4.7 (2026-12-15)

### New Features

- Live Voice uses the Mac's own audio when Desk Server runs on the same Mac.

## 1.4.6 (2026-12-15)

### New Features

- The Mac app finds signed updates on GitHub too, also before pairing or while Desk Server is offline.

## 1.4.5 (2026-12-14)

### Bug Fixes

- The Feed no longer jitters while you scroll.
- Sign-ins that an older version saved are moved over safely.

### Improvements

- Streaming replies send far less data.
- Recently opened Spaces keep their Feed, so going back to one is quicker.
- The terminal is drawn without holding up the rest of the app.

## 1.4.4 (2026-12-11)

### Bug Fixes

- The Feed follows new messages reliably.
- The iPhone Feed no longer jumps after you unlock the phone.

### Improvements

- Desk uses much less network data for Spaces, Feeds, the terminal, the Roadmap and Live Voice.
- Large media files stream in the preview.

## 1.4.3 (2026-12-08)

### New Features

- First public release of Desk for Mac and iPhone.
- Type or paste text during a Live Voice call.
- Voice Isolation picker for the microphone.
- Speaker Gate: Live Voice answers only to the enrolled voice, which you record in five short steps.

### Bug Fixes

- Live Voice on iPhone recovers when iOS resets its audio.

"""##
}
