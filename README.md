# Desk OS

Native SwiftUI iOS and Universal macOS client (`v1.4.3`) for [`desk-server`](https://github.com/jn04dev/desk-server). Connect locally over loopback (`http://127.0.0.1:8765`) or remotely over Tailscale HTTPS (`https://desk.example.ts.net/`).

## Highlights

- **Shared `DeskCore` Swift Package (Swift 6, iOS 18+ and macOS 15+):** Platform-agnostic core with zero `UIKit`, `AppKit`, or `SwiftUI` imports. Includes HTTP and WebSocket clients, schema models, binary PCM16 audio frame codec, interactive terminal key translation, Live Voice state machine, Owner-Only Speaker Gate controls, Linear Lanes and Fleet Summary formatters, and `@Observable` `DeskStore`.
- **Universal macOS App (`DeskMacApp`, `arm64` + `x86_64`, macOS 15+):** Top operations bar (`Spaces`, `Queue`, `Roadmap`, `Fleet`), pure Spaces sidebar, docked 50/50 resizable file and HTML preview pane, interactive `SwiftTerm` ANSI terminal, native local pairing QR generation, Owner-Only Speaker Gate enrollment, and Ed25519-verified in-app updates.
- **Native iOS App (`DeskApp`, iOS 18+):** Navigation shelf (`Spaces`, `Queue`, `Roadmap`, `Fleet`), Studio Dark (default) and Warm Light themes, full-duplex `AVAudioEngine` Live Voice with hardware echo cancellation (`VoiceProcessingIO`) for AirPods and barge-in, Lock Screen `MPNowPlayingInfoCenter` Mute and Hang Up controls, interactive `SwiftTerm` terminal, sandboxed `WKWebView` file and artifact preview, QR pairing, and Space lifecycle management.
- **Live Voice and Owner-Only Speaker Gate:** Full-duplex 16 kHz upload / 24 kHz playback voice bridge with `Off`, `Shadow`, `Fast`, and `Strict` speaker verification modes plus multi-condition voice enrollment (`iPhone`, `AirPods`, `Car`, `Mac Close`, `Mac Far`).
- **Alerts that follow you:** While you use Desk on a Mac, the iPhone holds its alerts back. It rings when you leave the Mac, or by itself when it no longer hears from the server. An alert goes away when its question is answered, on every device where Desk runs.
- **Glance widget (iOS):** How many items need you, and the first of them. The text of private Spaces never reaches the widget.
- **Quiet Standby:** During a Live Voice call Desk sends no microphone sound until somebody speaks close by. Off by default, next to the Speaker Gate in Settings.
- **Point At:** Draw a box on an image in the preview, and add the file, the place and a note to your message.

## Pairing with `desk-server`

1. On a new Mac with Apple silicon, Desk brings its own `desk-server`: choose Local Mac and connect, and Desk starts it. A `desk-server` that you run yourself is always used as it is, and Desk never stops or replaces it. In that case start it on your host Mac first. Either way you can expose it over Tailscale HTTPS (for example `https://desk.example.ts.net/`), or connect locally on the same Mac via `http://127.0.0.1:8765`.
2. Open Desk on Mac (loopback auto-connects) or generate a one-time pairing QR code in Settings.
3. On iOS or a remote Mac, scan the QR code or paste your server URL and pairing code to exchange it for a device bearer token stored in Keychain.

## Configuration and Local Overrides

Default bundle identifiers use `BUNDLE_ID_PREFIX = dev.jn04.desk` (`dev.jn04.desk.ios` on iOS and `dev.jn04.desk.mac` on macOS) with an empty `DEVELOPMENT_TEAM`.

To sign with your own Apple ID or customize bundle identifiers without modifying tracked files:

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

Edit `Config/Local.xcconfig` (gitignored):

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
BUNDLE_ID_PREFIX = com.yourname.desk
CODE_SIGN_STYLE = Automatic
```

Optional macOS-only overrides can be placed in gitignored `Config/LocalMac.xcconfig`.

## Building and Testing

### Run `DeskCore` Unit Tests

```bash
cd Packages/DeskCore
swift test
```

### Build Universal macOS App + DMG

```bash
./scripts/build-mac-app.sh
```

The script also puts `desk-server`, the Node that runs it and [Herdr](https://github.com/herdrdev/herdr) into the app (`scripts/embed-backend.sh`), which needs Node 24 or newer, `pnpm` and, for the first build, the internet. `Config/backend-pins.json` pins all three exactly. A new Herdr version also needs new licence texts: `python3 scripts/collect-herdr-licenses.py <download folder>`. `DESK_MAC_EMBED_BACKEND=0` leaves all three out. `scripts/verify-bundle.sh` checks the finished app, and `scripts/test-bundle.sh` tests these scripts without Xcode or a certificate.

A build is signed ad-hoc unless you name a certificate. With a Developer ID and stored notary credentials the same command makes a notarized release:

```bash
xcrun notarytool store-credentials desk-notary   # once
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=desk-notary ./scripts/build-mac-app.sh
```

Set `DESK_MAC_BUNDLE_ID` if you overrode `BUNDLE_ID_PREFIX` in `Config/Local.xcconfig`. Set `DESK_MAC_USE_XCODE_SIGNING=1` to build with Xcode Automatic Signing for Data Protection Keychain support.

### Stage an Ed25519-Signed macOS In-App Update

```bash
./scripts/stage-mac-release.sh
```

Both release scripts take the notes from the section of the built version in [CHANGELOG.md](CHANGELOG.md). Use `--notes "<text>"` or `--notes-file <path>` for other notes. Inside a category such as `### New Features`, a line with only `**Spaces & Sidebar**` names the area of the bullets under it. After an edit to `CHANGELOG.md`, run `python3 scripts/release_notes.py sync` so that the Full Changelog in the apps matches it.

### Publish a Signed macOS Release to GitHub Releases

Desk on Mac also checks a public signed feed, so updates work before pairing or while Desk Server is offline:

```bash
./scripts/publish-mac-release.sh --repo <owner/repo> [--notes-file <path>] [--skip-build] [--dry-run]
```

This uploads `Desk-<version>-macOS-universal.zip`, `.dmg`, and the signed `desk-mac-latest.json` to tag `desk-<version>`, then the manifest to the rolling tag `desk-mac-latest`. Forks point the app at their own feed with the `Info.plist` keys `DeskMacUpdateFeedURL` and `DeskMacUpdateAllowedDownloadPrefix` (an empty feed URL disables the remote feed).

### Build iOS Sideload IPA (SideStore / AltStore)

1. For direct Xcode USB or Wi-Fi runs, create `Config/Local.xcconfig`, open `Desk.xcodeproj`, and press **Cmd + R**.
2. For a Release IPA without a developer signature (SideStore or AltStore signs it on the phone):
   ```bash
   ./scripts/build-ipa.sh
   ```
   The widget reads its data from the App Group `group.<BUNDLE_ID_PREFIX>` and takes one more App ID of your Apple account.
3. To publish to an AltStore source repository:
   ```bash
   ./scripts/publish-altstore.sh --repo <owner/repo> --author "Full Name <you@example.com>"
   ```

### Regenerating the Xcode Project

After adding or removing Swift files under `DeskApp/`, `DeskWidget/`, `DeskMacApp/` or `DeskShared/` (views that both apps compile):

```bash
python3 scripts/generate_xcodeproj.py
```

## Security

See [SECURITY.md](SECURITY.md) for credential storage details, transport rules, audio privacy boundaries, and vulnerability reporting.

## License

MIT License. See [LICENSE](LICENSE).
