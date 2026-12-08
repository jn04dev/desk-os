import Foundation

public struct PairingInput: Equatable, Sendable {
    public let serverURL: URL
    public let code: String

    public init(serverURL: URL, code: String) {
        self.serverURL = serverURL
        self.code = code
    }
}

public enum AuthStateError: Error, LocalizedError, Equatable, Sendable {
    case notPaired
    case invalidPairingCode
    case missingLocalUnlockSecret
    case serverRejected(String)

    public var errorDescription: String? {
        switch self {
        case .notPaired:
            return "This iPhone is not paired with Desk v2."
        case .invalidPairingCode:
            return "Enter a valid pairing code or paste the pairing link from Desk v2 Settings."
        case .missingLocalUnlockSecret:
            return "Face ID unlock secret is missing. Re-pair this iPhone to enable local Space unlock."
        case .serverRejected(let msg):
            return msg
        }
    }
}

/// Manages device pairing credentials and volatile Face-ID-gated local unlock tokens.
/// Hard security invariants:
/// 1. `localUnlockSecret` is ONLY persisted via `DeskSecretKey.localUnlockSecret` (biometric Keychain).
/// 2. `localUnlockToken` lives strictly in volatile RAM and is cleared on backgrounding or expiry.
/// 3. Credentials are never logged.
public struct AuthRequestSnapshot: Sendable {
    public let generation: UInt64
    public let serverURL: URL
    public let bearerToken: String?
    public let device: PairedDeviceSummary?
    public let localUnlockToken: String?
}

private struct PersistedPairingRecord: Codable, Sendable {
    let serverURL: String
    let bearerToken: String
    let device: PairedDeviceSummary?
    let hardwareKeyClaimId: UUID?
    /// Claim ID bound to `DeskSecretKey.localUnlockSecret`, or `nil` when no legacy unlock secret belongs to this pairing.
    let localUnlockClaimId: UUID?
}

