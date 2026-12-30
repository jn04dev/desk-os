import AppKit
import CryptoKit
import Darwin
import DeskCore
import Foundation
import Observation

enum MacUpdateState: Equatable {
    case idle
    case checking
    case upToDate
    case available(MacReleaseInfo)
    case downloading(MacReleaseInfo, progress: Double)
    case verifying(MacReleaseInfo)
    case installing(MacReleaseInfo)
    case failed(String)
}

private enum MacUpdateError: LocalizedError {
    case ineligibleInstallLocation(String)
    case invalidReleaseMetadata(String)
    case verificationFailed(String)
    case toolFailed(String)

    var errorDescription: String? {
        switch self {
        case .ineligibleInstallLocation(let msg),
             .invalidReleaseMetadata(let msg),
             .verificationFailed(let msg),
             .toolFailed(let msg):
            return msg
        }
    }
}

/// Download route for a verified release: authenticated Desk Server path (v1) or unauthenticated
/// allow-listed HTTPS feed (v2). Both write into the same private staging file for identical verification.
private enum MacReleaseDownloader: Sendable {
    case deskServer(DeskAPIClient, path: String)
    case remoteFeed(MacRemoteReleaseClient)

    func download(
        _ release: MacReleaseInfo,
        to zipURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        switch self {
        case .deskServer(let api, let path):
            try await api.downloadMacRelease(to: zipURL, expectedPath: path, progress: progress)
        case .remoteFeed(let client):
            try await client.downloadRelease(release, to: zipURL, progress: progress)
        }
    }
}

@MainActor
@Observable
final class MacUpdateManager {
    private static let maxAllowedZipBytes: Int64 = MacReleaseManifestVerifier.maxAllowedZipBytes
    private static let maxDiagnosticLogBytes: off_t = 256 * 1024
    private nonisolated static let expectedExecutableName = "Desk"

    /// Pinned Ed25519 release-signing public keys (`keyId -> base64(32-byte raw Ed25519 public key)`).
    ///
    /// The private signing key NEVER lives in this repository (`~/.desk-v2/keys/mac-update-ed25519.key`, 0600).
    /// Second users building and signing their own Desk Mac releases can either:
    /// 1. Generate their own Ed25519 keypair outside the repo (`openssl genpkey -algorithm ED25519 -out ~/.desk-v2/keys/mac-update-ed25519.key`),
    /// 2. Set `DeskMacUpdateKeyId` and `DeskMacUpdatePublicKey` in `DeskMacApp/Info.plist` (or `Config/LocalMac.xcconfig`), or
    /// 3. Replace `defaultTrustedPublicKeys` below before building their signed binary.
    static let defaultTrustedPublicKeys: [String: String] = [
        "ed25519-f14e2be4b6a66f45": "QhR6ekeq8Dq9g0QwIdfkXOVhgIA/CQE4kVE6+E2ik3c=",
    ]

