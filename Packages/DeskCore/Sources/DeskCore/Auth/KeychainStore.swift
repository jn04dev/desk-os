import Foundation
import LocalAuthentication
import Security

public enum DeskSecretKey: String, Sendable, CaseIterable {
    /// Single crash-atomic JSON record binding server URL, bearer token, device metadata, and active hardware key claim ID.
    case activePairing = "desk.device.active_pairing"
    case bearerToken = "desk.device.bearer_token"
    case serverURL = "desk.device.server_url"
    case deviceSummary = "desk.device.summary"
    /// Stored strictly in biometric-protected Keychain (`biometryCurrentSet`). Never in UserDefaults or plain Keychain.
    case localUnlockSecret = "desk.device.local_unlock_secret"

    public var requiresBiometry: Bool {
        self == .localUnlockSecret
    }
}

public enum KeychainError: Error, Equatable, LocalizedError, Sendable {
    case biometryUnavailable
    /// Thrown on unsigned/ad-hoc macOS builds when Data Protection Keychain (`errSecMissingEntitlement`)
    /// is unavailable for biometric-protected `localUnlockSecret`. Callers MUST discard `localUnlockSecret`
    /// rather than downgrading storage to Login Keychain or disk.
    case biometricStorageUnavailable
    case authFailed
    case userCancelled
    case itemNotFound
    case accessControlFailed(Int32)
    case osStatus(Int32)
    case invalidData

    public var errorDescription: String? {
        switch self {
        case .biometryUnavailable:
            return "Face ID or Touch ID is required to protect private local Space access."
        case .biometricStorageUnavailable:
            return "Private local Spaces require a team-signed macOS build; non-private Spaces work normally."
        case .authFailed:
            return "Face ID authentication failed. Please try again."
        case .userCancelled:
            return "Face ID authentication was cancelled."
        case .itemNotFound:
            return "Stored credential not found."
        case .accessControlFailed(let code):
            return "Failed to create biometric Keychain access control (\(code))."
        case .osStatus(let code):
            return "Keychain operation failed with status \(code)."
        case .invalidData:
            return "Stored credential could not be decoded."
        }
    }
}

public protocol DeskSecretStore: Sendable {
    func save(_ data: Data, for key: DeskSecretKey) throws
    func load(for key: DeskSecretKey, biometricPrompt: String?) throws -> Data?
    func delete(for key: DeskSecretKey) throws
    func deleteAll() throws
}

/// Inspectable query builder so unit tests can assert exact Security framework flags without needing iOS hardware Keychain.
public struct KeychainQuerySpec: Equatable, Sendable {
    public let service: String
    public let account: String
    public let synchronizable: Bool
    public let requiresBiometryCurrentSet: Bool
    public let accessibleAttribute: String

    public init(service: String, key: DeskSecretKey) {
        self.service = service
        self.account = key.rawValue
        self.synchronizable = false
        self.requiresBiometryCurrentSet = key.requiresBiometry
        if key.requiresBiometry {
            self.accessibleAttribute = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String
        } else {
            self.accessibleAttribute = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        }
    }
}

/// Production Apple Keychain store with Face-ID-bound Secure Enclave access control for `localUnlockSecret`.
public final class KeychainSecretStore: DeskSecretStore, @unchecked Sendable {
    public let service: String
    public let legacyService: String?

    public init(service: String = "dev.jn04.desk.ios", legacyService: String? = nil) {
        self.service = service
        self.legacyService = legacyService.flatMap { $0 == service ? nil : $0 }
    }

    public func querySpec(for key: DeskSecretKey) -> KeychainQuerySpec {
        KeychainQuerySpec(service: service, key: key)
    }

    public func save(_ data: Data, for key: DeskSecretKey) throws {
        try save(data, for: key, service: service)
    }

    private func save(_ data: Data, for key: DeskSecretKey, service: String) throws {
        if !key.requiresBiometry {
            // Update in place atomically when the item already exists so crashes never leave a deleted gap.
            let matchQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: key.rawValue,
                kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            ]
            let updateAttrs: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]
            let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttrs as CFDictionary)
            if updateStatus == errSecSuccess {
                return
            }
            if updateStatus != errSecItemNotFound {
                throw mapStatus(updateStatus)
            }
        } else {
            // Biometric items are recreated cleanly so `.biometryCurrentSet` ACL cannot linger stale.
            try? delete(for: key, service: service)
        }

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecValueData as String: data,
        ]

        if key.requiresBiometry {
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
            throw mapStatus(status)
        }
    }

    public func load(for key: DeskSecretKey, biometricPrompt: String?) throws -> Data? {
        guard let data = try loadData(for: key, service: service, biometricPrompt: biometricPrompt) else {
            guard let legacyService, let legacyData = try loadData(for: key, service: legacyService, biometricPrompt: biometricPrompt) else {
                return nil
            }
            do {
                try save(legacyData, for: key, service: service)
                try delete(for: key, service: legacyService)
            } catch {
            }
            return legacyData
        }
        return data
    }

    private func loadData(for key: DeskSecretKey, service: String, biometricPrompt: String?) throws -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecReturnData as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        if key.requiresBiometry {
            let context = LAContext()
            context.localizedReason = biometricPrompt ?? "Unlock private local Spaces on Desk"
            query[kSecUseAuthenticationContext as String] = context
        }

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw mapStatus(status)
        }
        guard let data = result as? Data else {
            throw KeychainError.invalidData
        }
        return data
    }

    public func delete(for key: DeskSecretKey) throws {
        try delete(for: key, service: service)
        if let legacyService {
            try delete(for: key, service: legacyService)
        }
    }

    private func delete(for key: DeskSecretKey, service: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw mapStatus(status)
        }
    }

    public func deleteAll() throws {
        for key in DeskSecretKey.allCases {
            try delete(for: key)
        }
    }

    private func mapStatus(_ status: OSStatus) -> KeychainError {
        switch status {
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
}