public actor DeskAuthManager {
    private static let boundLocalUnlockPrefix = "desk-v2-unlock-v2:"

    private let secretStore: DeskSecretStore
    private let hardwareKeyStore: DeskHardwareKeyStore
    private let now: @Sendable () -> Date

    private var cachedBearerToken: String?
    private var cachedServerURL: URL?
    private var cachedDevice: PairedDeviceSummary?
    /// Tracks the `localUnlockClaimId` of the active `.activePairing` record (`nil` when no active record or keyless).
    private var cachedHasActivePairingRecord = false
    private var cachedLocalUnlockClaimId: UUID?

    // Strictly volatile RAM state for the 15-minute Face-ID local unlock session.
    private var localUnlockToken: String?
    private var localUnlockExpiresAt: Date?

    // Strictly volatile RAM state for short-lived ES256 device-bound session tokens (`S1`).
    private var deviceSessionToken: String?
    private var deviceSessionExpiresAt: Date?
    private var serverSupportsDeviceSession: Bool?
    private var pairingGeneration: UInt64 = 0

    public init(
        secretStore: DeskSecretStore = KeychainSecretStore(),
        hardwareKeyStore: DeskHardwareKeyStore = KeychainHardwareKeyStore(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.secretStore = secretStore
        self.hardwareKeyStore = hardwareKeyStore
        self.now = now
    }

    public func loadPersistedState() -> (serverURL: URL, bearerToken: String, device: PairedDeviceSummary?)? {
        if let activeData = try? secretStore.load(for: .activePairing, biometricPrompt: nil),
           let record = try? JSONDecoder().decode(PersistedPairingRecord.self, from: activeData),
           !record.bearerToken.isEmpty,
           let url = URL(string: record.serverURL)
        {
            hardwareKeyStore.syncActiveClaimId(record.hardwareKeyClaimId)
            cachedBearerToken = record.bearerToken
            cachedServerURL = url
            cachedDevice = record.device
            cachedHasActivePairingRecord = true
            cachedLocalUnlockClaimId = record.localUnlockClaimId
            return (url, record.bearerToken, record.device)
        }

        guard let tokenData = try? secretStore.load(for: .bearerToken, biometricPrompt: nil),
              let token = String(data: tokenData, encoding: .utf8),
              !token.isEmpty,
              let urlData = try? secretStore.load(for: .serverURL, biometricPrompt: nil),
              let urlStr = String(data: urlData, encoding: .utf8),
              let url = URL(string: urlStr)
        else {
            cachedBearerToken = nil
            cachedServerURL = nil
            cachedDevice = nil
            cachedHasActivePairingRecord = false
            cachedLocalUnlockClaimId = nil
            return nil
        }

        let device: PairedDeviceSummary?
        if let metaData = try? secretStore.load(for: .deviceSummary, biometricPrompt: nil) {
            device = try? JSONDecoder().decode(PairedDeviceSummary.self, from: metaData)
        } else {
            device = nil
        }

        cachedBearerToken = token
        cachedServerURL = url
        cachedDevice = device
        cachedHasActivePairingRecord = false
        cachedLocalUnlockClaimId = nil
        return (url, token, device)
    }

    public func currentServerURL() -> URL {
        if let cachedServerURL { return cachedServerURL }
        if let loaded = loadPersistedState() { return loaded.serverURL }
        return URL(string: DeskProtocolConstants.defaultRemoteHost)!
    }

    public func currentBearerToken() -> String? {
        if let cachedBearerToken { return cachedBearerToken }
        return loadPersistedState()?.bearerToken
    }

    public func currentDevice() -> PairedDeviceSummary? {
        if let cachedDevice { return cachedDevice }
        return loadPersistedState()?.device
    }

    public func isPaired() -> Bool {
        currentBearerToken() != nil
    }

    /// Crash-atomically commits a claimed pairing together with its already-durable claim-scoped hardware keys.
    /// Single-point-of-commit: `.activePairing` JSON (updated in place via `SecItemUpdate`) binds credentials
    /// and `hardwareKeyClaimId` together so a crash or failure before commit leaves the previous pairing and its
    /// keys 100% intact, and a crash after commit recovers the exact new credentials and keys on restart.
    @discardableResult
    public func commitClaimedPairing(
        claimId: UUID,
        expectedPairingGeneration: UInt64,
        serverURL: URL,
        bearerToken: String,
        localUnlockSecret: String?,
        device: PairedDeviceSummary?
    ) throws -> Bool {
        guard pairingGeneration == expectedPairingGeneration else {
            hardwareKeyStore.discardStagedKeyBundle(claimId: claimId)
            throw DeskAPIError.unauthorized("Pairing was cancelled or superseded before commit.")
        }
        let hasStagedKeys: Bool
        do {
            hasStagedKeys = try hardwareKeyStore.stagedClaimHasKeys(claimId: claimId)
        } catch {
            hardwareKeyStore.discardStagedKeyBundle(claimId: claimId)
            throw error
        }

        let hasUnlockSecret = (localUnlockSecret?.isEmpty == false)
        let targetHardwareClaimId: UUID? = hasStagedKeys ? claimId : nil
        let targetUnlockClaimId: UUID? = hasUnlockSecret ? claimId : nil
        let record = PersistedPairingRecord(
            serverURL: serverURL.absoluteString,
            bearerToken: bearerToken,
            device: device,
            hardwareKeyClaimId: targetHardwareClaimId,
            localUnlockClaimId: targetUnlockClaimId
        )
        let recordData = try JSONEncoder().encode(record)

        // Persist the single atomic pairing record FIRST (in-place SecItemUpdate) while old keys & legacy items remain intact.
        // Because `localUnlockClaimId` is bound into this record and into the stored biometric secret prefix,
        // a crash between commit and updating `.localUnlockSecret` fails closed instead of sending an old server's secret.
        do {
            try secretStore.save(recordData, for: .activePairing)
        } catch {
            hardwareKeyStore.discardStagedKeyBundle(claimId: claimId)
            throw error
        }

        // Single commit point has succeeded: flip runtime state and synchronize runtime hardware key selector
        // unconditionally even if secondary Keychain pointer persistence throws.
        pairingGeneration &+= 1
        localUnlockToken = nil
        localUnlockExpiresAt = nil
        deviceSessionToken = nil
        deviceSessionExpiresAt = nil
        serverSupportsDeviceSession = nil
        cachedBearerToken = bearerToken
        cachedServerURL = serverURL
        cachedDevice = device
        cachedHasActivePairingRecord = true
        cachedLocalUnlockClaimId = targetUnlockClaimId
        hardwareKeyStore.invalidateBiometricSession()
        try? hardwareKeyStore.commitStagedKeyBundle(claimId: claimId)
        hardwareKeyStore.syncActiveClaimId(targetHardwareClaimId)

        // Update legacy keys best-effort for backward visibility and seal claim-bound biometric localUnlockSecret if provided.
        var sealedLocalUnlock = false
        if let localUnlockSecret, !localUnlockSecret.isEmpty,
           let secretData = "\(Self.boundLocalUnlockPrefix)\(claimId.uuidString):\(localUnlockSecret)".data(using: .utf8)
        {
            do {
                try secretStore.save(secretData, for: .localUnlockSecret)
                sealedLocalUnlock = true
            } catch {
                try? secretStore.delete(for: .localUnlockSecret)
                sealedLocalUnlock = false
            }
        } else {
            try? secretStore.delete(for: .localUnlockSecret)
        }
        if let tokenData = bearerToken.data(using: .utf8),
           let urlData = serverURL.absoluteString.data(using: .utf8)
        {
            try? secretStore.save(tokenData, for: .bearerToken)
            try? secretStore.save(urlData, for: .serverURL)
            if let device, let metaData = try? JSONEncoder().encode(device) {
                try? secretStore.save(metaData, for: .deviceSummary)
            } else {
                try? secretStore.delete(for: .deviceSummary)
            }
        }
        return sealedLocalUnlock
    }

    /// Persists a device pairing. Returns `true` when `localUnlockSecret` was sealed into biometric
    /// Keychain, or `false` when no secret was provided or when an unsigned/ad-hoc macOS build lacks
    /// Data Protection Keychain access (`KeychainError.biometricStorageUnavailable`) and cleanly
    /// discards `localUnlockSecret` fail-closed.
    @discardableResult
    public func savePairing(
        serverURL: URL,
        bearerToken: String,
        localUnlockSecret: String?,
        device: PairedDeviceSummary?
    ) throws -> Bool {
        guard let tokenData = bearerToken.data(using: .utf8),
              let urlData = serverURL.absoluteString.data(using: .utf8)
        else {
            throw KeychainError.invalidData
        }

        // Wipe any prior pairing cleanly first so stale device metadata or biometric secrets never linger.
        pairingGeneration &+= 1
        try? secretStore.deleteAll()
        cachedBearerToken = nil
        cachedServerURL = nil
        cachedDevice = nil
        localUnlockToken = nil
        localUnlockExpiresAt = nil
        deviceSessionToken = nil
        deviceSessionExpiresAt = nil
        serverSupportsDeviceSession = nil
        hardwareKeyStore.invalidateBiometricSession()

        var sealedLocalUnlock = false
        do {
            // Save the biometric item first so if Face ID / passcode fails unexpectedly, we roll back
            // atomically before persisting the bearer token. Only on unsigned/ad-hoc macOS builds
            // reporting `KeychainError.biometricStorageUnavailable` (-34018) do we discard
            // `localUnlockSecret` fail-closed (never downgrading storage) and keep pairing working
            // for non-private Spaces.
            var sealedUnlockClaimId: UUID? = nil
            if let localUnlockSecret, !localUnlockSecret.isEmpty {
                let unlockClaimId = UUID()
                if let secretData = "\(Self.boundLocalUnlockPrefix)\(unlockClaimId.uuidString):\(localUnlockSecret)".data(using: .utf8) {
                    do {
                        try secretStore.save(secretData, for: .localUnlockSecret)
                        sealedLocalUnlock = true
                        sealedUnlockClaimId = unlockClaimId
                    } catch KeychainError.biometricStorageUnavailable {
                        try? secretStore.delete(for: .localUnlockSecret)
                        sealedLocalUnlock = false
                        sealedUnlockClaimId = nil
                    }
                }
            }
            let activeHardwareClaimId = hardwareKeyStore.activeClaimId()
            let record = PersistedPairingRecord(
                serverURL: serverURL.absoluteString,
                bearerToken: bearerToken,
                device: device,
                hardwareKeyClaimId: activeHardwareClaimId,
                localUnlockClaimId: sealedUnlockClaimId
            )
            if let recordData = try? JSONEncoder().encode(record) {
                try secretStore.save(recordData, for: .activePairing)
            }
            try secretStore.save(tokenData, for: .bearerToken)
            try secretStore.save(urlData, for: .serverURL)
            if let device, let metaData = try? JSONEncoder().encode(device) {
                try secretStore.save(metaData, for: .deviceSummary)
            }

            cachedBearerToken = bearerToken
            cachedServerURL = serverURL
            cachedDevice = device
            cachedHasActivePairingRecord = true
            cachedLocalUnlockClaimId = sealedUnlockClaimId
            return sealedLocalUnlock
        } catch {
            try? secretStore.deleteAll()
            throw error
        }
    }

    private func expectedLocalUnlockBinding() -> (hasActiveRecord: Bool, claimId: UUID?) {
        if cachedBearerToken == nil {
            _ = loadPersistedState()
        }
        return (cachedHasActivePairingRecord, cachedLocalUnlockClaimId)
    }

    /// Reads the biometric-sealed `localUnlockSecret` off-actor so blocking on the Face ID sheet
    /// never stalls `DeskAuthManager` networking calls (`currentBearerToken`, `activeLocalUnlockToken`).
    /// When the active pairing is backed by an atomic `.activePairing` record, verifies the stored secret's
    /// bound `claimId` matches the active pairing so an old server's secret can never be sent to a new server.
    public nonisolated func readBiometricLocalUnlockSecret(
        prompt: String = "Unlock private local Spaces for text & terminal"
    ) async throws -> String {
        let binding = await expectedLocalUnlockBinding()
        if binding.hasActiveRecord && binding.claimId == nil {
            throw AuthStateError.missingLocalUnlockSecret
        }
        let store = secretStore
        let prefix = Self.boundLocalUnlockPrefix
        return try await Task.detached(priority: .userInitiated) {
            guard let data = try store.load(for: .localUnlockSecret, biometricPrompt: prompt),
                  let raw = String(data: data, encoding: .utf8),
                  !raw.isEmpty
            else {
                throw AuthStateError.missingLocalUnlockSecret
            }
            if binding.hasActiveRecord {
                guard let expectedClaimId = binding.claimId else {
                    throw AuthStateError.missingLocalUnlockSecret
                }
                let expectedHeader = "\(prefix)\(expectedClaimId.uuidString):"
                guard raw.hasPrefix(expectedHeader) else {
                    throw AuthStateError.missingLocalUnlockSecret
                }
                let secret = String(raw.dropFirst(expectedHeader.count))
                guard !secret.isEmpty else {
                    throw AuthStateError.missingLocalUnlockSecret
                }
                return secret
            }
            // Legacy pre-v1.2.0 pairing (no `.activePairing` record yet): reject claim-bound blobs from another record.
            if raw.hasPrefix(prefix) {
                throw AuthStateError.missingLocalUnlockSecret
            }
            return raw
        }.value
    }

    public func setLocalUnlockSession(token: String, expiresAtEpochMs: Double) {
        localUnlockToken = token
        localUnlockExpiresAt = Date(timeIntervalSince1970: expiresAtEpochMs / 1000.0)
    }

    public func clearLocalUnlockSession() {
        localUnlockToken = nil
        localUnlockExpiresAt = nil
        hardwareKeyStore.invalidateBiometricSession()
    }

    /// Returns the active local unlock token only if still within its TTL.
    public func activeLocalUnlockToken() -> String? {
        guard let token = localUnlockToken, let expiresAt = localUnlockExpiresAt else {
            return nil
        }
        if now() >= expiresAt {
            localUnlockToken = nil
            localUnlockExpiresAt = nil
            return nil
        }
        return token
    }

    public func localUnlockExpiry() -> Date? {
        guard activeLocalUnlockToken() != nil else { return nil }
        return localUnlockExpiresAt
    }

    public func unpair() throws {
        pairingGeneration &+= 1
        clearLocalUnlockSession()
        clearDeviceSession()
        serverSupportsDeviceSession = nil
        cachedBearerToken = nil
        cachedServerURL = nil
        cachedDevice = nil
        cachedHasActivePairingRecord = false
        cachedLocalUnlockClaimId = nil
        try? hardwareKeyStore.deleteAllKeys()
        try secretStore.deleteAll()
    }

    public func currentPairingGeneration() -> UInt64 {
        pairingGeneration
    }

    public func currentRequestSnapshot() -> AuthRequestSnapshot {
        AuthRequestSnapshot(
            generation: pairingGeneration,
            serverURL: currentServerURL(),
            bearerToken: currentBearerToken(),
            device: currentDevice(),
            localUnlockToken: activeLocalUnlockToken()
        )
    }

    /// Atomically verifies `expectedGeneration` and returns the live local-unlock token (if still unlocked),
    /// ensuring a concurrent `clearLocalUnlockSession()` is never bypassed by a stale snapshot.
    public func activeLocalUnlockToken(expectedGeneration: UInt64) throws -> String? {
        guard pairingGeneration == expectedGeneration else {
            throw DeskAPIError.unauthorized("Pairing changed while preparing request.")
        }
        return activeLocalUnlockToken()
    }

    public nonisolated func currentBiometricSessionEpoch() -> UInt64 {
        hardwareKeyStore.currentBiometricSessionEpoch()
    }

    public nonisolated func invalidateBiometricSession() {
        hardwareKeyStore.invalidateBiometricSession()
    }

    // MARK: - Hardware-Backed ES256 Device & Biometric Keys (`S1`, `S3`, `I3`)

    /// Generates fresh Secure Enclave / Keychain P-256 device + biometric keys for `POST /api/claim`.
    public func generatePairingKeyBundle() throws -> DeskDeviceKeyBundle {
        try hardwareKeyStore.generateFreshKeyBundle()
    }

    /// Stages fresh keys under `claimId` without disturbing currently active pairing keys.
    public func stagePairingKeyBundle(claimId: UUID) throws -> DeskDeviceKeyBundle {
        try hardwareKeyStore.stageFreshKeyBundle(claimId: claimId)
    }

    /// Promotes staged keys for `claimId` once `/api/claim` succeeds and pairing is being committed.
    public func commitStagedPairingKeys(claimId: UUID) throws {
        clearDeviceSession()
        try hardwareKeyStore.commitStagedKeyBundle(claimId: claimId)
    }

    /// Discards staged keys for `claimId` when `/api/claim` fails, preserving any active pairing's keys.
    public func discardStagedPairingKeys(claimId: UUID) {
        hardwareKeyStore.discardStagedKeyBundle(claimId: claimId)
    }

    public func deleteHardwareKeys() throws {
        clearDeviceSession()
        try hardwareKeyStore.deleteAllKeys()
    }

    public func hasDeviceHardwareKey() -> Bool {
        hardwareKeyStore.hasKey(for: .device)
    }

    public func hasBiometricHardwareKey() -> Bool {
        hardwareKeyStore.hasKey(for: .biometric)
    }

    public func devicePublicKeySPKIBase64() -> String? {
        hardwareKeyStore.publicKeySPKIBase64(for: .device)
    }

    public func biometricPublicKeySPKIBase64() -> String? {
        hardwareKeyStore.publicKeySPKIBase64(for: .biometric)
    }

    /// Signs `${challengeId}:${nonce}:${deviceId}` with the device P-256 key off-actor and returns
    /// the 64-byte IEEE P1363 raw signature encoded as base64url.
    public nonisolated func signDeviceChallenge(
        challengeId: String,
        nonce: String,
        deviceId: String
    ) async throws -> String {
        let keyStore = hardwareKeyStore
        let message = Data("\(challengeId):\(nonce):\(deviceId)".utf8)
        return try await Task.detached(priority: .userInitiated) {
            let rawSignature = try keyStore.sign(payload: message, with: .device, biometricPrompt: nil)
            return DeskBase64URL.encode(rawSignature)
        }.value
    }

    /// Signs `${challengeId}:${nonce}:${method}:${path}` with the `.biometryCurrentSet` P-256 key
    /// off-actor (triggering real Face ID / Touch ID without stalling `DeskAuthManager`) and returns
    /// the 64-byte IEEE P1363 raw signature encoded as base64url.
    public nonisolated func signBiometricChallenge(
        challengeId: String,
        nonce: String,
        method: String,
        path: String,
        prompt: String,
        reuseDuration: TimeInterval? = nil,
        expectedBiometricSessionEpoch: UInt64? = nil
    ) async throws -> String {
        let keyStore = hardwareKeyStore
        let message = Data("\(challengeId):\(nonce):\(method.uppercased()):\(path)".utf8)
        return try await Task.detached(priority: .userInitiated) {
            let rawSignature = try keyStore.sign(
                payload: message,
                with: .biometric,
                biometricPrompt: prompt,
                biometricReuseDuration: reuseDuration,
                expectedBiometricSessionEpoch: expectedBiometricSessionEpoch
            )
            return DeskBase64URL.encode(rawSignature)
        }.value
    }

    @discardableResult
    public func setDeviceSession(
        token: String,
        expiresAtEpochMs: Double,
        expectedGeneration: UInt64? = nil
    ) -> Bool {
        if let expectedGeneration, expectedGeneration != pairingGeneration {
            return false
        }
        deviceSessionToken = token
        deviceSessionExpiresAt = Date(timeIntervalSince1970: expiresAtEpochMs / 1000.0)
        serverSupportsDeviceSession = true
        return true
    }

    public func clearDeviceSession(expectedGeneration: UInt64? = nil) {
        if let expectedGeneration, expectedGeneration != pairingGeneration {
            return
        }
        deviceSessionToken = nil
        deviceSessionExpiresAt = nil
    }

    public func activeDeviceSessionToken(leewaySeconds: TimeInterval = 60) -> String? {
        guard let token = deviceSessionToken, let expiresAt = deviceSessionExpiresAt else {
            return nil
        }
        if now().addingTimeInterval(leewaySeconds) >= expiresAt {
            deviceSessionToken = nil
            deviceSessionExpiresAt = nil
            return nil
        }
        return token
    }

    public func setServerSupportsDeviceSession(_ supported: Bool?) {
        serverSupportsDeviceSession = supported
    }

    /// Atomically marks device-session support as unavailable ONLY when `expectedGeneration` still
    /// matches and support has not already been confirmed on this pairing. Returns `true` iff legacy
    /// fallback is permitted for `expectedGeneration`.
    public func markServerDeviceSessionUnsupportedIfUnconfirmed(expectedGeneration: UInt64) -> Bool {
        guard pairingGeneration == expectedGeneration, serverSupportsDeviceSession != true else {
            return false
        }
        serverSupportsDeviceSession = false
        return true
    }

    public func isServerDeviceSessionSupported() -> Bool? {
        serverSupportsDeviceSession
    }

    /// Parses either a raw pairing code or a full Desk v2 `#pair=<code>` URL (from QR scan or paste).
    public static func parsePairingInput(raw: String, fallbackServerURL: URL) -> PairingInput? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            // Check fragment `#pair=...`
            if let fragment = url.fragment {
                for part in fragment.split(separator: "&") {
                    if part.hasPrefix("pair=") {
                        let code = String(part.dropFirst("pair=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if code.count >= 16, let base = DeskURLPolicy.canonicalBaseURL(from: url) {
                            return PairingInput(serverURL: base, code: code)
                        }
                    }
                }
            }
            // Also support query `?pair=...` if pasted from a custom launcher
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let pairItem = comps.queryItems?.first(where: { $0.name == "pair" }),
               let code = pairItem.value?.trimmingCharacters(in: .whitespacesAndNewlines),
               code.count >= 16,
               let base = DeskURLPolicy.canonicalBaseURL(from: url)
            {
                return PairingInput(serverURL: base, code: code)
            }
            return nil
        }

        // Raw pairing code pasted directly
        guard trimmed.count >= 16, trimmed.count <= 128 else { return nil }
        let disallowed = CharacterSet.controlCharacters.union(.whitespacesAndNewlines)
        guard trimmed.rangeOfCharacter(from: disallowed) == nil else { return nil }
        return PairingInput(serverURL: fallbackServerURL, code: trimmed)
    }

    /// Resolves a scanned QR payload and decides whether the app has enough validated data to auto-pair immediately.
    public static func resolveScannedPairing(raw: String, currentServerURLText: String) -> ScannedPairingOutcome {
        let trimmedServer = currentServerURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedCurrent = trimmedServer.isEmpty
            ? nil
            : (try? DeskURLPolicy.validateBaseURL(trimmedServer, allowLoopbackHTTP: false))
        let fallback = validatedCurrent ?? URL(string: DeskProtocolConstants.defaultRemoteHost)!
        guard let parsed = parsePairingInput(raw: raw, fallbackServerURL: fallback) else {
            return .invalid
        }
        if validatedCurrent == nil, parsed.serverURL.absoluteString == DeskProtocolConstants.defaultRemoteHost {
            return .needsServerURL(code: parsed.code)
        }
        guard let validatedTarget = try? DeskURLPolicy.validateBaseURL(
            parsed.serverURL.absoluteString,
            allowLoopbackHTTP: false
        ) else {
            return .invalid
        }
        return .readyToPair(serverURLText: validatedTarget.absoluteString, code: parsed.code)
    }
}

public enum ScannedPairingOutcome: Equatable, Sendable {
    case readyToPair(serverURLText: String, code: String)
    case needsServerURL(code: String)
    case invalid
}