    static func resolvedTrustedPublicKeys(bundle: Bundle = .main) -> [String: String] {
        if let customKeyId = (bundle.object(forInfoDictionaryKey: "DeskMacUpdateKeyId") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let customPub = (bundle.object(forInfoDictionaryKey: "DeskMacUpdatePublicKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !customKeyId.isEmpty,
           !customPub.isEmpty
        {
            return [customKeyId: customPub]
        }
        return defaultTrustedPublicKeys
    }

    /// Static literal shell script for detached atomic swap + relaunch.
    /// Accepts strictly positional parameters (`$1..$4`) with zero Swift string interpolation.
    static let swapScript = """
    trap '' HUP
    set -eu
    cd /
    PID="$1"
    STAGED="$2"
    TARGET="$3"
    STAGING_DIR="$4"
    BACKUP="${TARGET}.bak-${PID}"

    log() {
      /bin/echo "[desk-updater $(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')] $*" 2>/dev/null || true
    }

    log "start pid=$PID target=$TARGET staged=$STAGED"

    case "$PID" in
      ''|*[!0-9]*)
        log "error: invalid pid"
        exit 1
        ;;
    esac

    if [ -L "$STAGED" ] || [ -L "$TARGET" ] || [ -L "$STAGING_DIR" ]; then
      log "error: refusing symlink path"
      exit 1
    fi

    if ! [ -d "$STAGED" ] || ! [ -d "$TARGET" ] || ! [ -d "$STAGING_DIR" ]; then
      log "error: missing staged, target, or staging directory"
      exit 1
    fi

    i=0
    while [ "$i" -lt 300 ]; do
      if ! /bin/kill -0 "$PID" 2>/dev/null; then
        break
      fi
      /bin/sleep 0.1
      i=$((i + 1))
    done

    if /bin/kill -0 "$PID" 2>/dev/null; then
      log "error: parent pid $PID did not exit within 30s"
      exit 1
    fi
    log "parent pid $PID exited after ${i}x100ms"

    if [ -L "$BACKUP" ]; then
      log "error: refusing symlink backup path"
      if [ ! -L "$TARGET" ] && [ -d "$TARGET" ]; then
        /usr/bin/open -n "$TARGET" 2>/dev/null || true
      fi
      exit 1
    fi
    /bin/rm -rf "$BACKUP"
    /bin/mv "$TARGET" "$BACKUP"
    if ! /bin/mv "$STAGED" "$TARGET"; then
      /bin/rm -rf "$TARGET" || true
      /bin/mv "$BACKUP" "$TARGET" || true
      log "error: swap mv failed; restored backup"
      if [ ! -L "$TARGET" ] && [ -d "$TARGET" ]; then
        /usr/bin/open -n "$TARGET" 2>/dev/null || true
      fi
      exit 1
    fi
    log "swapped bundle cleanly"

    /bin/rm -rf "$BACKUP" "$STAGING_DIR" || true
    log "relaunching $TARGET"
    /usr/bin/open -n "$TARGET"
    log "done"
    """

    private let store: DeskStore
    /// Public signed HTTPS release feed (`nil` when disabled or misconfigured via `Info.plist`).
    private let remoteFeed: MacRemoteUpdateFeed?
    private var startupCheckTask: Task<Void, Never>?
    private var activeTask: Task<Void, Never>?
    private var taskGeneration: UInt64 = 0
    private(set) var isLaunchingSwapper = false
    private(set) var hasHandedOffToSwapper = false
    private var hasDoneAutoCheckForSession = false
    /// True once any check this session has included the paired Desk Server.
    private var hasCheckedDeskServerThisSession = false
    private var userInteractedWithUpdate = false
    private var lastKnownRelease: MacReleaseInfo?

    var state: MacUpdateState = .idle
    var showUpdateSheet: Bool = false
    var lastCheckedAt: Date?

    init(store: DeskStore, bundle: Bundle = .main) {
        self.store = store
        self.remoteFeed = MacRemoteUpdateFeed.resolved(infoDictionary: bundle.infoDictionary)
        Task.detached(priority: .utility) {
            MacUpdateStagingCleaner.cleanupStaleDirectories()
        }
    }

    // MARK: - Current App Metadata

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
    }

    var currentBuild: Int {
        Int((Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "") ?? 0
    }

    var currentDisplayVersion: String {
        "\(currentVersion) (\(currentBuild))"
    }

    static var currentHostOSVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    var isBusy: Bool {
        switch state {
        case .checking, .downloading, .verifying, .installing:
            return true
        case .idle, .upToDate, .available, .failed:
            return false
        }
    }

    var isBusyInstalling: Bool {
        switch state {
        case .verifying, .installing:
            return true
        case .idle, .checking, .upToDate, .available, .downloading, .failed:
            return false
        }
    }

    /// Toolbar pill stays completely hidden while idle/upToDate or during silent startup checks.
    var shouldShowToolbarPill: Bool {
        switch state {
        case .available, .downloading, .verifying, .installing:
            return true
        case .failed:
            return userInteractedWithUpdate
        case .idle, .checking, .upToDate:
            return false
        }
    }

    var activeRelease: MacReleaseInfo? {
        switch state {
        case .available(let rel),
             .downloading(let rel, _),
             .verifying(let rel),
             .installing(let rel):
            return rel
        case .idle, .checking, .upToDate, .failed:
            return lastKnownRelease
        }
    }

    // MARK: - Session Lifecycle & Checking

    /// Schedules one calm, silent startup check per session. It runs even when Desk is unpaired (remote feed
    /// only), and runs one follow-up when the paired Desk Server becomes reachable after a remote-only check.
    func scheduleStartupCheckIfNeeded() {
        guard startupCheckTask == nil, !isLaunchingSwapper else { return }
        if hasDoneAutoCheckForSession {
            guard canReachDeskServer, !hasCheckedDeskServerThisSession else { return }
        }
        hasDoneAutoCheckForSession = true
        startupCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            // Cancellation only comes from resetForUnpair, which already cleared the handle.
            guard !Task.isCancelled, let self else { return }
            self.startupCheckTask = nil
            self.checkForUpdates(userInitiated: false)
        }
    }

    func resetForUnpair() {
        taskGeneration &+= 1
        startupCheckTask?.cancel()
        startupCheckTask = nil
        activeTask?.cancel()
        activeTask = nil
        hasDoneAutoCheckForSession = false
        hasCheckedDeskServerThisSession = false
        userInteractedWithUpdate = false
        lastKnownRelease = nil
        showUpdateSheet = false
        state = .idle
    }

    func openUpdateSheet() {
        userInteractedWithUpdate = true
        showUpdateSheet = true
    }

    private var canReachDeskServer: Bool {
        store.isPaired && store.isConnected
    }

    /// Checks the paired Desk Server (when connected) and the public signed feed concurrently, then
    /// surfaces the strictly newer verified release (ties go to Desk Server).
    func checkForUpdates(userInitiated: Bool) {
        guard !isLaunchingSwapper else { return }

        if userInitiated {
            userInteractedWithUpdate = true
            showUpdateSheet = true
        }

        switch state {
        case .checking, .downloading, .verifying, .installing:
            return
        case .available where !userInitiated:
            return
        case .idle, .upToDate, .available, .failed:
            break
        }

        if userInitiated {
            state = .checking
        }

        let context = MacUpdateCheckContext(
            installedVersion: currentVersion,
            installedBuild: currentBuild,
            hostOSVersion: Self.currentHostOSVersion,
            trustedPublicKeysById: Self.resolvedTrustedPublicKeys(),
            feed: remoteFeed
        )
        let deskServerFetch: (@Sendable () async throws -> MacReleaseResponse)?
        if canReachDeskServer {
            let api = store.api
            deskServerFetch = { try await api.fetchLatestMacRelease() }
            hasCheckedDeskServerThisSession = true
        } else {
            deskServerFetch = nil
        }
        let remoteFeedFetch: (@Sendable () async throws -> MacRemoteManifestFetchResult)?
        if let remoteFeed {
            let client = MacRemoteReleaseClient(feed: remoteFeed)
            remoteFeedFetch = { try await client.fetchLatestManifest() }
        } else {
            remoteFeedFetch = nil
        }

        taskGeneration &+= 1
        let gen = taskGeneration
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            let resolution = await MacUpdateResolver.resolve(
                deskServerFetch: deskServerFetch,
                remoteFeedFetch: remoteFeedFetch,
                context: context
            )
            guard let self else { return }
            guard self.taskGeneration == gen else { return }
            self.activeTask = nil
            guard !Task.isCancelled else {
                if case .checking = self.state { self.state = .idle }
                return
            }
            self.lastCheckedAt = Date()

            switch resolution {
            case .available(let release, _):
                self.lastKnownRelease = release
                self.state = .available(release)
            case .upToDate:
                self.lastKnownRelease = nil
                self.state = userInitiated ? .upToDate : .idle
            case .failed(let message):
                self.lastKnownRelease = nil
                if userInitiated {
                    self.state = .failed(message)
                } else if case .checking = self.state {
                    // Calm startup: never interrupt with silent auto-check errors.
                    self.state = .idle
                }
            }
        }
    }

    // MARK: - Download, Verify, Atomic Swap & Relaunch

    func cancelDownload() {
        guard !isLaunchingSwapper, case .downloading(let release, _) = state else { return }
        taskGeneration &+= 1
        activeTask?.cancel()
        activeTask = nil
        state = .available(release)
    }

    func installAvailableUpdate() {
        guard let release = activeRelease else { return }
        guard !isBusy, !isLaunchingSwapper else { return }
        userInteractedWithUpdate = true
        showUpdateSheet = true

        // Stage 1: Fail-closed target bundle safety check BEFORE downloading anything.
        let targetAppURL: URL
        do {
            targetAppURL = try Self.validateInstallTargetBundle()
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        // Validate release metadata and Ed25519 signature strictly BEFORE any network download.
        guard let schema = release.releaseSchema,
              release.bundleId == MacReleaseInfo.expectedBundleId,
              release.isNewer(thanVersion: currentVersion, build: currentBuild),
              release.isCompatibleWithOSVersion(Self.currentHostOSVersion),
              release.sizeBytes > 0,
              release.sizeBytes <= Self.maxAllowedZipBytes,
              let expectedSHA256 = release.normalizedSHA256
        else {
            state = .failed("Release metadata failed validation. Refusing to install.")
            return
        }
        let source: MacUpdateSource = schema == .deskServerV1 ? .deskServer : .remoteFeed

        do {
            try MacReleaseManifestVerifier.verify(
                release: release,
                from: source,
                feed: remoteFeed,
                trustedPublicKeysById: Self.resolvedTrustedPublicKeys()
            )
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        let downloader: MacReleaseDownloader
        switch source {
        case .deskServer:
            guard store.isPaired, let path = release.downloadPath else {
                state = .failed("Reconnect to Desk Server to install this update.")
                return
            }
            downloader = .deskServer(store.api, path: path)
        case .remoteFeed:
            guard let remoteFeed else {
                state = .failed("The macOS release feed is not configured. Refusing to install.")
                return
            }
            downloader = .remoteFeed(MacRemoteReleaseClient(feed: remoteFeed))
        }

        state = .downloading(release, progress: 0)
        let hostOS = Self.currentHostOSVersion
        let host = DeskBackendArchitecture.currentHost

        taskGeneration &+= 1
        let gen = taskGeneration
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.taskGeneration == gen {
                    self.activeTask = nil
                }
            }

            var stagingDir: URL?
            var handedOffToSwapper = false
            defer {
                if !handedOffToSwapper, let stagingDir {
                    try? FileManager.default.removeItem(at: stagingDir)
                }
            }

            do {
                // Stage 2: Create private 0700 staging directory inside temporaryDirectory.
                let dir = try Self.createPrivateStagingDirectory()
                stagingDir = dir
                let zipURL = dir.appendingPathComponent("update.zip", isDirectory: false)

                // Stage 3: Stream download (Desk Server or allow-listed HTTPS feed) with monotonic progress.
                try await downloader.download(release, to: zipURL) { [weak self] fraction in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.taskGeneration == gen,
                              case .downloading(let activeRel, let existingProgress) = self.state,
                              activeRel == release
                        else {
                            return
                        }
                        let clamped = min(1.0, max(0.0, fraction))
                        self.state = .downloading(release, progress: max(existingProgress, clamped))
                    }
                }
                try Task.checkCancellation()
                guard self.taskGeneration == gen else { return }

                // Stage 3b + Stage 4: Verify exact size, streaming SHA-256, safe extract, Info.plist, arch slice, codesign.
                self.state = .verifying(release)
                let stagedAppURL = try await Task.detached(priority: .userInitiated) {
                    try Self.verifyAndExtractUpdate(
                        zipURL: zipURL,
                        stagingDir: dir,
                        release: release,
                        expectedSHA256: expectedSHA256,
                        hostOSVersion: hostOS,
                        host: host
                    )
                }.value
                try Task.checkCancellation()
                guard self.taskGeneration == gen, !self.isLaunchingSwapper else { return }

                // Stage 5: Prepare clean shutdown BEFORE spawning swap helper so termination cannot stall.
                self.isLaunchingSwapper = true
                self.state = .installing(release)

                if self.store.voice.isOpen {
                    self.store.voice.hangUp()
                }
                guard !Task.isCancelled, self.taskGeneration == gen else {
                    self.isLaunchingSwapper = false
                    return
                }

                try Self.spawnDetachedSwapHelper(
                    parentPid: ProcessInfo.processInfo.processIdentifier,
                    stagedApp: stagedAppURL,
                    targetApp: targetAppURL,
                    stagingDir: dir
                )
                handedOffToSwapper = true
                self.hasHandedOffToSwapper = true

                // Dismiss SwiftUI and AppKit modal sheets before NSApp.terminate(nil);
                // AppKit silently aborts termination while any attached modal sheet is open.
                self.showUpdateSheet = false
                Self.dismissAllAttachedSheetsAndModals()
                try? await Task.sleep(for: .milliseconds(120))
                Self.dismissAllAttachedSheetsAndModals()

                // Deterministic background fallback watchdog: voice is already hung up
                // and the detached swapper is running, so force exit if AppKit still stalls termination.
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(1500)) {
                    Darwin._exit(0)
                }

                NSApp.terminate(nil)
            } catch is CancellationError {
                guard self.taskGeneration == gen else { return }
                self.isLaunchingSwapper = false
                self.state = .available(release)
            } catch {
                guard self.taskGeneration == gen else { return }
                self.isLaunchingSwapper = false
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Fail-Closed Verification Helpers

    private static func validateInstallTargetBundle() throws -> URL {
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        guard bundleURL.pathExtension == "app" else {
            throw MacUpdateError.ineligibleInstallLocation(
                "Desk must be running from an installed Desk.app bundle to install in-app updates."
            )
        }

        // Refuse symlinked bundle path.
        var st = stat()
        guard lstat(bundleURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            throw MacUpdateError.ineligibleInstallLocation(
                "Move Desk.app to /Applications first to install in-app updates."
            )
        }

        let resolvedPath = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        if bundleURL.path.hasPrefix("/Volumes/")
            || resolvedPath.hasPrefix("/Volumes/")
            || bundleURL.path.contains("/AppTranslocation/")
            || resolvedPath.contains("/AppTranslocation/")
        {
            throw MacUpdateError.ineligibleInstallLocation(
                "Move Desk.app to /Applications first to install in-app updates."
            )
        }

        let parentDir = bundleURL.deletingLastPathComponent()
        guard Darwin.access(parentDir.path, W_OK | X_OK) == 0,
              FileManager.default.isWritableFile(atPath: parentDir.path),
              Darwin.access(bundleURL.path, W_OK) == 0
        else {
            throw MacUpdateError.ineligibleInstallLocation(
                "Move Desk.app to /Applications first to install in-app updates."
            )
        }

        return bundleURL
    }

    private static func createPrivateStagingDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "desk-update-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        guard chmod(dir.path, mode_t(0o700)) == 0 else {
            try? FileManager.default.removeItem(at: dir)
            throw MacUpdateError.verificationFailed("Could not lock down staging directory permissions.")
        }
        return dir
    }

