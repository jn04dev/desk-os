import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Hardware cryptographic key roles for Desk v2 device-bound auth (`S1`) and biometric step-up (`S3` / `I3`).
public enum DeskHardwareKeyKind: String, Sendable, CaseIterable {
    /// Device possession P-256 key used to prove device identity on `POST /api/auth/session`.
    case device = "desk.device.key.es256"
    /// Biometric step-up P-256 key sealed with `.biometryCurrentSet` for high-power remote actions.
    case biometric = "desk.biometric.key.es256"

    public var requiresBiometry: Bool {
        self == .biometric
    }
}

/// Public key material exported during `POST /api/claim` (SPKI DER base64, ES256).
public struct DeskDeviceKeyBundle: Equatable, Sendable {
    public let devicePublicKeySPKIBase64: String?
    public let biometricPublicKeySPKIBase64: String?
    public let keyAlgorithm: String
    public let deviceKeyHardwareBacked: Bool
    public let biometricKeyAvailable: Bool

    public init(
        devicePublicKeySPKIBase64: String?,
        biometricPublicKeySPKIBase64: String?,
        keyAlgorithm: String = DeskProtocolConstants.deviceKeyAlgorithm,
        deviceKeyHardwareBacked: Bool = false,
        biometricKeyAvailable: Bool = false
    ) {
        self.devicePublicKeySPKIBase64 = devicePublicKeySPKIBase64
        self.biometricPublicKeySPKIBase64 = biometricPublicKeySPKIBase64
        self.keyAlgorithm = keyAlgorithm
        self.deviceKeyHardwareBacked = deviceKeyHardwareBacked
        self.biometricKeyAvailable = biometricKeyAvailable
    }

    public static let unavailable = DeskDeviceKeyBundle(
        devicePublicKeySPKIBase64: nil,
        biometricPublicKeySPKIBase64: nil,
        deviceKeyHardwareBacked: false,
        biometricKeyAvailable: false
    )

    public var hasDeviceKey: Bool {
        devicePublicKeySPKIBase64?.isEmpty == false
    }

    public var hasBiometricKey: Bool {
        biometricPublicKeySPKIBase64?.isEmpty == false
    }
}

public enum HardwareKeyError: Error, LocalizedError, Equatable, Sendable {
    case keyNotFound(DeskHardwareKeyKind)
    case secureEnclaveUnavailable
    case biometricKeyUnavailable
    case userCancelled
    case authFailed
    case signingFailed(String)
    case keyGenerationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .keyNotFound(let kind):
            return kind == .biometric
                ? "Biometric signing key is missing. Re-pair this device to enable Face ID / Touch ID step-up."
                : "Device signing key is missing. Re-pair this device with Desk v2."
        case .secureEnclaveUnavailable:
            return "Hardware Secure Enclave is unavailable on this device."
        case .biometricKeyUnavailable:
            return "Face ID or Touch ID hardware signing requires a team-signed build with biometric enrollment."
        case .userCancelled:
            return "Biometric verification was cancelled."
        case .authFailed:
            return "Biometric verification failed. Please try again."
        case .signingFailed(let detail):
            return "Cryptographic signing failed: \(detail)"
        case .keyGenerationFailed(let detail):
            return "Could not generate device signing keys: \(detail)"
        }
    }
}

/// RFC 4648 URL-safe Base64 encoding without padding (used for IEEE P1363 ES256 signatures and challenges).
public enum DeskBase64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ encoded: String) -> Data? {
        var standard = encoded
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            standard += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: standard)
    }
}

/// Abstract hardware-backed P-256 signing key store (implemented by Secure Enclave / Data Protection Keychain
/// in production, and by an in-memory CryptoKit P-256 store in unit tests).
public protocol DeskHardwareKeyStore: Sendable {
    /// Generates fresh device and biometric P-256 keys (replacing any prior keys) and returns their
    /// SPKI DER base64 public keys for `POST /api/claim`.
    func generateFreshKeyBundle() throws -> DeskDeviceKeyBundle

    /// Stages a fresh device + biometric key bundle under a unique `claimId` WITHOUT modifying or deleting
    /// currently active pairing keys. Call `commitStagedKeyBundle(claimId:)` after `/api/claim` succeeds,
    /// or `discardStagedKeyBundle(claimId:)` if claiming fails.
    func stageFreshKeyBundle(claimId: UUID) throws -> DeskDeviceKeyBundle

