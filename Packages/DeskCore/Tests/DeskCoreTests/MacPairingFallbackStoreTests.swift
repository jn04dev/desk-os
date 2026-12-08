import Darwin
import Foundation
import Security
import Testing
@testable import DeskCore

private final class MockMacKeychainDriver: MacKeychainDriver, @unchecked Sendable {
    private let lock = NSLock()
    var dataProtectionAvailable = false
    /// Simulates real macOS ad-hoc Hardened Runtime Security.framework behavior where
    /// `SecItemAdd` / `SecItemDelete` return `errSecMissingEntitlement` (-34018) while
    /// `SecItemCopyMatching` returns `errSecItemNotFound` (-25300).
    var adHocLoadReturnsItemNotFound = false
    var dpStorage: [DeskSecretKey: Data] = [:]
    var loginStorage: [DeskSecretKey: Data] = [:]
    var loginReadErrorByKey: [DeskSecretKey: OSStatus] = [:]
    var loginDeleteErrorByKey: [DeskSecretKey: OSStatus] = [:]

    var dpAddCalls: [DeskSecretKey] = []
    var dpLoadCalls: [DeskSecretKey] = []
    var loginLoadCalls: [DeskSecretKey] = []
    var loginDeleteCalls: [DeskSecretKey] = []

    func addDataProtection(_ data: Data, for key: DeskSecretKey) -> OSStatus {
        lock.withLock {
            dpAddCalls.append(key)
            guard dataProtectionAvailable else {
                return errSecMissingEntitlement
            }
            dpStorage[key] = data
            return errSecSuccess
        }
    }

    func loadDataProtection(for key: DeskSecretKey, biometricPrompt: String?) -> MacKeychainLoadResult {
        lock.withLock {
            dpLoadCalls.append(key)
            guard dataProtectionAvailable else {
                return .status(adHocLoadReturnsItemNotFound ? errSecItemNotFound : errSecMissingEntitlement)
            }
            guard let data = dpStorage[key] else {
                return .status(errSecItemNotFound)
            }
            return .found(data)
        }
    }

    func deleteDataProtection(for key: DeskSecretKey) -> OSStatus {
        lock.withLock {
            guard dataProtectionAvailable else {
                return errSecMissingEntitlement
            }
            let existed = dpStorage.removeValue(forKey: key) != nil
            return existed ? errSecSuccess : errSecItemNotFound
        }
    }

    func loadLegacyLogin(for key: DeskSecretKey) -> MacKeychainLoadResult {
        lock.withLock {
            loginLoadCalls.append(key)
            if let forcedErr = loginReadErrorByKey[key] {
                return .status(forcedErr)
            }
            guard let data = loginStorage[key] else {
                return .status(errSecItemNotFound)
            }
            return .found(data)
        }
    }

    func deleteLegacyLogin(for key: DeskSecretKey) -> OSStatus {
        lock.withLock {
            loginDeleteCalls.append(key)
            if let forcedErr = loginDeleteErrorByKey[key] {
                return forcedErr
            }
            let existed = loginStorage.removeValue(forKey: key) != nil
            return existed ? errSecSuccess : errSecItemNotFound
        }
    }
}

