// Generated from CHANGELOG.md by `python3 scripts/release_notes.py sync`. Do not edit.

extension ReleaseChangelogCatalog {
    static let markdown = ##"""
# Changelog

What changed in each release of Desk for Mac and iPhone, newest first.

After an edit, run `python3 scripts/release_notes.py sync`, which copies this file into the apps.

## 1.6.3

### New Features
**Draft Message Cards**
- An agent's draft message now shows as its own card.
- The card is for messages you send elsewhere, like WhatsApp.
- The card names the recipient when the agent gives one.
- The card's Copy button gives plain text without formatting marks.
- Paragraphs, line breaks and bullets stay when you copy.
- The card shows exactly what Copy copies.

**Guided Tour**
- A guided tour replaces the seven-page Help Tour.
- The tour points at the real controls one by one.
- You can skip any step of the tour.
- The tour starts by itself only for new users.
- After an update, start the tour with the ? button.
- You can also choose Take the guided tour in Settings.
- On Mac, you do some steps yourself and Desk notices.
- Mac steps include resizing a sidebar and opening New Space.

**Mac Setup**
- A new Mac gets a window titled Set up Desk.
- Mac setup starts with Check this Mac and Your agents.
- Mac setup ends with How you work in Desk.
- After Mac setup, the guided tour starts.
- Mac setup checks Claude Code, Codex and Antigravity.
- Mac setup shows which agents are installed and signed in.
- Mac setup offers one command to fix each agent.
- Mac setup never opens files with passwords or keys.
- The menu item Run Setup & Tour reopens Mac setup.
- The Mac Settings button Run Setup & Tour reopens setup.

**Text Size**
- On Mac, Settings > Appearance adds Spaces Sidebar Text Size.
- On Mac, Settings > Appearance adds Agenda Sidebar Text Size.
- On iPhone, Settings > Appearance adds Spaces List Text Size.
- On iPhone, Settings > Appearance adds Agenda Text Size.
- Choose Default, Medium, Large or Extra Large.
- Default looks exactly as before.
- You set the two sizes separately, for that device only.

### Bug Fixes
**Pairing**
- Unpairing while viewing the Companion clears its iPhone widget summary.
- Unpairing while viewing the Companion clears its alerts on iPhone.
- A lost main pairing clears the Companion's iPhone widget summary.
- A lost main pairing clears the Companion's alerts on iPhone.

### Improvements
**Quotes**
- Longer quotes now have a Copy button.
- Copy appears at two lines or about 120 characters.
- A quote's Copy button copies it without formatting marks.
- A thin outline around quotes replaces the amber left stripe.

**Permission Requests**
- With larger text, long requests on Mac may offer Review.
- The Mac sidebar offers Allow only for fully readable requests.

## 1.6.2

### New Features
**Terminals**
- Desk now has plain terminals, shells without an AI agent.
- New Space now asks for an agent or a terminal.
- New Terminal opens a plain terminal at once.
- Paired devices can type and paste into plain terminals.
- A paste keeps its line breaks.
- The Desk Space and replaced agents can only be watched.
- Plain terminals need an up-to-date Desk Server on the Mac.
- The iPhone terminal bar starts with a one-tap Paste button.
- The iPhone terminal bar adds Control D and Control Z.

**Biometric Unlock**
- Require Biometric Unlock for Remote Shell is a new setting.
- The biometric check is off by default.
- When on, paired devices need Face ID or Touch ID.
- The check covers opening plain terminals and typing into them.
- The Mac that runs Desk Server never needs the check.
- Devices paired before this release must pair again to unlock.

**Desk Server**
- On Apple silicon Macs, Desk brings its own Desk Server.
- A new Apple silicon Mac needs no separate server install.
- On a new Mac, choose Local Mac and connect.
- Desk uses an existing Desk Server as it is.
- Desk never stops or replaces an existing Desk Server.
- On Apple silicon, Desk also brings Herdr to run agents.
- Only the built-in Desk Server uses the built-in Herdr.

**Setup**
- The first screen can check what this Mac needs.
- The Desk menu can check what this Mac needs too.
- Mac Settings and the setup check report on built-in Herdr.
- Mac Settings shows every line an agent hook would change.
- Agent hooks, which report status, install only after a click.

**Quitting**
- Quitting Desk on Mac reminds you that agents keep running.
- On Mac, Quit and Stop All Agents stops agents too.

**Files & Previews**
- Mac HTML previews get a device switcher under the header.
- The preview switcher offers Full, MacBook, iPhone and Pro Max.
- The preview switcher also offers Duo / Tablet.
- A button in the preview switcher turns the device.
- The preview uses the exact device size, scaled to fit.
- A new Mac HTML preview starts in Full.

**Help Tour**
- A seven-step Help Tour opens once by itself.
- The ? button opens the Help Tour again.
- Replay Help Tour in Settings also opens the tour.

### Bug Fixes
**Terminals**
- Watching a terminal no longer resizes it.
- You only watch a terminal until you press into it.
- Leaving a terminal gives its size back.

**Files & Previews**
- File Map recovers when a load fails or times out.

### Improvements
**Agenda**
- The Agenda now has Needs You, Today and Live Work.
- Approvals moved into Needs You.
- Today holds objectives with sub-tasks.
- Today also has a closed drawer for later.
- Live Work shows only while there is work.
- Needs You counts permissions, open decisions and approvals.
- Needs You never counts a task.

**Spaces & Sidebar**
- On Mac, drag to resize the Spaces and Agenda sidebars.
- Double-click a sidebar edge on Mac for the default width.

**Files & Previews**
- Files is now called File Map.
- File Map opens on readable projects, not tiny dots.
- Roadmap and File Map open from Full Width file previews.
- On Mac, scrolling zooms File Map and dragging moves it.

**Live Voice**
- A banner shows when a Gemini update blocks Live Voice.
- The Live Voice banner asks for a session refresh.

**Updates**
- The larger Mac update window groups changes by area.
- The Mac Settings Changelog follows Desk's light or dark theme.

## 1.6.1

### New Features
**Spaces & Sidebar**
- Drag the Spaces and Agenda sidebar edges to resize.

**Help & Getting Started**
- Seven-step Help Tour on Mac and iPhone.

### Bug Fixes
**Live Voice**
- Desk asks for a session refresh after a Gemini update.

**Updates & Changelog**
- Changelog in Mac Settings follows Desk's light or dark theme.

**Files & Previews**
- File Map opens on readable projects, not tiny dots.
- File Map recovers when a load fails or times out.
- Roadmap and File Map now open from Full Width preview.

### Improvements
**Files & Previews**
- The Files button is now called File Map.
- Scrolling over File Map zooms; drag to move it.

**Updates & Changelog**
- Mac update window is wider, taller and easier to read.
- Release notes group changes by area inside each category.
- Update window buttons stay visible on small laptop screens.

## 1.6.0

### New Features
**Spaces & Sidebar**
- Inbox sidebar sorts Spaces into Pinned, Needs You, Working.
- One-tap settle Spaces as Finished, Paused, or Dropped.
- Custom sidebar groups keep Needs You Spaces surfaced.

**Agenda & Approvals**
- Calendar month view jumps straight to settled Spaces.
- Agenda lists pending command approvals with Approve and Dismiss.
- Decision cards show checked facts and shared comment drafts.

**Files & Previews**
- File Map visualizes every project alongside a searchable Index.
- Point At marks image preview regions inside your message.
- Copy or share rendered Markdown tables as PNG images.

**Alerts & Widgets**
- Floating Mac Needs You panel never steals keyboard focus.
- Smart alerts quiet iPhone when Mac is active.
- iPhone Needs You widget keeps private Space text hidden.

**Voice, Memory & Settings**
- Quiet Standby mutes call mic until nearby speech starts.
- Agent Memory searches past sessions with storage limits (off default).
- Full version changelog now lives inside Mac and iPhone Settings.

### Bug Fixes
**Feed & Previews**
- Mac Feed no longer flashes older messages or jumps back.
- HTML previews now load responsive and script-generated images.

**Agenda & Approvals**
- Agenda shows permission requests verbatim, including tables and links.
- Long Mac permission requests show Review instead of Allow.

**Voice, Memory & Security**
- Live Voice confirm cards show full text without overwriting.
- Agent Memory excludes Codex patches touching private folders.
- Unpair immediately clears device sign-ins across host switches.

### Improvements
**Feed & Tables**
- Tables render natively with wrapped lines and horizontal scroll.
- Brief Copied pill confirms clipboard actions on Mac and iPhone.

**Alerts & Updates**
- Larger Mac update window shows changes in clean categories.
- Answered alerts clear automatically across every connected Desk device.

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