    /// Verifies that `claimId` is still staged and returns `true` if hardware keys were staged (or `false` if intentionally keyless).
    /// Throws if `claimId` was discarded or superseded.
    func stagedClaimHasKeys(claimId: UUID) throws -> Bool

    /// Promotes the staged key bundle for `claimId` to become the active pairing keys, replacing prior active keys.
    func commitStagedKeyBundle(claimId: UUID) throws

    /// Re-synchronizes the active claim pointer from a persisted pairing record (e.g. on restart recovery).
    func syncActiveClaimId(_ claimId: UUID?)

    /// Returns the currently active claim ID (if keys were stored under a claim-scoped account).
    func activeClaimId() -> UUID?

    /// Discards only the staged key bundle for `claimId`, leaving any currently active pairing keys untouched.
    func discardStagedKeyBundle(claimId: UUID)

    /// Returns the stored SPKI DER base64 public key for `kind`, or `nil` if absent.
    func publicKeySPKIBase64(for kind: DeskHardwareKeyKind) -> String?

    /// Returns true iff a private key for `kind` is currently stored.
    func hasKey(for kind: DeskHardwareKeyKind) -> Bool

    /// Signs `payload` with ECDSA P-256 SHA-256 and returns the 64-byte IEEE P1363 (`r || s`) raw signature.
    /// When `biometricReuseDuration` is `nil` (default), every `.biometric` sign uses a fresh `LAContext`
    /// requiring immediate biometric verification. Interactive terminal sessions may pass a short bounded
    /// reuse window (e.g. 60s) backed by `LAContext.touchIDAuthenticationAllowableReuseDuration`, which is
    /// invalidated immediately via `invalidateBiometricSession()` on disconnect or lock.
    func sign(
        payload: Data,
        with kind: DeskHardwareKeyKind,
        biometricPrompt: String?,
        biometricReuseDuration: TimeInterval?,
        expectedBiometricSessionEpoch: UInt64?
    ) throws -> Data

    /// Returns the monotonic biometric reuse session epoch; incremented synchronously on every invalidation.
    func currentBiometricSessionEpoch() -> UInt64

    /// Invalidates any short-lived reusable biometric `LAContext` (e.g. on terminal disconnect or lock).
    func invalidateBiometricSession()

    /// Deletes all persisted device and biometric keys (called on unpair or failed claim rollback).
    func deleteAllKeys() throws
}

public extension DeskHardwareKeyStore {
    func sign(payload: Data, with kind: DeskHardwareKeyKind, biometricPrompt: String?) throws -> Data {
        try sign(
            payload: payload,
            with: kind,
            biometricPrompt: biometricPrompt,
            biometricReuseDuration: nil,
            expectedBiometricSessionEpoch: nil
        )
    }

    func sign(
        payload: Data,
        with kind: DeskHardwareKeyKind,
        biometricPrompt: String?,
        biometricReuseDuration: TimeInterval?
    ) throws -> Data {
        try sign(
            payload: payload,
            with: kind,
            biometricPrompt: biometricPrompt,
            biometricReuseDuration: biometricReuseDuration,
            expectedBiometricSessionEpoch: nil
        )
    }

    func currentBiometricSessionEpoch() -> UInt64 { 0 }

    func invalidateBiometricSession() {}

    func stageFreshKeyBundle(claimId: UUID) throws -> DeskDeviceKeyBundle {
        _ = claimId
        return try generateFreshKeyBundle()
    }

    func stagedClaimHasKeys(claimId: UUID) throws -> Bool {
        _ = claimId
        return hasKey(for: .device)
    }

    func commitStagedKeyBundle(claimId: UUID) throws {
        _ = claimId
    }

    func syncActiveClaimId(_ claimId: UUID?) {
        _ = claimId
    }

    func activeClaimId() -> UUID? { nil }

    func discardStagedKeyBundle(claimId: UUID) {
        _ = claimId
    }
}