    private nonisolated static func verifyAndExtractUpdate(
        zipURL: URL,
        stagingDir: URL,
        release: MacReleaseInfo,
        expectedSHA256: String,
        hostOSVersion: String,
        host: MacCPUArchitecture
    ) throws -> URL {
        // 1) Verify zip is a regular file with exact byte size match.
        var zipStat = stat()
        guard lstat(zipURL.path, &zipStat) == 0, (zipStat.st_mode & S_IFMT) == S_IFREG else {
            throw MacUpdateError.verificationFailed("Downloaded update archive is missing or invalid.")
        }
        guard Int64(zipStat.st_size) == release.sizeBytes else {
            throw MacUpdateError.verificationFailed(
                "Downloaded size (\(zipStat.st_size) bytes) does not match expected \(release.sizeBytes) bytes."
            )
        }

        // 2) Streaming CryptoKit SHA-256 verification.
        let actualSHA256 = try streamingSHA256Hex(of: zipURL)
        guard actualSHA256 == expectedSHA256 else {
            throw MacUpdateError.verificationFailed("Downloaded update failed SHA-256 integrity verification.")
        }

        // 3) Extract cleanly via /usr/bin/ditto -x -k into private extract directory.
        let extractDir = stagingDir.appendingPathComponent("extract", isDirectory: true)
        try FileManager.default.createDirectory(
            at: extractDir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: 0o700)]
        )
        let dittoResult = try runTool(
            executable: "/usr/bin/ditto",
            arguments: ["-x", "-k", zipURL.path, extractDir.path]
        )
        guard dittoResult.exitCode == 0 else {
            throw MacUpdateError.toolFailed("Failed to extract update archive: \(dittoResult.briefError)")
        }

        // 4) Verify Desk.app exists, is a real directory (not symlink), and has no escaping symlinks.
        let stagedApp = extractDir.appendingPathComponent("Desk.app", isDirectory: true)
        var appStat = stat()
        guard lstat(stagedApp.path, &appStat) == 0, (appStat.st_mode & S_IFMT) == S_IFDIR else {
            throw MacUpdateError.verificationFailed("Update archive did not contain a valid Desk.app bundle.")
        }
        try verifyNoEscapingSymlinks(in: stagedApp)

        // 5) Inspect Contents/Info.plist (must be regular files, not symlinks).
        let contentsDir = stagedApp.appendingPathComponent("Contents", isDirectory: true)
        let infoPlistURL = contentsDir.appendingPathComponent("Info.plist", isDirectory: false)
        guard isRealDirectory(contentsDir), isRealRegularFile(infoPlistURL) else {
            throw MacUpdateError.verificationFailed("Extracted Desk.app is missing Contents/Info.plist.")
        }
        let plistData = try Data(contentsOf: infoPlistURL)
        guard let plist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
            throw MacUpdateError.verificationFailed("Extracted Desk.app has an unreadable Info.plist.")
        }
        let bundleId = plist["CFBundleIdentifier"] as? String
        let shortVersion = plist["CFBundleShortVersionString"] as? String
        let bundleVersionStr = plist["CFBundleVersion"] as? String
        let bundleVersion = Int(bundleVersionStr ?? "")
        let executableName = plist["CFBundleExecutable"] as? String
        let minSystemVersion = plist["LSMinimumSystemVersion"] as? String

        guard bundleId == MacReleaseInfo.expectedBundleId else {
            throw MacUpdateError.verificationFailed("Extracted bundle ID '\(bundleId ?? "nil")' does not match Desk.")
        }
        guard shortVersion == release.version else {
            throw MacUpdateError.verificationFailed(
                "Extracted version '\(shortVersion ?? "nil")' does not match release '\(release.version)'."
            )
        }
        guard bundleVersion == release.build else {
            throw MacUpdateError.verificationFailed(
                "Extracted build '\(bundleVersionStr ?? "nil")' does not match release build \(release.build)."
            )
        }
        guard executableName == Self.expectedExecutableName else {
            throw MacUpdateError.verificationFailed("Extracted Desk.app has an unexpected executable name.")
        }
        if let minSystemVersion,
           let cmp = MacReleaseInfo.compareVersions(hostOSVersion, minSystemVersion),
           cmp < 0
        {
            throw MacUpdateError.verificationFailed(
                "Update requires macOS \(minSystemVersion) or newer (this Mac runs \(hostOSVersion))."
            )
        }

        // 6) Verify that Desk, and on Apple silicon its helpers, run on this Mac's processor. Read from the file
        // headers in Swift: /usr/bin/lipo does not work without Apple's Command Line Tools (JND-203).
        let macOSDir = contentsDir.appendingPathComponent("MacOS", isDirectory: true)
        let execURL = macOSDir.appendingPathComponent(Self.expectedExecutableName, isDirectory: false)
        guard isRealDirectory(macOSDir), isRealRegularFile(execURL) else {
            throw MacUpdateError.verificationFailed("Extracted Desk.app is missing its Mach-O executable.")
        }
        do {
            try DeskBackendArchitecture.validateUpdate(contentsFolder: contentsDir, executable: execURL, host: host)
        } catch let error as DeskUpdateArchitectureError {
            throw MacUpdateError.verificationFailed(error.localizedDescription)
        } catch {
            throw MacUpdateError.verificationFailed("Could not inspect binary architectures: \(error.localizedDescription)")
        }

        // 7) Verify code signature strictly (passes for both ad-hoc Hardened Runtime and Developer ID).
        // Quarantine attributes are intentionally NOT stripped: URLSession downloads do not set
        // com.apple.quarantine, and preserving system quarantine semantics avoids bypassing Gatekeeper.
        let codesignResult = try runTool(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", stagedApp.path]
        )
        guard codesignResult.exitCode == 0 else {
            throw MacUpdateError.verificationFailed("Update code signature verification failed: \(codesignResult.briefError)")
        }

        // 8) Verify the backend that Desk starts on this Mac: every file is the one that was built, and the signer
        // of Desk signed the programs too (JND-207).
        let ownContents = Bundle.main.bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let hasBackend = (try? BackendBundle.manifest(contentsFolder: ownContents)) != nil
        do {
            try BackendBundle.validateUpdate(
                app: stagedApp, host: host, isRequired: hasBackend, signer: MacCodeSignature.signer(of:)
            )
        } catch {
            throw MacUpdateError.verificationFailed(error.localizedDescription)
        }

        return stagedApp
    }

    private nonisolated static func streamingSHA256Hex(of fileURL: URL) throws -> String {
        var hasher = SHA256()
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        while true {
            let chunk = try handle.read(upToCount: 65_536)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func verifyNoEscapingSymlinks(in appBundleURL: URL) throws {
        let canonicalRoot = appBundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"

        guard let enumerator = FileManager.default.enumerator(
            at: appBundleURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            throw MacUpdateError.verificationFailed("Could not inspect extracted Desk.app contents.")
        }

        for case let itemURL as URL in enumerator {
            var st = stat()
            guard lstat(itemURL.path, &st) == 0 else {
                throw MacUpdateError.verificationFailed("Could not stat extracted entry in Desk.app.")
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                let rawTarget = try FileManager.default.destinationOfSymbolicLink(atPath: itemURL.path)
                if rawTarget.hasPrefix("/") {
                    throw MacUpdateError.verificationFailed("Update archive contains a disallowed absolute symlink.")
                }
                let logicalTarget = itemURL
                    .deletingLastPathComponent()
                    .appendingPathComponent(rawTarget)
                    .standardizedFileURL
                    .path
                let resolvedTarget = itemURL.resolvingSymlinksInPath().standardizedFileURL.path

                let logicalInBounds = (logicalTarget == canonicalRoot || logicalTarget.hasPrefix(rootPrefix))
                let resolvedInBounds = (resolvedTarget == canonicalRoot || resolvedTarget.hasPrefix(rootPrefix))
                if !logicalInBounds || !resolvedInBounds {
                    throw MacUpdateError.verificationFailed("Update archive contains a symlink escaping Desk.app.")
                }
            }
        }
    }

    private nonisolated static func isRealDirectory(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private nonisolated static func isRealRegularFile(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    private struct ToolOutput: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String

        var briefError: String {
            let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
            let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return out.isEmpty ? "exit status \(exitCode)" : out
        }
    }

    private nonisolated static func runTool(executable: String, arguments: [String]) throws -> ToolOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()

        // Read stdout and stderr concurrently to avoid any pipe buffer deadlock.
        let group = DispatchGroup()
        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let outBox = DataBox()
        let errBox = DataBox()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        return ToolOutput(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outBox.data, as: UTF8.self),
            stderr: String(decoding: errBox.data, as: UTF8.self)
        )
    }

    private static func dismissAllAttachedSheetsAndModals() {
        for _ in 0..<5 {
            var dismissedAny = false
            if let modal = NSApp.modalWindow {
                NSApp.abortModal()
                if let parent = modal.sheetParent {
                    parent.endSheet(modal, returnCode: .cancel)
                }
                modal.orderOut(nil)
                dismissedAny = true
            }
            for window in NSApp.windows {
                for sheet in window.sheets {
                    window.endSheet(sheet, returnCode: .cancel)
                    sheet.orderOut(nil)
                    dismissedAny = true
                }
                if let attached = window.attachedSheet {
                    window.endSheet(attached, returnCode: .cancel)
                    attached.orderOut(nil)
                    dismissedAny = true
                }
            }
            if !dismissedAny { break }
        }
    }

    private static func openBoundedDiagnosticLogFD() -> Int32 {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: logsDir,
            withIntermediateDirectories: true,
            attributes: nil
        )
        guard isRealDirectory(logsDir) else {
            return Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
        }

        let logURL = logsDir.appendingPathComponent("Desk-updater.log", isDirectory: false)
        var st = stat()
        var openFlags = O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        if lstat(logURL.path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                return Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
            }
            if st.st_size >= maxDiagnosticLogBytes {
                openFlags = O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
            }
        }

        let fd = Darwin.open(logURL.path, openFlags, mode_t(0o600))
        guard fd >= 0 else {
            return Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
        }

        var fst = stat()
        guard fstat(fd, &fst) == 0, (fst.st_mode & S_IFMT) == S_IFREG else {
            Darwin.close(fd)
            return Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
        }
        let currentFlags = fcntl(fd, F_GETFL)
        if currentFlags >= 0 {
            _ = fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK)
        }
        // Guarantee the diagnostic log descriptor is >= 3 so dup2 onto stdout/stderr is never a self-dup.
        if fd <= STDERR_FILENO {
            let dupFD = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
            Darwin.close(fd)
            if dupFD >= 0 {
                return dupFD
            }
            return Darwin.open("/dev/null", O_WRONLY | O_CLOEXEC)
        }
        return fd
    }

    private static func spawnDetachedSwapHelper(
        parentPid: Int32,
        stagedApp: URL,
        targetApp: URL,
        stagingDir: URL
    ) throws {
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let tempPrefix = tempRoot.hasSuffix("/") ? tempRoot : tempRoot + "/"
        let stagedDirPath = stagingDir.standardizedFileURL.path
        guard stagedDirPath.hasPrefix(tempPrefix),
              stagingDir.lastPathComponent.hasPrefix(MacUpdateStagingCleaner.stagingDirectoryPrefix)
        else {
            throw MacUpdateError.verificationFailed("Unsafe staging path detected.")
        }

        let logFD = openBoundedDiagnosticLogFD()
        defer {
            if logFD >= 0 {
                Darwin.close(logFD)
            }
        }

        var fileActions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&fileActions) == 0 else {
            throw MacUpdateError.toolFailed("Failed to initialize update helper file actions.")
        }
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        guard posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0 else {
            throw MacUpdateError.toolFailed("Failed to configure update helper stdin.")
        }
        if logFD >= 0 {
            guard posix_spawn_file_actions_adddup2(&fileActions, logFD, STDOUT_FILENO) == 0,
                  posix_spawn_file_actions_adddup2(&fileActions, logFD, STDERR_FILENO) == 0
            else {
                throw MacUpdateError.toolFailed("Failed to attach update helper diagnostic log.")
            }
        } else {
            guard posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0,
                  posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0
            else {
                throw MacUpdateError.toolFailed("Failed to configure update helper stdio.")
            }
        }

        var attr: posix_spawnattr_t?
        guard posix_spawnattr_init(&attr) == 0 else {
            throw MacUpdateError.toolFailed("Failed to initialize update helper attributes.")
        }
        defer { posix_spawnattr_destroy(&attr) }

        // Detach into a brand-new session + process group and close all inherited app FDs by default.
        let spawnFlags = Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attr, spawnFlags) == 0 else {
            throw MacUpdateError.toolFailed("Failed to configure detached update helper session.")
        }

        let argvStrings = [
            "/bin/sh",
            "-c",
            Self.swapScript,
            "_",
            String(parentPid),
            stagedApp.path,
            targetApp.path,
            stagingDir.path,
        ]
        let envStrings = [
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME=\(FileManager.default.homeDirectoryForCurrentUser.path)",
        ]

        var cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cArgv.append(nil)
        defer {
            for ptr in cArgv { free(ptr) }
        }

        var cEnv: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) }
        cEnv.append(nil)
        defer {
            for ptr in cEnv { free(ptr) }
        }

        var childPid: pid_t = 0
        let status = posix_spawn(
            &childPid,
            "/bin/sh",
            &fileActions,
            &attr,
            &cArgv,
            &cEnv
        )
        guard status == 0 else {
            throw MacUpdateError.toolFailed("Failed to launch detached update helper (errno \(status)).")
        }
    }
}
