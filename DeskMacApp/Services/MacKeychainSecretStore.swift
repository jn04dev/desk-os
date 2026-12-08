import DeskCore
import Foundation
import LocalAuthentication
import Security

/// macOS Keychain secret store enforcing hardware-backed Data Protection Keychain for `localUnlockSecret`,
/// with a device-local `0600` symlink-protected fallback file for non-biometric pairing metadata on ad-hoc builds.
///
/// Hard security invariants:
/// 1. `localUnlockSecret` is NEVER stored in `UserDefaults`, plaintext files, or the ordinary Login Keychain.
/// 2. `localUnlockSecret` is stored STRICTLY in macOS Data Protection Keychain (`kSecUseDataProtectionKeychain: true`)
///    protected by `SecAccessControlCreateWithFlags(..., .biometryCurrentSet)` on Touch ID Macs (e.g. 2019 Intel MacBook Pro)
///    or `.userPresence` on Macs without Touch ID (e.g. M4 Mac mini or clamshell MacBook Pro).
/// 3. Fail closed: if Data Protection Keychain returns `errSecMissingEntitlement` (-34018) on an unsigned/ad-hoc build,
///    saving or loading `localUnlockSecret` throws `KeychainError.biometricStorageUnavailable` instead of downgrading storage.
///    `DeskAuthManager.savePairing` catches that exact error, discards `localUnlockSecret`, and finishes bearer pairing
///    so non-private Spaces work normally while `local: true` Spaces remain strictly locked.
/// 4. Non-biometric items (`bearerToken`, `serverURL`, `deviceSummary`) prefer Data Protection Keychain on signed builds,
///    and on ad-hoc builds (-34018) persist in `~/Library/Application Support/<service>/pairing.v1.json` (0700 dir, 0600 file,
///    `O_NOFOLLOW`, `isExcludedFromBackup = true`) so updating `Desk.app` (new ad-hoc cdhash) never forces re-pairing.
public final class MacKeychainSecretStore: DeskSecretStore, @unchecked Sendable {
    public let service: String
    private let coordinator: MacSecretStoreCoordinator

    public init(
        service: String = "dev.jn04.desk.mac",
        fallbackDirectoryURL: URL? = nil
    ) {
        self.service = service
        let dirURL = fallbackDirectoryURL ?? PairingFileFallbackStore.defaultDirectoryURL(service: service)
        let driver = AppleMacKeychainDriver(service: service)
        let fallbackStore = PairingFileFallbackStore(directoryURL: dirURL)
        self.coordinator = MacSecretStoreCoordinator(
            driver: driver,
            fallbackFileStore: fallbackStore,
            service: service
        )
    }

    public static func authMethodLabel() -> String {
        let context = LAContext()
        var err: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            switch context.biometryType {
            case .touchID: return "Touch ID"
            case .opticID: return "Optic ID"
            case .faceID: return "Face ID"
            default: return "Biometrics"
            }
        }
        return "Mac Password"
    }

    public static func authSymbolName() -> String {
        let context = LAContext()
        var err: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            return context.biometryType == .touchID ? "touchid" : "faceid"
        }
        return "lock.shield"
    }

    public func save(_ data: Data, for key: DeskSecretKey) throws {
        try coordinator.save(data, for: key)
    }

    public func load(for key: DeskSecretKey, biometricPrompt: String?) throws -> Data? {
        try coordinator.load(for: key, biometricPrompt: biometricPrompt)
    }

    public func delete(for key: DeskSecretKey) throws {
        try coordinator.delete(for: key)
    }

    public func deleteAll() throws {
        try coordinator.deleteAll()
    }
}

private final class AppleMacKeychainDriver: MacKeychainDriver, @unchecked Sendable {
    private let service: String

    init(service: String) {
        self.service = service
    }

    func addDataProtection(_ data: Data, for key: DeskSecretKey) -> OSStatus {
        var dpQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain as String: kCFBooleanTrue as Any,
            kSecValueData as String: data,
        ]

        if key.requiresBiometry {
            let flags = preferredAccessControlFlags()
            var error: Unmanaged<CFError>?
            guard let accessControl = SecAccessControlCreateWithFlags(
                kCFAllocatorDefault,
                kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                flags,
                &error
            ) else {
                let code = (error?.takeRetainedValue() as Error? as NSError?)?.code ?? Int(errSecParam)
                return OSStatus(truncatingIfNeeded: code)
            }
            dpQuery[kSecAttrAccessControl as String] = accessControl
        } else {
            dpQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }

        return SecItemAdd(dpQuery as CFDictionary, nil)
    }

    func loadDataProtection(for key: DeskSecretKey, biometricPrompt: String?) -> MacKeychainLoadResult {
        var dpQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain as String: kCFBooleanTrue as Any,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if key.requiresBiometry {
            let context = LAContext()
            context.localizedReason = biometricPrompt ?? "Unlock private local Spaces on Desk"
            dpQuery[kSecUseAuthenticationContext as String] = context
        }

        var dpResult: AnyObject?
        let dpStatus = SecItemCopyMatching(dpQuery as CFDictionary, &dpResult)
        guard dpStatus == errSecSuccess else {
            return .status(dpStatus)
        }
        guard let data = dpResult as? Data else {
            return .status(errSecDecode)
        }
        return .found(data)
    }

    func deleteDataProtection(for key: DeskSecretKey) -> OSStatus {
        let dpQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseDataProtectionKeychain as String: kCFBooleanTrue as Any,
        ]
        return SecItemDelete(dpQuery as CFDictionary)
    }

    func loadLegacyLogin(for key: DeskSecretKey) -> MacKeychainLoadResult {
        guard !key.requiresBiometry else {
            return .status(errSecMissingEntitlement)
        }
        // Strictly non-interactive so an ad-hoc build with a rotated cdhash never triggers
        // macOS Login Keychain password popups on launch.
        let nonInteractiveContext = LAContext()
        nonInteractiveContext.interactionNotAllowed = true

        let loginQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseAuthenticationContext as String: nonInteractiveContext,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var loginResult: AnyObject?
        let loginStatus = SecItemCopyMatching(loginQuery as CFDictionary, &loginResult)
        guard loginStatus == errSecSuccess else {
            return .status(loginStatus)
        }
        guard let data = loginResult as? Data else {
            return .status(errSecDecode)
        }
        return .found(data)
    }

    func deleteLegacyLogin(for key: DeskSecretKey) -> OSStatus {
        let nonInteractiveContext = LAContext()
        nonInteractiveContext.interactionNotAllowed = true

        let loginQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecUseAuthenticationContext as String: nonInteractiveContext,
        ]
        return SecItemDelete(loginQuery as CFDictionary)
    }

    private func preferredAccessControlFlags() -> SecAccessControlCreateFlags {
        let context = LAContext()
        var err: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            return .biometryCurrentSet
        }
        return .userPresence
    }
}