/// Production Apple Secure Enclave + Keychain P-256 key store.
///
/// Storage format per Keychain item (`kSecAttrSynchronizable = false`):
/// - Prefix byte `0x01` + `SecureEnclave.P256.Signing.PrivateKey.dataRepresentation` (hardware-sealed token)
/// - Prefix byte `0x02` + `P256.Signing.PrivateKey.rawRepresentation` (Keychain-sealed P-256 fallback when
///   `SecureEnclave.isAvailable == false`, e.g. iOS Simulator or non-T2 Intel Mac).
///
/// Hard security invariants:
/// 1. Private key material NEVER touches `UserDefaults`, plaintext files, or `PairingFileFallbackStore`.
/// 2. `.biometric` keys are ALWAYS created with `.biometryCurrentSet` access control.
/// 3. On ad-hoc macOS builds (`errSecMissingEntitlement` / `-34018`), `generateFreshKeyBundle()` returns
///    `.unavailable` fail-closed instead of downgrading private keys to disk.
public final class KeychainHardwareKeyStore: DeskHardwareKeyStore, @unchecked Sendable {
    private static let markerSecureEnclave: UInt8 = 0x01
    private static let markerSoftwareP256: UInt8 = 0x02
    private static let activeClaimAccount = "desk.hwkeys.activeClaimId"

    private enum StagedClaimState {
        case keysStaged
        case intentionallyKeyless
    }

    public let service: String
    public let legacyService: String?
    public let useDataProtectionKeychain: Bool
    private let sessionLock = NSLock()
    private var biometricSessionEpoch: UInt64 = 0
    private var reusableBiometricContext: LAContext?
    private var reusableBiometricExpiresAt: Date?
    private var stagedClaims: [UUID: StagedClaimState] = [:]
    private var cachedActiveClaimId: UUID?
    private var hasSyncedActiveClaimId = false

    public init(
        service: String = "dev.jn04.desk.ios",
        legacyService: String? = nil,
        useDataProtectionKeychain: Bool? = nil
    ) {
        let normalizedService = service.hasSuffix(".hwkeys") ? service : "\(service).hwkeys"
        self.service = normalizedService
        let normalizedLegacyService = legacyService.map { $0.hasSuffix(".hwkeys") ? $0 : "\($0).hwkeys" }
        self.legacyService = normalizedLegacyService.flatMap { $0 == normalizedService ? nil : $0 }
        #if os(macOS)
        self.useDataProtectionKeychain = useDataProtectionKeychain ?? true
        #else
        self.useDataProtectionKeychain = useDataProtectionKeychain ?? false
        #endif
    }

    public func generateFreshKeyBundle() throws -> DeskDeviceKeyBundle {
        let claimId = UUID()
        let bundle = try stageFreshKeyBundle(claimId: claimId)
        if bundle.hasDeviceKey {
            try commitStagedKeyBundle(claimId: claimId)
        } else {
            try? deleteAllKeys()
        }
        return bundle
    }

    public func stageFreshKeyBundle(claimId: UUID) throws -> DeskDeviceKeyBundle {
        // Persist new device & biometric keys directly under claim-scoped Keychain accounts so:
        // (1) keys are already durable in Keychain before `/api/claim` runs, and
        // (2) active pairing keys remain untouched until `commitStagedKeyBundle(claimId:)` flips the active pointer.
        let devicePubDER: Data
        let deviceHardwareBacked: Bool
        do {
            let created = try createDevicePrivateKey()
            try saveKeyBlob(created.blob, account: keyAccount(for: .device, claimId: claimId), requireBiometryOnItem: false)
            try savePublicKeyDER(created.spkiDER, account: publicKeyAccount(for: .device, claimId: claimId))
            devicePubDER = created.spkiDER
            deviceHardwareBacked = created.isHardware
        } catch let err as HardwareKeyError where err == .biometricKeyUnavailable {
            deleteClaimKeys(claimId: claimId)
            sessionLock.withLock { stagedClaims[claimId] = .intentionallyKeyless }
            return .unavailable
        } catch KeychainError.biometricStorageUnavailable {
            deleteClaimKeys(claimId: claimId)
            sessionLock.withLock { stagedClaims[claimId] = .intentionallyKeyless }
            return .unavailable
        } catch let err as KeychainError {
            deleteClaimKeys(claimId: claimId)
            if case .osStatus(let code) = err, code == errSecMissingEntitlement {
                sessionLock.withLock { stagedClaims[claimId] = .intentionallyKeyless }
                return .unavailable
            }
            throw HardwareKeyError.keyGenerationFailed(err.localizedDescription)
        } catch {
            deleteClaimKeys(claimId: claimId)
            throw HardwareKeyError.keyGenerationFailed(error.localizedDescription)
        }

        // 2) Biometric step-up key (P-256 with `.biometryCurrentSet`), persisted under claim-scoped accounts.
        var biometricPubDER: Data? = nil
        let biometryEnrolled: Bool
        do {
            biometryEnrolled = try checkBiometryEnrollment()
        } catch {
            deleteClaimKeys(claimId: claimId)
            throw error
        }
        if biometryEnrolled {
            do {
                let created = try createBiometricPrivateKey()
                try saveKeyBlob(
                    created.blob,
                    account: keyAccount(for: .biometric, claimId: claimId),
                    requireBiometryOnItem: !created.isHardware
                )
                try savePublicKeyDER(created.spkiDER, account: publicKeyAccount(for: .biometric, claimId: claimId))
                biometricPubDER = created.spkiDER
            } catch KeychainError.biometricStorageUnavailable {
                try? deleteItem(account: keyAccount(for: .biometric, claimId: claimId))
                try? deleteItem(account: publicKeyAccount(for: .biometric, claimId: claimId))
                biometricPubDER = nil
            } catch HardwareKeyError.biometricKeyUnavailable {
                try? deleteItem(account: keyAccount(for: .biometric, claimId: claimId))
                try? deleteItem(account: publicKeyAccount(for: .biometric, claimId: claimId))
                biometricPubDER = nil
            } catch let err as HardwareKeyError {
                deleteClaimKeys(claimId: claimId)
                throw err
            } catch {
                deleteClaimKeys(claimId: claimId)
                throw HardwareKeyError.keyGenerationFailed(error.localizedDescription)
            }
        }

        sessionLock.withLock {
            stagedClaims[claimId] = .keysStaged
        }

        return DeskDeviceKeyBundle(
            devicePublicKeySPKIBase64: devicePubDER.base64EncodedString(),
            biometricPublicKeySPKIBase64: biometricPubDER?.base64EncodedString(),
            keyAlgorithm: DeskProtocolConstants.deviceKeyAlgorithm,
            deviceKeyHardwareBacked: deviceHardwareBacked,
            biometricKeyAvailable: biometricPubDER != nil
        )
    }

