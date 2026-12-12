import Foundation
import Security
import Testing
@testable import DeskCore

final class InMemorySecretStore: DeskSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [DeskSecretKey: Data] = [:]
    var biometricPromptCount = 0
    var failBiometry = false
    var saveErrorByKey: [DeskSecretKey: Error] = [:]
    var loadErrorByKey: [DeskSecretKey: Error] = [:]

    func save(_ data: Data, for key: DeskSecretKey) throws {
        lock.lock()
        defer { lock.unlock() }
        if let err = saveErrorByKey[key] {
            throw err
        }
        storage[key] = data
    }

    func load(for key: DeskSecretKey, biometricPrompt: String?) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        if let err = loadErrorByKey[key] {
            throw err
        }
        if key.requiresBiometry {
            biometricPromptCount += 1
            if failBiometry {
                throw KeychainError.userCancelled
            }
        }
        return storage[key]
    }

    func hasStoredValue(for key: DeskSecretKey) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage[key] != nil
    }

    func delete(for key: DeskSecretKey) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }

    func deleteAll() throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeAll()
    }
}

@Suite("DeskAuthManager")
struct DeskAuthManagerTests {
    @Test("Keychain query specs enforce biometryCurrentSet for localUnlockSecret only")
    func keychainQuerySpecsEnforceBiometryCurrentSetForLocalUnlockSecretOnly() {
        let store = KeychainSecretStore(service: "dev.jn04.desk.ios")

        let bearerSpec = store.querySpec(for: .bearerToken)
        #expect(!bearerSpec.requiresBiometryCurrentSet)
        #expect(!bearerSpec.synchronizable)
        #expect(bearerSpec.accessibleAttribute == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))

        let localSpec = store.querySpec(for: .localUnlockSecret)
        #expect(localSpec.requiresBiometryCurrentSet)
        #expect(!localSpec.synchronizable)
        #expect(localSpec.accessibleAttribute == (kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String))
    }