@Suite("MacPairingFallbackStore")
struct MacPairingFallbackStoreTests {
    private func makeTempRoot(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("desk-pairing-fallback-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeDefaults(_ name: String) -> UserDefaults {
        let suiteName = "dev.jn04.desk.tests.macfallback.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test("Enforces 0700 directory, 0600 file, backup exclusion, and clean round-trip + delete/deleteAll")
    func enforcesPermissionsBackupExclusionAndRoundTrip() throws {
        let root = try makeTempRoot("roundtrip")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let store = PairingFileFallbackStore(directoryURL: dirURL)

        let token = Data("bearer-token-abcdef1234567890".utf8)
        let url = Data("https://desk.example.ts.net/".utf8)
        let device = Data(#"{"id":"mac-1","label":"MacBook Pro"}"#.utf8)

        try store.save(token, for: .bearerToken)
        try store.save(url, for: .serverURL)
        try store.save(device, for: .deviceSummary)

        // Verify directory permissions == 0700
        var dirStat = stat()
        #expect(lstat(dirURL.path, &dirStat) == 0)
        #expect((dirStat.st_mode & 0o777) == 0o700)

        // Verify file permissions == 0600
        var fileStat = stat()
        #expect(lstat(store.fileURL.path, &fileStat) == 0)
        #expect((fileStat.st_mode & S_IFMT) == S_IFREG)
        #expect((fileStat.st_mode & 0o777) == 0o600)

        // Verify backup exclusion on the file
        let rv = try store.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(rv.isExcludedFromBackup == true)

        // Round-trip reads
        #expect(try store.load(for: .bearerToken) == token)
        #expect(try store.load(for: .serverURL) == url)
        #expect(try store.load(for: .deviceSummary) == device)

        // Delete one key leaves others intact
        try store.delete(for: .deviceSummary)
        #expect(try store.loadOutcome(for: .deviceSummary) == .keyAbsentInFile)
        #expect(try store.load(for: .bearerToken) == token)
        #expect(try store.load(for: .serverURL) == url)

        // Deleting remaining keys removes the file completely
        try store.delete(for: .bearerToken)
        try store.delete(for: .serverURL)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
        #expect(try store.loadOutcome(for: .bearerToken) == .fileAbsent)

        // Re-save then deleteAll removes the file cleanly
        try store.save(token, for: .bearerToken)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
        try store.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test("Enforces 0700 directory and 0600 file on every read and rejects group/world-writable paths")
    func enforcesPrivatePermissionsOnReadAndRejectsWritableModes() throws {
        let root = try makeTempRoot("perms")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let store = PairingFileFallbackStore(directoryURL: dirURL)
        try store.save(Data("tok-perms".utf8), for: .bearerToken)

        // Broaden dir to 0755 and file to 0644 (readable by others, not writable) -> read must tighten both to 0700/0600.
        #expect(chmod(dirURL.path, 0o755) == 0)
        #expect(chmod(store.fileURL.path, 0o644) == 0)

        #expect(try store.load(for: .bearerToken) == Data("tok-perms".utf8))

        var dirStat = stat()
        #expect(lstat(dirURL.path, &dirStat) == 0)
        #expect((dirStat.st_mode & 0o777) == 0o700)

        var fileStat = stat()
        #expect(lstat(store.fileURL.path, &fileStat) == 0)
        #expect((fileStat.st_mode & 0o777) == 0o600)

        // Group/world-writable file fails closed
        #expect(chmod(store.fileURL.path, 0o666) == 0)
        #expect(throws: PairingFileFallbackError.insecurePermissions) {
            _ = try store.load(for: .bearerToken)
        }
        #expect(chmod(store.fileURL.path, 0o600) == 0)

        // Group/world-writable directory fails closed
        #expect(chmod(dirURL.path, 0o777) == 0)
        #expect(throws: PairingFileFallbackError.insecurePermissions) {
            _ = try store.load(for: .bearerToken)
        }
        #expect(chmod(dirURL.path, 0o700) == 0)
    }

    @Test("Rejects oversized payloads before writing so existing pairing file remains readable")
    func rejectsOversizedWritesWithoutCorruptingExistingFile() throws {
        let root = try makeTempRoot("oversized")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let store = PairingFileFallbackStore(directoryURL: dirURL)
        try store.save(Data("good-token".utf8), for: .bearerToken)

        let oversized = Data(repeating: 0x41, count: PairingFileFallbackStore.maxFileBytes)
        #expect(throws: PairingFileFallbackError.fileTooLarge) {
            try store.save(oversized, for: .deviceSummary)
        }

        // Previous valid pairing file is untouched and still readable.
        #expect(try store.load(for: .bearerToken) == Data("good-token".utf8))
    }

    @Test("Recovers cleanly from corrupt or future-schema pairing JSON on load, save, and delete")
    func recoversFromCorruptOrFutureSchemaJSON() throws {
        let root = try makeTempRoot("corrupt")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let fileStore = PairingFileFallbackStore(directoryURL: dirURL)
        try fileStore.save(Data("initial".utf8), for: .bearerToken)

        // Write malformed JSON
        try Data("{corrupt json".utf8).write(to: fileStore.fileURL)
        #expect(chmod(fileStore.fileURL.path, 0o600) == 0)

        let driver = MockMacKeychainDriver()
        driver.dataProtectionAvailable = false
        driver.loginStorage[.bearerToken] = Data("must-not-resurrect".utf8)
        let coordinator = MacSecretStoreCoordinator(
            driver: driver,
            fallbackFileStore: fileStore,
            service: "test.corrupt",
            defaults: makeDefaults("corrupt")
        )

        // Coordinator treats corrupt file as unpaired nil without crashing or resurrecting legacy Login Keychain.
        #expect(try coordinator.load(for: .bearerToken, biometricPrompt: nil) == nil)
        #expect(driver.loginLoadCalls.isEmpty)

        // Direct save overwrites corrupt file atomically and succeeds.
        try coordinator.save(Data("recovered-token".utf8), for: .bearerToken)
        #expect(try coordinator.load(for: .bearerToken, biometricPrompt: nil) == Data("recovered-token".utf8))

        // Unknown future schema also recovers cleanly on delete and save.
        try Data(#"{"schemaVersion":99,"items":{}}"#.utf8).write(to: fileStore.fileURL)
        #expect(chmod(fileStore.fileURL.path, 0o600) == 0)
        try fileStore.delete(for: .bearerToken)
        #expect(!FileManager.default.fileExists(atPath: fileStore.fileURL.path))
    }

    @Test("Rejects biometric localUnlockSecret unconditionally on save, saveBatch, load, and strips tampered JSON")
    func rejectsBiometricKeysUnconditionally() throws {
        let root = try makeTempRoot("biometric")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let store = PairingFileFallbackStore(directoryURL: dirURL)
        let secret = Data("ultra-sensitive-local-unlock-secret".utf8)

        #expect(throws: KeychainError.biometricStorageUnavailable) {
            try store.save(secret, for: .localUnlockSecret)
        }
        #expect(throws: KeychainError.biometricStorageUnavailable) {
            try store.saveBatch([
                .bearerToken: Data("tok".utf8),
                .localUnlockSecret: secret,
            ])
        }
        #expect(throws: KeychainError.biometricStorageUnavailable) {
            _ = try store.load(for: .localUnlockSecret)
        }
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))

        // Even if someone manually injected `localUnlockSecret` into the JSON file on disk,
        // `load` refuses biometric keys and the next write strips it out.
        try store.save(Data("tok-1".utf8), for: .bearerToken)
        let tamperedJSON = """
        {"items":{"desk.device.bearer_token":"dG9rLTE=","desk.device.local_unlock_secret":"c2VjcmV0"},"schemaVersion":1}
        """
        try Data(tamperedJSON.utf8).write(to: store.fileURL)
        #expect(chmod(store.fileURL.path, 0o600) == 0)

        #expect(throws: KeychainError.biometricStorageUnavailable) {
            _ = try store.load(for: .localUnlockSecret)
        }
        #expect(try store.load(for: .bearerToken) == Data("tok-1".utf8))

        // Saving another key rewrites the JSON without the injected biometric key.
        try store.save(Data("https://example.ts.net/".utf8), for: .serverURL)
        let rawAfter = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!rawAfter.contains(DeskSecretKey.localUnlockSecret.rawValue))
    }

    @Test("Refuses symlinked pairing file and symlinked storage directory (O_NOFOLLOW)")
    func refusesSymlinksOnFileAndDirectory() throws {
        let root = try makeTempRoot("symlink")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Symlinked pairing.v1.json pointing to an innocent target file
        let dir1 = root.appendingPathComponent("dir1", isDirectory: true)
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        #expect(chmod(dir1.path, 0o700) == 0)
        let victim = root.appendingPathComponent("victim.json")
        try Data("original-victim-content".utf8).write(to: victim)

        let symlinkedFile = dir1.appendingPathComponent("pairing.v1.json")
        try FileManager.default.createSymbolicLink(at: symlinkedFile, withDestinationURL: victim)

        let store1 = PairingFileFallbackStore(directoryURL: dir1)
        #expect(throws: PairingFileFallbackError.symlinkRefused) {
            _ = try store1.load(for: .bearerToken)
        }
        #expect(throws: PairingFileFallbackError.symlinkRefused) {
            try store1.save(Data("attacker".utf8), for: .bearerToken)
        }
        #expect(throws: PairingFileFallbackError.symlinkRefused) {
            try store1.deleteAll()
        }
        // Victim file untouched
        #expect(try String(contentsOf: victim, encoding: .utf8) == "original-victim-content")

        // 2. Symlinked directory
        let realDir = root.appendingPathComponent("real-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        #expect(chmod(realDir.path, 0o700) == 0)
        let symlinkedDir = root.appendingPathComponent("sym-dir", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: symlinkedDir, withDestinationURL: realDir)

        let store2 = PairingFileFallbackStore(directoryURL: symlinkedDir)
        #expect(throws: PairingFileFallbackError.symlinkRefused) {
            _ = try store2.load(for: .bearerToken)
        }
        #expect(throws: PairingFileFallbackError.symlinkRefused) {
            try store2.save(Data("tok".utf8), for: .bearerToken)
        }

        // 3. Dangling symlink at directory path
        let danglingDir = root.appendingPathComponent("dangling-dir", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            atPath: danglingDir.path,
            withDestinationPath: root.appendingPathComponent("does-not-exist").path
        )
        let store3 = PairingFileFallbackStore(directoryURL: danglingDir)
        #expect(throws: PairingFileFallbackError.symlinkRefused) {
            _ = try store3.load(for: .bearerToken)
        }
        #expect(throws: PairingFileFallbackError.symlinkRefused) {
            try store3.save(Data("tok".utf8), for: .bearerToken)
        }
    }

    @Test("Coordinator keeps Data Protection Keychain primary on signed builds, scrubs fallback on save/delete, and never queries Login Keychain")
    func coordinatorPrefersDataProtectionOnSignedBuilds() throws {
        let root = try makeTempRoot("signed")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let fileStore = PairingFileFallbackStore(directoryURL: dirURL)
        let driver = MockMacKeychainDriver()
        driver.dataProtectionAvailable = true
        driver.loginStorage[.bearerToken] = Data("must-never-query-login-on-signed".utf8)

        let coordinator = MacSecretStoreCoordinator(
            driver: driver,
            fallbackFileStore: fileStore,
            service: "test.signed",
            defaults: makeDefaults("signed")
        )

        // Fresh signed build with no fallback file returns nil and never touches legacy Login Keychain.
        #expect(try coordinator.load(for: .bearerToken, biometricPrompt: nil) == nil)
        #expect(driver.loginLoadCalls.isEmpty)

        // Pre-seed a fallback file (e.g. migrating from an ad-hoc build), then save on a signed build:
        // DP Keychain becomes primary and the fallback file is scrubbed cleanly.
        try fileStore.save(Data("prior-adhoc-token".utf8), for: .bearerToken)
        try coordinator.save(Data("dp-token".utf8), for: .bearerToken)
        try coordinator.save(Data("dp-biometric-secret".utf8), for: .localUnlockSecret)

        #expect(try coordinator.load(for: .bearerToken, biometricPrompt: nil) == Data("dp-token".utf8))
        #expect(try coordinator.load(for: .localUnlockSecret, biometricPrompt: "Unlock") == Data("dp-biometric-secret".utf8))
        #expect(!FileManager.default.fileExists(atPath: fileStore.fileURL.path))

        // Even if a fallback file somehow reappeared while DP Keychain holds an item, DP Keychain wins.
        try fileStore.save(Data("stale-file-token".utf8), for: .bearerToken)
        #expect(try coordinator.load(for: .bearerToken, biometricPrompt: nil) == Data("dp-token".utf8))

        // deleteAll clears both DP Keychain and fallback file so subsequent loads return nil.
        try coordinator.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: fileStore.fileURL.path))
        #expect(try coordinator.load(for: .bearerToken, biometricPrompt: nil) == nil)
        #expect(driver.loginLoadCalls.isEmpty)
    }

    @Test("Ad-hoc Hardened Runtime return tuple (add=-34018, load=-25300, del=-34018) persists pairing across restarts/updates and clears cleanly on unpair")
    func adHocHardenedRuntimeReturnTuplePersistsAcrossRestartUpdateAndUnpair() async throws {
        let root = try makeTempRoot("adhoc-real-tuple")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let fileStore = PairingFileFallbackStore(directoryURL: dirURL)
        let defaults = makeDefaults("adhoc-real-tuple")

        // Exact macOS ad-hoc Hardened Runtime Security.framework behavior:
        // SecItemAdd -> -34018, SecItemCopyMatching -> -25300, SecItemDelete -> -34018.
        let driver1 = MockMacKeychainDriver()
        driver1.dataProtectionAvailable = false
        driver1.adHocLoadReturnsItemNotFound = true

        let coordinator1 = MacSecretStoreCoordinator(
            driver: driver1,
            fallbackFileStore: fileStore,
            service: "dev.jn04.desk.mac",
            defaults: defaults
        )

        let auth1 = DeskAuthManager(secretStore: coordinator1)
        let server = URL(string: "https://desk.example.ts.net/")!
        let device = PairedDeviceSummary(
            id: "dev-mac-141",
            label: "Owner MacBook Pro",
            pairedAt: 1_796_400_000_000,
            lastUsedAt: 1_796_400_000_000,
            expiresAt: 1_896_400_000_000
        )

        // Biometric secret still fails closed on save (-34018) and never lands on disk.
        let sealed = try await auth1.savePairing(
            serverURL: server,
            bearerToken: "adhoc-persisted-bearer-141",
            localUnlockSecret: "must-never-write-to-disk",
            device: device
        )
        #expect(!sealed)
        #expect(FileManager.default.fileExists(atPath: fileStore.fileURL.path))
        let rawJSON = try String(contentsOf: fileStore.fileURL, encoding: .utf8)
        #expect(!rawJSON.contains(DeskSecretKey.localUnlockSecret.rawValue))

        // Simulate app restart / update (brand new driver + coordinator + DeskAuthManager,
        // where SecItemCopyMatching returns -25300 errSecItemNotFound).
        let driver2 = MockMacKeychainDriver()
        driver2.dataProtectionAvailable = false
        driver2.adHocLoadReturnsItemNotFound = true

        let coordinator2 = MacSecretStoreCoordinator(
            driver: driver2,
            fallbackFileStore: fileStore,
            service: "dev.jn04.desk.mac",
            defaults: defaults
        )
        let auth2 = DeskAuthManager(secretStore: coordinator2)

        let restored = await auth2.loadPersistedState()
        #expect(restored?.bearerToken == "adhoc-persisted-bearer-141")
        #expect(restored?.serverURL == server)
        #expect(restored?.device == device)
        #expect(driver2.loginLoadCalls.isEmpty)

        // Biometric load still returns nil cleanly without touching fallback file even if tampered.
        #expect(try coordinator2.load(for: .localUnlockSecret, biometricPrompt: nil) == nil)

        // Local loopback sentinel also persists across restart under the exact same tuple.
        try await auth2.savePairing(
            serverURL: URL(string: "http://127.0.0.1:8765/")!,
            bearerToken: DeskProtocolConstants.localLoopbackToken,
            localUnlockSecret: nil,
            device: PairedDeviceSummary(id: "local-loopback", label: "Local Mac", pairedAt: 1, lastUsedAt: 1, expiresAt: 9_999_999_999_000)
        )
        let coordinator3 = MacSecretStoreCoordinator(
            driver: driver2,
            fallbackFileStore: fileStore,
            service: "dev.jn04.desk.mac",
            defaults: defaults
        )
        let auth3 = DeskAuthManager(secretStore: coordinator3)
        let restoredLocal = await auth3.loadPersistedState()
        #expect(restoredLocal?.bearerToken == DeskProtocolConstants.localLoopbackToken)
        #expect(restoredLocal?.serverURL == URL(string: "http://127.0.0.1:8765/")!)

        // Unpair (del=-34018) wipes pairing.v1.json cleanly so next launch starts unpaired.
        try await auth3.unpair()
        #expect(!FileManager.default.fileExists(atPath: fileStore.fileURL.path))
        #expect(await auth3.loadPersistedState() == nil)
        #expect(await auth3.isPaired() == false)
    }

    @Test("Coordinator migrates readable Login Keychain credentials to 0600 file on ad-hoc builds and preserves biometric fail-closed")
    func coordinatorMigratesLegacyLoginKeychainAndFailsClosedOnBiometry() throws {
        let root = try makeTempRoot("migration")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let fileStore = PairingFileFallbackStore(directoryURL: dirURL)
        let driver = MockMacKeychainDriver()
        driver.dataProtectionAvailable = false
        driver.loginStorage[.bearerToken] = Data("legacy-bearer-token".utf8)
        driver.loginStorage[.serverURL] = Data("https://desk.example.ts.net/".utf8)
        driver.loginStorage[.deviceSummary] = Data(#"{"id":"mac-legacy","label":"MacBook"}"#.utf8)
        driver.loginStorage[.localUnlockSecret] = Data("must-never-migrate".utf8)

        let coordinator = MacSecretStoreCoordinator(
            driver: driver,
            fallbackFileStore: fileStore,
            service: "test.migration",
            defaults: makeDefaults("migration")
        )

        // First load migrates all three non-biometric keys together in one atomic write and cleans Login Keychain.
        let token = try coordinator.load(for: .bearerToken, biometricPrompt: nil)
        #expect(token == Data("legacy-bearer-token".utf8))
        #expect(FileManager.default.fileExists(atPath: fileStore.fileURL.path))
        #expect(driver.loginStorage[.bearerToken] == nil)
        #expect(driver.loginStorage[.serverURL] == nil)
        #expect(driver.loginStorage[.deviceSummary] == nil)

        // Subsequent loads read strictly from the 0600 file without re-querying Login Keychain.
        let callsAfterMigration = driver.loginLoadCalls.count
        #expect(try coordinator.load(for: .serverURL, biometricPrompt: nil) == Data("https://desk.example.ts.net/".utf8))
        #expect(try coordinator.load(for: .deviceSummary, biometricPrompt: nil) == Data(#"{"id":"mac-legacy","label":"MacBook"}"#.utf8))
        #expect(driver.loginLoadCalls.count == callsAfterMigration)

        // HARD INVARIANT: `localUnlockSecret` fails closed even if something existed in Login Keychain.
        #expect(throws: KeychainError.biometricStorageUnavailable) {
            _ = try coordinator.load(for: .localUnlockSecret, biometricPrompt: "Unlock")
        }
        #expect(throws: KeychainError.biometricStorageUnavailable) {
            try coordinator.save(Data("new-secret".utf8), for: .localUnlockSecret)
        }
        let rawFile = try String(contentsOf: fileStore.fileURL, encoding: .utf8)
        #expect(!rawFile.contains("must-never-migrate"))
    }

    @Test("Migration migrates readable bearerToken and serverURL even if an absent optional key is loaded first")
    func migrationSucceedsRegardlessOfWhichKeyIsLoadedFirst() throws {
        let root = try makeTempRoot("migration-order")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let fileStore = PairingFileFallbackStore(directoryURL: dirURL)
        let driver = MockMacKeychainDriver()
        driver.dataProtectionAvailable = false
        driver.loginStorage[.bearerToken] = Data("legacy-token-order".utf8)
        driver.loginStorage[.serverURL] = Data("https://desk.example.ts.net/".utf8)
        // `deviceSummary` intentionally absent in legacy Login Keychain

        let coordinator = MacSecretStoreCoordinator(
            driver: driver,
            fallbackFileStore: fileStore,
            service: "test.migration.order",
            defaults: makeDefaults("migration-order")
        )

        #expect(try coordinator.load(for: .deviceSummary, biometricPrompt: nil) == nil)
        #expect(FileManager.default.fileExists(atPath: fileStore.fileURL.path))
        #expect(try coordinator.load(for: .bearerToken, biometricPrompt: nil) == Data("legacy-token-order".utf8))
        #expect(try coordinator.load(for: .serverURL, biometricPrompt: nil) == Data("https://desk.example.ts.net/".utf8))
    }

    @Test("Unpairing while Login Keychain is locked never resurrects the old bearer token once unlocked")
    func unpairWithLockedLoginKeychainNeverResurrectsLegacyToken() throws {
        let root = try makeTempRoot("unpair-locked")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let fileStore = PairingFileFallbackStore(directoryURL: dirURL)
        let defaults = makeDefaults("unpair-locked")

        let driver = MockMacKeychainDriver()
        driver.dataProtectionAvailable = false
        driver.loginStorage[.bearerToken] = Data("old-unpaired-bearer-token".utf8)
        driver.loginStorage[.serverURL] = Data("https://desk.example.ts.net/".utf8)
        // Login Keychain is locked during deleteAll, so legacy deletion cannot remove the old item.
        driver.loginDeleteErrorByKey[.bearerToken] = errSecInteractionNotAllowed
        driver.loginDeleteErrorByKey[.serverURL] = errSecInteractionNotAllowed

        let coordinator1 = MacSecretStoreCoordinator(
            driver: driver,
            fallbackFileStore: fileStore,
            service: "test.unpair.locked",
            defaults: defaults
        )
        try coordinator1.save(Data("active-token".utf8), for: .bearerToken)
        try coordinator1.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: fileStore.fileURL.path))

        // Login Keychain later unlocks and still holds the old legacy token; a fresh coordinator
        // MUST NOT resurrect it on load.
        driver.loginDeleteErrorByKey.removeAll()
        let coordinator2 = MacSecretStoreCoordinator(
            driver: driver,
            fallbackFileStore: fileStore,
            service: "test.unpair.locked",
            defaults: defaults
        )
        let callsBefore = driver.loginLoadCalls.count
        #expect(try coordinator2.load(for: .bearerToken, biometricPrompt: nil) == nil)
        #expect(driver.loginLoadCalls.count == callsBefore)
        #expect(!FileManager.default.fileExists(atPath: fileStore.fileURL.path))
    }

    @Test("Coordinator returns nil cleanly when legacy Login Keychain fails with errSecAuthFailed or errSecInteractionNotAllowed")
    func coordinatorHandlesUnreadableLegacyLoginKeychainCleanly() async throws {
        let root = try makeTempRoot("authfail")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirURL = root.appendingPathComponent("dev.jn04.desk.mac", isDirectory: true)
        let fileStore = PairingFileFallbackStore(directoryURL: dirURL)
        let defaults = makeDefaults("authfail")

        let driver = MockMacKeychainDriver()
        driver.dataProtectionAvailable = false
        driver.loginReadErrorByKey[.bearerToken] = errSecInteractionNotAllowed
        driver.loginReadErrorByKey[.serverURL] = errSecAuthFailed
        driver.loginDeleteErrorByKey[.bearerToken] = errSecInteractionNotAllowed

        let coordinator = MacSecretStoreCoordinator(
            driver: driver,
            fallbackFileStore: fileStore,
            service: "test.authfail",
            defaults: defaults
        )

        // Returns nil cleanly instead of throwing or crashing, and marks one-time migration complete.
        #expect(try coordinator.load(for: .bearerToken, biometricPrompt: nil) == nil)
        let callsAfterFirstAttempt = driver.loginLoadCalls.count
        #expect(try coordinator.load(for: .serverURL, biometricPrompt: nil) == nil)
        #expect(driver.loginLoadCalls.count == callsAfterFirstAttempt)
        #expect(!FileManager.default.fileExists(atPath: fileStore.fileURL.path))

        // Full DeskAuthManager re-pair succeeds cleanly and persists across simulated app restart (new coordinator).
        let auth1 = DeskAuthManager(secretStore: coordinator)
        let server = URL(string: "https://desk.example.ts.net/")!
        let device = PairedDeviceSummary(
            id: "dev-mac-112",
            label: "Owner's MacBook Pro",
            pairedAt: 100,
            lastUsedAt: 100,
            expiresAt: 9_999_999_999_999
        )
        let sealed = try await auth1.savePairing(
            serverURL: server,
            bearerToken: "fresh-112-bearer-token",
            localUnlockSecret: "discarded-on-adhoc",
            device: device
        )
        #expect(!sealed)

        // Simulate app update: brand new coordinator & DeskAuthManager with a new driver instance
        // whose Login Keychain rejects all reads (simulating rotated ad-hoc cdhash).
        let postUpdateDriver = MockMacKeychainDriver()
        postUpdateDriver.dataProtectionAvailable = false
        postUpdateDriver.loginReadErrorByKey[.bearerToken] = errSecInteractionNotAllowed
        let postUpdateCoordinator = MacSecretStoreCoordinator(
            driver: postUpdateDriver,
            fallbackFileStore: fileStore,
            service: "test.authfail",
            defaults: defaults
        )
        let auth2 = DeskAuthManager(secretStore: postUpdateCoordinator)

        let persisted = await auth2.loadPersistedState()
        #expect(persisted?.bearerToken == "fresh-112-bearer-token")
        #expect(persisted?.serverURL == server)
        #expect(persisted?.device == device)
        #expect(postUpdateDriver.loginLoadCalls.isEmpty)

        // Unpair removes the 0600 file cleanly even if Login Keychain delete hits errSecInteractionNotAllowed.
        try await auth2.unpair()
        #expect(!FileManager.default.fileExists(atPath: fileStore.fileURL.path))
        #expect(await auth2.isPaired() == false)
    }
}