    public func stagedClaimHasKeys(claimId: UUID) throws -> Bool {
        guard let state = sessionLock.withLock({ stagedClaims[claimId] }) else {
            throw HardwareKeyError.signingFailed("Pairing claim was cancelled or superseded.")
        }
        return state == .keysStaged
    }

    public func syncActiveClaimId(_ claimId: UUID?) {
        sessionLock.withLock {
            cachedActiveClaimId = claimId
            hasSyncedActiveClaimId = true
        }
    }

    public func activeClaimId() -> UUID? {
        currentActiveClaimId()
    }

    public func commitStagedKeyBundle(claimId: UUID) throws {
        guard let state = sessionLock.withLock({ stagedClaims.removeValue(forKey: claimId) }) else {
            throw HardwareKeyError.signingFailed("Pairing claim was cancelled or superseded.")
        }
        let previousClaimId = currentActiveClaimId()
        invalidateBiometricSession()

        switch state {
        case .intentionallyKeyless:
            // Ad-hoc unavailable pairing intentionally has no hardware keys; clear prior active keys.
            sessionLock.withLock {
                cachedActiveClaimId = nil
                hasSyncedActiveClaimId = true
            }
            try? deleteItem(account: Self.activeClaimAccount)
            if let previousClaimId {
                deleteClaimKeys(claimId: previousClaimId)
            }
            for kind in DeskHardwareKeyKind.allCases {
                try? deleteItem(account: kind.rawValue)
                try? deleteItem(account: "\(kind.rawValue).pub")
            }

        case .keysStaged:
            // Atomically update the active claim pointer in place (SecItemUpdate -> SecItemAdd),
            // then clean up the retired claim's keys (and any legacy unscoped keys).
            try saveActiveClaimId(claimId)
            sessionLock.withLock {
                cachedActiveClaimId = claimId
                hasSyncedActiveClaimId = true
            }
            if let previousClaimId, previousClaimId != claimId {
                deleteClaimKeys(claimId: previousClaimId)
            }
            for kind in DeskHardwareKeyKind.allCases {
                try? deleteItem(account: kind.rawValue)
                try? deleteItem(account: "\(kind.rawValue).pub")
            }
        }
    }

    public func discardStagedKeyBundle(claimId: UUID) {
        let removed = sessionLock.withLock {
            stagedClaims.removeValue(forKey: claimId)
        }
        // Only delete keys for a still-staged claim; never delete keys of an already-committed or unknown claim.
        if removed != nil {
            deleteClaimKeys(claimId: claimId)
        }
    }

    public func publicKeySPKIBase64(for kind: DeskHardwareKeyKind) -> String? {
        let account = activePublicKeyAccount(for: kind)
        guard let data = try? loadItem(account: account, biometricPrompt: nil),
              !data.isEmpty
        else {
            return nil
        }
        return data.base64EncodedString()
    }