    @Test("Keychain store reads and migrates a legacy iOS service")
    func keychainStoreMigratesLegacyService() throws {
        let currentService = "dev.jn04.desk.tests.current.\(UUID().uuidString)"
        let legacyService = "dev.jn04.desk.tests.legacy.\(UUID().uuidString)"
        let value = Data("legacy-pairing-value".utf8)
        let account = DeskSecretKey.bearerToken.rawValue

        func query(service: String) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            ]
        }

        defer {
            _ = SecItemDelete(query(service: currentService) as CFDictionary)
            _ = SecItemDelete(query(service: legacyService) as CFDictionary)
        }

        var legacyQuery = query(service: legacyService)
        legacyQuery[kSecValueData as String] = value
        legacyQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(legacyQuery as CFDictionary, nil)
        if addStatus == errSecNotAvailable || addStatus == errSecInteractionNotAllowed || addStatus == errSecMissingEntitlement {
            return
        }
        #expect(addStatus == errSecSuccess)

        let store = KeychainSecretStore(service: currentService, legacyService: legacyService)
        #expect(try store.load(for: .bearerToken, biometricPrompt: nil) == value)

        var currentRead: AnyObject?
        var currentQuery = query(service: currentService)
        currentQuery[kSecReturnData as String] = kCFBooleanTrue as Any
        currentQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        #expect(SecItemCopyMatching(currentQuery as CFDictionary, &currentRead) == errSecSuccess)
        #expect(currentRead as? Data == value)
        #expect(SecItemCopyMatching(query(service: legacyService) as CFDictionary, nil) == errSecItemNotFound)
    }

    @Test("Keychain hardware store normalizes legacy service names")
    func keychainHardwareStoreNormalizesLegacyServiceNames() {
        let store = KeychainHardwareKeyStore(
            service: "com.example.desk.ios",
            legacyService: "dev.jn04.desk.ios"
        )
        #expect(store.service == "com.example.desk.ios.hwkeys")
        #expect(store.legacyService == "dev.jn04.desk.ios.hwkeys")
    }

    @Test("Pairing input parses fragment URL and raw code, rejects invalid")
    func pairingInputParsesFragmentURLAndRawCode() {
        let fallback = URL(string: "https://desk.example.ts.net/")!
        let fromURL = DeskAuthManager.parsePairingInput(
            raw: "https://desk.example.ts.net/#pair=AbCdEfGhIjKlMnOpQrStUvWx1234",
            fallbackServerURL: fallback
        )
        #expect(fromURL?.code == "AbCdEfGhIjKlMnOpQrStUvWx1234")
        #expect(fromURL?.serverURL.absoluteString == "https://desk.example.ts.net/")

        let fromRaw = DeskAuthManager.parsePairingInput(
            raw: "  AbCdEfGhIjKlMnOpQrStUvWx1234  ",
            fallbackServerURL: fallback
        )
        #expect(fromRaw?.code == "AbCdEfGhIjKlMnOpQrStUvWx1234")
        #expect(fromRaw?.serverURL == fallback)

        #expect(DeskAuthManager.parsePairingInput(raw: "too-short", fallbackServerURL: fallback) == nil)
        #expect(DeskAuthManager.parsePairingInput(raw: "AbCdEfGhIjKlMnOp\nQrSt", fallbackServerURL: fallback) == nil)
    }

    @Test("Scanned QR resolution auto-pairs full Tailscale URLs and guards incomplete or unsafe QR codes")
    func scannedPairingResolution() {
        let fullQR = "https://my-mac.ts.net/#pair=AbCdEfGhIjKlMnOpQrStUvWx1234"
        #expect(
            DeskAuthManager.resolveScannedPairing(raw: fullQR, currentServerURLText: "")
                == .readyToPair(
                    serverURLText: "https://my-mac.ts.net/",
                    code: "AbCdEfGhIjKlMnOpQrStUvWx1234"
                )
        )

        #expect(
            DeskAuthManager.resolveScannedPairing(
                raw: "AbCdEfGhIjKlMnOpQrStUvWx1234",
                currentServerURLText: "https://my-mac.ts.net/"
            )
                == .readyToPair(
                    serverURLText: "https://my-mac.ts.net/",
                    code: "AbCdEfGhIjKlMnOpQrStUvWx1234"
                )
        )

        #expect(
            DeskAuthManager.resolveScannedPairing(raw: "AbCdEfGhIjKlMnOpQrStUvWx1234", currentServerURLText: "")
                == .needsServerURL(code: "AbCdEfGhIjKlMnOpQrStUvWx1234")
        )

        #expect(
            DeskAuthManager.resolveScannedPairing(
                raw: "http://evil.example.com/#pair=AbCdEfGhIjKlMnOpQrStUvWx1234",
                currentServerURLText: ""
            ) == .invalid
        )
        #expect(DeskAuthManager.resolveScannedPairing(raw: "not-a-code", currentServerURLText: "") == .invalid)
    }

    @Test("Biometric read, volatile TTL expiry, and unpair cleanup")
    func biometricReadAndVolatileTTLExpiryAndUnpair() async throws {
        let secretStore = InMemorySecretStore()
        final class ClockBox: @unchecked Sendable {
            var current = Date(timeIntervalSince1970: 1_000_000)
        }
        let clock = ClockBox()
        let manager = DeskAuthManager(secretStore: secretStore, now: { clock.current })

        let server = URL(string: "https://desk.example.ts.net/")!
        let device = PairedDeviceSummary(id: "dev-1", label: "Owner's iPhone", pairedAt: 1, lastUsedAt: 1, expiresAt: 9999999999999)
        try await manager.savePairing(
            serverURL: server,
            bearerToken: "bearer-token-1234567890",
            localUnlockSecret: "biometric-secret-1234567890",
            device: device
        )

        let loaded = await manager.loadPersistedState()
        #expect(loaded?.bearerToken == "bearer-token-1234567890")
        #expect(secretStore.biometricPromptCount == 0)

        let secret = try await manager.readBiometricLocalUnlockSecret()
        #expect(secret == "biometric-secret-1234567890")
        #expect(secretStore.biometricPromptCount == 1)

        let expiryMs = (clock.current.timeIntervalSince1970 + 900) * 1000
        await manager.setLocalUnlockSession(token: "unlock-tok-abcdef123456", expiresAtEpochMs: expiryMs)
        let active = await manager.activeLocalUnlockToken()
        #expect(active == "unlock-tok-abcdef123456")

        clock.current = Date(timeIntervalSince1970: 1_000_901)
        let expired = await manager.activeLocalUnlockToken()
        #expect(expired == nil)

        try await manager.unpair()
        let isPairedAfter = await manager.isPaired()
        #expect(!isPairedAfter)
    }

    @Test("Ad-hoc macOS pairing discards localUnlockSecret fail-closed when biometric storage is unavailable")
    func adHocMacPairingDiscardsLocalUnlockSecretFailClosed() async throws {
        let secretStore = InMemorySecretStore()
        // Pre-seed a stale localUnlockSecret to prove it gets wiped cleanly.
        try secretStore.save(Data("stale-secret".utf8), for: .localUnlockSecret)
        secretStore.saveErrorByKey[.localUnlockSecret] = KeychainError.biometricStorageUnavailable

        let manager = DeskAuthManager(secretStore: secretStore)
        let server = URL(string: "https://desk.example.ts.net/")!
        let device = PairedDeviceSummary(
            id: "dev-mac-1",
            label: "Owner's MacBook Pro",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999
        )

        let sealedLocal = try await manager.savePairing(
            serverURL: server,
            bearerToken: "bearer-token-adhoc-1234567890",
            localUnlockSecret: "secret-that-must-be-discarded",
            device: device
        )

        #expect(!sealedLocal)
        let isPaired = await manager.isPaired()
        #expect(isPaired)
        let persisted = await manager.loadPersistedState()
        #expect(persisted?.serverURL == server)
        #expect(persisted?.bearerToken == "bearer-token-adhoc-1234567890")
        #expect(persisted?.device == device)
        #expect(!secretStore.hasStoredValue(for: .localUnlockSecret))

        // Reading localUnlockSecret MUST fail closed so local:true Spaces remain locked.
        await #expect(throws: AuthStateError.missingLocalUnlockSecret) {
            _ = try await manager.readBiometricLocalUnlockSecret()
        }

        // When a pairing expects a sealed unlock secret and MacKeychainSecretStore reports
        // biometricStorageUnavailable on load, it surfaces cleanly without being swallowed.
        secretStore.saveErrorByKey = [:]
        _ = try await manager.savePairing(
            serverURL: server,
            bearerToken: "bearer-token-signed-1234567890",
            localUnlockSecret: "sealed-secret-1234",
            device: device
        )
        secretStore.loadErrorByKey[.localUnlockSecret] = KeychainError.biometricStorageUnavailable
        await #expect(throws: KeychainError.biometricStorageUnavailable) {
            _ = try await manager.readBiometricLocalUnlockSecret()
        }
    }

    @Test("Unexpected Keychain errors during savePairing still roll back atomically")
    func unexpectedKeychainErrorsStillRollBackAtomically() async throws {
        let secretStore = InMemorySecretStore()
        secretStore.saveErrorByKey[.localUnlockSecret] = KeychainError.osStatus(-25308)

        let manager = DeskAuthManager(secretStore: secretStore)
        let server = URL(string: "https://desk.example.ts.net/")!

        await #expect(throws: KeychainError.osStatus(-25308)) {
            _ = try await manager.savePairing(
                serverURL: server,
                bearerToken: "bearer-token-should-not-persist",
                localUnlockSecret: "biometric-secret-1234567890",
                device: nil
            )
        }

        let isPaired = await manager.isPaired()
        #expect(!isPaired)
        #expect(!secretStore.hasStoredValue(for: .bearerToken))
        #expect(!secretStore.hasStoredValue(for: .serverURL))
        #expect(!secretStore.hasStoredValue(for: .localUnlockSecret))
    }
}
