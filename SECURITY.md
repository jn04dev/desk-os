# Security Policy

## Reporting a Vulnerability

Please report security vulnerabilities privately using GitHub Security Advisories for `jn04dev/desk-os`:

https://github.com/jn04dev/desk-os/security/advisories/new

Do not open public issues for suspected security bugs. Include reproduction steps, affected version, platform (iOS or macOS), and impact.

## Security Architecture

### Credential and Keychain Storage

- Desk OS stores zero LLM, cloud, or email API keys in the client app.
- On iOS, the paired device bearer token and optional hardware-backed device signing keys are stored in Apple Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, non-synchronizable).
- On signed macOS builds, pairing credentials use macOS Data Protection Keychain. On ad-hoc macOS builds where Data Protection Keychain is unavailable (`errSecMissingEntitlement`), non-biometric pairing metadata falls back to a device-local `0600` file inside a `0700` directory under `~/Library/Application Support/<bundle-id>/pairing.v1.json`, opened with `O_NOFOLLOW` and excluded from backups.
- Biometric local-unlock secrets fail closed and are never downgraded to plaintext storage.

### Transport and Pairing

- Remote connections require HTTPS / WSS over a private Tailscale tailnet (`https://desk.example.ts.net/`). Plaintext HTTP is allowed only for loopback (`127.0.0.1` / `localhost`).
- Device pairing uses short-lived single-use codes issued by `desk-server` (`POST /api/claim`).
- Private `local: true` Spaces remain gated on the server. The client never attaches `X-Desk-Local-Unlock` to `/api/voice`, `/api/voicews`, `/api/speaker-gate`, or release-update endpoints.

### Microphone and Audio Privacy

- Live Voice streams PCM16 audio strictly to your paired `desk-server` instance while an active voice call is open.
- Owner-Only Speaker Gate enrollment clips are sent over the authenticated connection to your paired `desk-server`, processed in memory on your host Mac to compute speaker embeddings, and never retained as audio files on disk.
- Live Voice is disabled on `local: true` private Spaces on both client and server.

### Signed macOS In-App Updates

- `DeskMacApp` verifies an Ed25519 signature over the canonical release manifest (`latest.json`) and validates SHA-256 and bundle ID before staging or replacing `Desk.app`.
- Two sources, one verification pipeline: the paired Desk Server serves schema `desk-mac-release-v1` (authenticated `downloadPath`), and the public feed serves `desk-mac-release-v2`, which signs the absolute HTTPS `downloadUrl` and the SHA-256 of the release notes. Each source accepts only its own schema, and the schema name opens the signed payload, so a signature can never be replayed across schemas.
- The public feed uses a separate ephemeral `URLSession` with no cookies, cache, or credentials, and never sends `Authorization`, Bearer, or `X-Desk-*` headers. Download URLs must start with the configured release prefix; redirects are followed only over HTTPS to allow-listed release hosts, and anything else fails closed. Downloads abort once they exceed the signed `sizeBytes`.
- Private signing keys live strictly outside the repository (`~/.desk-v2/keys/mac-update-ed25519.key`, mode `0600`).
- Builders shipping their own signed releases can configure `DeskMacUpdateKeyId` and `DeskMacUpdatePublicKey` in `DeskMacApp/Info.plist` or `Config/LocalMac.xcconfig`.