    public func hasKey(for kind: DeskHardwareKeyKind) -> Bool {
        // Check metadata existence without triggering biometric prompts.
        var query = baseQuery(account: activeKeyAccount(for: kind))
        query[kSecReturnAttributes as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let nonInteractive = LAContext()
        nonInteractive.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = nonInteractive
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    public func currentBiometricSessionEpoch() -> UInt64 {
        sessionLock.withLock { biometricSessionEpoch }
    }

    public func invalidateBiometricSession() {
        sessionLock.withLock {
            biometricSessionEpoch &+= 1
            reusableBiometricContext?.invalidate()
            reusableBiometricContext = nil
            reusableBiometricExpiresAt = nil
        }
    }

    private func biometricLAContext(
        prompt: String,
        reuseDuration: TimeInterval?,
        expectedSessionEpoch: UInt64?
    ) throws -> LAContext {
        guard let reuseDuration, reuseDuration > 0 else {
            let fresh = LAContext()
            fresh.localizedReason = prompt
            fresh.touchIDAuthenticationAllowableReuseDuration = 0
            return fresh
        }
        return try sessionLock.withLock {
            if let expectedSessionEpoch, biometricSessionEpoch != expectedSessionEpoch {
                throw CancellationError()
            }
            let now = Date()
            if let existing = reusableBiometricContext,
               let expiresAt = reusableBiometricExpiresAt,
               now < expiresAt
            {
                existing.localizedReason = prompt
                return existing
            }
            reusableBiometricContext?.invalidate()
            let ctx = LAContext()
            ctx.localizedReason = prompt
            let clamped = min(reuseDuration, LATouchIDAuthenticationMaximumAllowableReuseDuration)
            ctx.touchIDAuthenticationAllowableReuseDuration = clamped
            reusableBiometricContext = ctx
            reusableBiometricExpiresAt = now.addingTimeInterval(clamped)
            return ctx
        }
    }

    public func sign(
        payload: Data,
        with kind: DeskHardwareKeyKind,
        biometricPrompt: String?,
        biometricReuseDuration: TimeInterval?,
        expectedBiometricSessionEpoch: UInt64?
    ) throws -> Data {
        let prompt = biometricPrompt ?? "Confirm action with Face ID / Touch ID on Desk"
        let sharedBioContext: LAContext? = kind.requiresBiometry
            ? try biometricLAContext(
                prompt: prompt,
                reuseDuration: biometricReuseDuration,
                expectedSessionEpoch: expectedBiometricSessionEpoch
            )
            : nil
        let rawBlob: Data
        do {
            guard let loaded = try loadItem(
                account: activeKeyAccount(for: kind),
                biometricPrompt: kind.requiresBiometry ? prompt : nil,
                authenticationContext: sharedBioContext
            ) else {
                throw HardwareKeyError.keyNotFound(kind)
            }
            rawBlob = loaded
        } catch let err as HardwareKeyError {
            throw err
        } catch KeychainError.userCancelled {
            if kind.requiresBiometry {
                invalidateBiometricSession()
            }
            throw HardwareKeyError.userCancelled
        } catch KeychainError.authFailed {
            if kind.requiresBiometry {
                invalidateBiometricSession()
            }
            throw HardwareKeyError.authFailed
        } catch KeychainError.biometricStorageUnavailable {
            throw HardwareKeyError.biometricKeyUnavailable
        } catch {
            throw HardwareKeyError.signingFailed(error.localizedDescription)
        }

        guard let marker = rawBlob.first else {
            throw HardwareKeyError.signingFailed("Stored key representation is empty.")
        }
        let body = Data(rawBlob.dropFirst())

        do {
            let rawSignature: Data
            switch marker {
            case Self.markerSecureEnclave:
                let priv = try SecureEnclave.P256.Signing.PrivateKey(
                    dataRepresentation: body,
                    authenticationContext: sharedBioContext
                )
                let signature = try priv.signature(for: payload)
                rawSignature = signature.rawRepresentation

            case Self.markerSoftwareP256:
                let priv = try P256.Signing.PrivateKey(rawRepresentation: body)
                let signature = try priv.signature(for: payload)
                rawSignature = signature.rawRepresentation

            default:
                throw HardwareKeyError.signingFailed("Unrecognized key storage format.")
            }

            // If disconnect/lock invalidated this session while biometric evaluation was running,
            // invalidate the context and refuse to hand back a signature for the dead session.
            if kind.requiresBiometry, let expectedBiometricSessionEpoch {
                let revoked = sessionLock.withLock { () -> Bool in
                    if biometricSessionEpoch != expectedBiometricSessionEpoch {
                        sharedBioContext?.invalidate()
                        return true
                    }
                    return false
                }
                if revoked {
                    throw CancellationError()
                }
            }
            return rawSignature
        } catch is CancellationError {
            throw CancellationError()
        } catch let err as HardwareKeyError {
            throw err
        } catch {
            let mapped = mapSigningError(error, kind: kind)
            if kind.requiresBiometry {
                invalidateBiometricSession()
            }
            throw mapped
        }
    }

    public func deleteAllKeys() throws {
        invalidateBiometricSession()
        sessionLock.withLock {
            stagedClaims.removeAll()
            cachedActiveClaimId = nil
            hasSyncedActiveClaimId = true
        }
        // Delete all hardware-key items stored under this isolated `.hwkeys` service in one sweep
        // (including active keys, pointer, and any crash-orphaned staged claim keys).
        for keychainService in [service, legacyService].compactMap({ $0 }) {
            var sweepQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            ]
            if useDataProtectionKeychain {
                sweepQuery[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue as Any
            }
            let status = SecItemDelete(sweepQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement else {
                throw mapKeychainStatus(status)
            }
        }
        // Also clear any legacy unscoped hardware-key accounts under the base service if present.
        for keychainService in [service, legacyService].compactMap({ $0 }) where keychainService.hasSuffix(".hwkeys") {
            let baseService = String(keychainService.dropLast(".hwkeys".count))
            for kind in DeskHardwareKeyKind.allCases {
                for acct in [kind.rawValue, "\(kind.rawValue).pub"] {
                    var legacyQuery: [String: Any] = [
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: baseService,
                        kSecAttrAccount as String: acct,
                        kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
                    ]
                    if useDataProtectionKeychain {
                        legacyQuery[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue as Any
                    }
                    _ = SecItemDelete(legacyQuery as CFDictionary)
                }
            }
        }
    }

    // MARK: - Key Generation Helpers

    private func createDevicePrivateKey() throws -> (blob: Data, spkiDER: Data, isHardware: Bool) {
        if SecureEnclave.isAvailable {
            var error: Unmanaged<CFError>?
            guard let accessControl = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                [.privateKeyUsage],
                &error
            ) else {
                throw HardwareKeyError.keyGenerationFailed("Could not create Secure Enclave device ACL.")
            }
            do {
                let priv = try SecureEnclave.P256.Signing.PrivateKey(
                    compactRepresentable: false,
                    accessControl: accessControl,
                    authenticationContext: nil
                )
                var blob = Data([Self.markerSecureEnclave])
                blob.append(priv.dataRepresentation)
                return (blob, priv.publicKey.derRepresentation, true)
            } catch {
                // On ad-hoc macOS builds Secure Enclave key creation fails with entitlement error (-34018).
                let nsErr = error as NSError
                if nsErr.code == Int(errSecMissingEntitlement) {
                    throw KeychainError.biometricStorageUnavailable
                }
                throw error
            }
        }

        // Software P-256 fallback (e.g. iOS Simulator or non-T2 Intel Mac), still sealed in Keychain only.
        let priv = P256.Signing.PrivateKey()
        var blob = Data([Self.markerSoftwareP256])
        blob.append(priv.rawRepresentation)
        return (blob, priv.publicKey.derRepresentation, false)
    }

    private func createBiometricPrivateKey() throws -> (blob: Data, spkiDER: Data, isHardware: Bool) {
        if SecureEnclave.isAvailable {
            var error: Unmanaged<CFError>?
            guard let accessControl = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                [.privateKeyUsage, .biometryCurrentSet],
                &error
            ) else {
                let detail = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "SecAccessControlCreateWithFlags failed"
                throw HardwareKeyError.keyGenerationFailed("Could not create Secure Enclave biometric ACL: \(detail)")
            }
            do {
                let priv = try SecureEnclave.P256.Signing.PrivateKey(
                    compactRepresentable: false,
                    accessControl: accessControl,
                    authenticationContext: nil
                )
                var blob = Data([Self.markerSecureEnclave])
                blob.append(priv.dataRepresentation)
                return (blob, priv.publicKey.derRepresentation, true)
            } catch {
                let nsErr = error as NSError
                if nsErr.code == Int(errSecMissingEntitlement) {
                    throw KeychainError.biometricStorageUnavailable
                }
                if nsErr.domain == LAErrorDomain,
                   nsErr.code == LAError.biometryNotAvailable.rawValue
                    || nsErr.code == LAError.biometryNotEnrolled.rawValue
                {
                    throw HardwareKeyError.biometricKeyUnavailable
                }
                throw error
            }
        }

        // Non-Secure-Enclave fallback (e.g. Simulator): still requires `.biometryCurrentSet` Keychain ACL.
        let priv = P256.Signing.PrivateKey()
        var blob = Data([Self.markerSoftwareP256])
        blob.append(priv.rawRepresentation)
        return (blob, priv.publicKey.derRepresentation, false)
    }

    /// Returns `true` when biometry is enrolled and ready, `false` ONLY for explicitly supported
    /// unavailable/unenrolled states, and throws fail-closed on temporary biometric lockout or
    /// unexpected LocalAuthentication errors so pairing never silently downgrades.
    private func checkBiometryEnrollment() throws -> Bool {
        let context = LAContext()
        var err: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            return true
        }
        guard let err else {
            return false
        }
        if err.domain == LAErrorDomain {
            switch err.code {
            case LAError.biometryNotAvailable.rawValue,
                 LAError.biometryNotEnrolled.rawValue,
                 LAError.passcodeNotSet.rawValue:
                return false
            case LAError.biometryLockout.rawValue:
                throw HardwareKeyError.keyGenerationFailed(
                    "Face ID / Touch ID is temporarily locked out. Unlock with your passcode and try pairing again."
                )
            default:
                break
            }
        }
        throw HardwareKeyError.keyGenerationFailed(
            "Biometric enrollment check failed: \(err.localizedDescription)"
        )
    }

    // MARK: - Keychain Persistence Helpers

    private func keyAccount(for kind: DeskHardwareKeyKind, claimId: UUID) -> String {
        "\(kind.rawValue).\(claimId.uuidString)"
    }

    private func publicKeyAccount(for kind: DeskHardwareKeyKind, claimId: UUID) -> String {
        "\(kind.rawValue).\(claimId.uuidString).pub"
    }

    private func currentActiveClaimId() -> UUID? {
        if let synced = sessionLock.withLock({ hasSyncedActiveClaimId ? Optional(cachedActiveClaimId) : nil }) {
            return synced
        }
        guard let data = try? loadItem(account: Self.activeClaimAccount, biometricPrompt: nil),
              let raw = String(data: data, encoding: .utf8),
              let id = UUID(uuidString: raw)
        else {
            return nil
        }
        return id
    }

    private func saveActiveClaimId(_ claimId: UUID) throws {
        let data = Data(claimId.uuidString.utf8)
        let matchQuery = baseQuery(account: Self.activeClaimAccount)
        let updateAttrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw mapKeychainStatus(updateStatus)
        }
        var addQuery = matchQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw mapKeychainStatus(addStatus)
        }
    }

    private func activeKeyAccount(for kind: DeskHardwareKeyKind) -> String {
        if let active = currentActiveClaimId() {
            return keyAccount(for: kind, claimId: active)
        }
        return kind.rawValue
    }

    private func activePublicKeyAccount(for kind: DeskHardwareKeyKind) -> String {
        if let active = currentActiveClaimId() {
            return publicKeyAccount(for: kind, claimId: active)
        }
        return "\(kind.rawValue).pub"
    }

    private func deleteClaimKeys(claimId: UUID) {
        for kind in DeskHardwareKeyKind.allCases {
            try? deleteItem(account: keyAccount(for: kind, claimId: claimId))
            try? deleteItem(account: publicKeyAccount(for: kind, claimId: claimId))
        }
    }

    private func baseQuery(account: String) -> [String: Any] {
        baseQuery(account: account, service: service)
    }

    private func baseQuery(account: String, service: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = kCFBooleanTrue as Any
        }
        return query
    }

    private func saveKeyBlob(_ data: Data, account: String, requireBiometryOnItem: Bool) throws {
        try deleteItem(account: account)
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data

        if requireBiometryOnItem {
            var error: Unmanaged<CFError>?
            guard let ac = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                .biometryCurrentSet,
                &error
            ) else {
                let detail = (error?.takeRetainedValue() as Error?)?.localizedDescription ?? "SecAccessControlCreateWithFlags failed"
                throw HardwareKeyError.keyGenerationFailed("Could not create biometric Keychain ACL: \(detail)")
            }
            query[kSecAttrAccessControl as String] = ac
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }

        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw mapKeychainStatus(status)
        }
    }

    private func savePublicKeyDER(_ data: Data, account: String) throws {
        try deleteItem(account: account)
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw mapKeychainStatus(status)
        }
    }

    private func loadItem(
        account: String,
        biometricPrompt: String?,
        authenticationContext: LAContext? = nil
    ) throws -> Data? {
        guard let data = try loadItem(account: account, service: service, biometricPrompt: biometricPrompt, authenticationContext: authenticationContext) else {
            guard let legacyService,
                  let legacyData = try loadItem(
                      account: account,
                      service: legacyService,
                      biometricPrompt: biometricPrompt,
                      authenticationContext: authenticationContext
                  )
            else {
                return nil
            }
            do {
                try saveMigratedItem(legacyData, account: account, requiresBiometry: isBiometricPrivateAccount(account))
                try deleteItem(account: account, service: legacyService)
            } catch {
            }
            return legacyData
        }
        return data
    }

    private func loadItem(
        account: String,
        service: String,
        biometricPrompt: String?,
        authenticationContext: LAContext?
    ) throws -> Data? {
        var query = baseQuery(account: account, service: service)
        query[kSecReturnData as String] = kCFBooleanTrue as Any
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if let authenticationContext {
            query[kSecUseAuthenticationContext as String] = authenticationContext
        } else if let biometricPrompt {
            let context = LAContext()
            context.localizedReason = biometricPrompt
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw mapKeychainStatus(status)
        }
        guard let data = result as? Data else {
            throw KeychainError.invalidData
        }
        return data
    }

    private func deleteItem(account: String) throws {
        try deleteItem(account: account, service: service)
        if let legacyService {
            try deleteItem(account: account, service: legacyService)
        }
    }

    private func deleteItem(account: String, service: String) throws {
        let status = SecItemDelete(baseQuery(account: account, service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement else {
            throw mapKeychainStatus(status)
        }
    }

    private func isBiometricPrivateAccount(_ account: String) -> Bool {
        account == DeskHardwareKeyKind.biometric.rawValue ||
            account.hasPrefix("\(DeskHardwareKeyKind.biometric.rawValue).") && !account.hasSuffix(".pub")
    }

    private func saveMigratedItem(_ data: Data, account: String, requiresBiometry: Bool) throws {
        try deleteItem(account: account, service: service)
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        if requiresBiometry {
            var error: Unmanaged<CFError>?
            guard let accessControl = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                .biometryCurrentSet,
                &error
            ) else {
                let code = (error?.takeRetainedValue() as Error? as NSError?)?.code ?? -1
                throw KeychainError.accessControlFailed(Int32(code))
            }
            query[kSecAttrAccessControl as String] = accessControl
        } else {
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw mapKeychainStatus(status)
        }
    }

    private func mapKeychainStatus(_ status: OSStatus) -> KeychainError {
        switch status {
        case errSecMissingEntitlement:
            return .biometricStorageUnavailable
        case errSecUserCanceled:
            return .userCancelled
        case errSecNotAvailable:
            return .biometryUnavailable
        case errSecAuthFailed:
            return .authFailed
        case errSecItemNotFound:
            return .itemNotFound
        default:
            return .osStatus(status)
        }
    }

    private func mapSigningError(_ error: Error, kind: DeskHardwareKeyKind) -> HardwareKeyError {
        let nsErr = error as NSError
        if nsErr.domain == LAErrorDomain {
            switch nsErr.code {
            case LAError.userCancel.rawValue, LAError.systemCancel.rawValue, LAError.appCancel.rawValue:
                return .userCancelled
            case LAError.authenticationFailed.rawValue:
                return .authFailed
            case LAError.biometryNotAvailable.rawValue, LAError.biometryNotEnrolled.rawValue, LAError.biometryLockout.rawValue:
                return .biometricKeyUnavailable
            default:
                break
            }
        }
        if nsErr.code == Int(errSecUserCanceled) {
            return .userCancelled
        }
        if nsErr.code == Int(errSecAuthFailed) {
            return .authFailed
        }
        if nsErr.code == Int(errSecMissingEntitlement) {
            return .biometricKeyUnavailable
        }
        if kind == .biometric && (nsErr.code == Int(errSecItemNotFound) || nsErr.code == Int(errSecDecode)) {
            return .keyNotFound(.biometric)
        }
        return .signingFailed(error.localizedDescription)
    }
}
