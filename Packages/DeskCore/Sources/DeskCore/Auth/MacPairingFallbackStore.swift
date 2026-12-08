import Darwin
import Foundation
import Security

/// Errors raised by `PairingFileFallbackStore` when filesystem invariants fail closed.
public enum PairingFileFallbackError: Error, Equatable, LocalizedError, Sendable {
    case biometricKeyNotAllowed
    case symlinkRefused
    case invalidDirectory
    case invalidFileType
    case untrustedOwnership
    case insecurePermissions
    case fileTooLarge
    case corruptData
    case posixError(Int32)

    public var errorDescription: String? {
        switch self {
        case .biometricKeyNotAllowed:
            return "Biometric secrets cannot be stored in the local pairing fallback file."
        case .symlinkRefused:
            return "Refused to access a symlinked pairing storage path."
        case .invalidDirectory:
            return "Pairing storage directory is invalid."
        case .invalidFileType:
            return "Pairing storage path is not a regular file."
        case .untrustedOwnership:
            return "Pairing storage path is not owned by the current user."
        case .insecurePermissions:
            return "Pairing storage file has unsafe group or world write permissions."
        case .fileTooLarge:
            return "Pairing storage file exceeded the maximum allowed size."
        case .corruptData:
            return "Pairing storage file could not be decoded."
        case .posixError(let code):
            return "Pairing storage filesystem error (\(code))."
        }
    }
}

/// Device-local, atomic, `0700`/`0600`, symlink-protected (`O_NOFOLLOW`), backup-excluded JSON store
/// used ONLY for non-biometric pairing credentials (`bearerToken`, `serverURL`, `deviceSummary`)
/// when an ad-hoc/unsigned macOS build receives `errSecMissingEntitlement` (-34018) from Data Protection Keychain.
///
/// Hard security invariants:
/// - `DeskSecretKey.localUnlockSecret` (`key.requiresBiometry == true`) is unconditionally rejected
///   on `save`, `saveBatch`, and `load`, and is stripped if ever manually injected on disk.
/// - Directory mode `0700` and file mode `0600` are enforced on every read and write; any failure
///   to establish private modes fails closed.
/// - Encoded payloads are bounded to `maxFileBytes` (64 KiB) before writing, and both file and
///   parent directory `fsync` failures propagate so callers never discard source credentials early.
public final class PairingFileFallbackStore: @unchecked Sendable {
    public enum LoadOutcome: Equatable, Sendable {
        case fileAbsent
        case keyAbsentInFile
        case found(Data)
    }

    private struct StoredPayload: Codable {
        let schemaVersion: Int
        var items: [String: String]
    }

    private static let currentSchemaVersion = 1
    public static let maxFileBytes: Int = 64 * 1024

    public let directoryURL: URL
    public let filename: String
    public var fileURL: URL {
        directoryURL.appendingPathComponent(filename, isDirectory: false)
    }

    private let lock = NSLock()

    public init(directoryURL: URL, filename: String = "pairing.v1.json") {
        self.directoryURL = directoryURL
        self.filename = filename
    }

    public static func defaultDirectoryURL(service: String = "dev.jn04.desk.mac") -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent(service, isDirectory: true)
    }

    public func save(_ data: Data, for key: DeskSecretKey) throws {
        guard !key.requiresBiometry else {
            throw KeychainError.biometricStorageUnavailable
        }
        try saveBatch([key: data])
    }

    public func saveBatch(_ entries: [DeskSecretKey: Data]) throws {
        for key in entries.keys where key.requiresBiometry {
            throw KeychainError.biometricStorageUnavailable
        }
        guard !entries.isEmpty else { return }

        try lock.withLock {
            let dirFD = try openVerifiedDirectory(createIfMissing: true)
            defer { close(dirFD) }

            var items: [String: String]
            do {
                switch try readPayloadLocked(dirFD: dirFD) {
                case .fileAbsent:
                    items = [:]
                case .present(let existing):
                    items = existing
                }
            } catch PairingFileFallbackError.corruptData {
                // Recover cleanly from corrupt or unknown-schema JSON by replacing with a fresh v1 payload.
                // Security errors (.symlinkRefused, .untrustedOwnership, .insecurePermissions, .invalidFileType, .fileTooLarge)
                // still propagate fail-closed.
                items = [:]
            }

            for (key, value) in entries {
                items[key.rawValue] = value.base64EncodedString()
            }

            try writePayloadAtomicallyLocked(dirFD: dirFD, items: items)
        }
    }

    public func loadOutcome(for key: DeskSecretKey) throws -> LoadOutcome {
        guard !key.requiresBiometry else {
            throw KeychainError.biometricStorageUnavailable
        }

        return try lock.withLock {
            let maybeDirFD = try openVerifiedDirectoryIfPresent()
            guard let dirFD = maybeDirFD else {
                return .fileAbsent
            }
            defer { close(dirFD) }

            switch try readPayloadLocked(dirFD: dirFD) {
            case .fileAbsent:
                return .fileAbsent
            case .present(let items):
                guard let encoded = items[key.rawValue] else {
                    return .keyAbsentInFile
                }
                guard let decoded = Data(base64Encoded: encoded) else {
                    throw PairingFileFallbackError.corruptData
                }
                return .found(decoded)
            }
        }
    }

    public func load(for key: DeskSecretKey) throws -> Data? {
        switch try loadOutcome(for: key) {
        case .found(let data):
            return data
        case .fileAbsent, .keyAbsentInFile:
            return nil
        }
    }

    public func delete(for key: DeskSecretKey) throws {
        guard !key.requiresBiometry else {
            return
        }

        try lock.withLock {
            guard let dirFD = try openVerifiedDirectoryIfPresent() else {
                return
            }
            defer { close(dirFD) }

            do {
                switch try readPayloadLocked(dirFD: dirFD) {
                case .fileAbsent:
                    return
                case .present(var items):
                    guard items.removeValue(forKey: key.rawValue) != nil else {
                        return
                    }
                    if items.isEmpty {
                        try unlinkFileVerifiedLocked(dirFD: dirFD)
                    } else {
                        try writePayloadAtomicallyLocked(dirFD: dirFD, items: items)
                    }
                }
            } catch PairingFileFallbackError.corruptData {
                try unlinkFileVerifiedLocked(dirFD: dirFD)
            }
        }
    }

    public func deleteAll() throws {
        try lock.withLock {
            guard let dirFD = try openVerifiedDirectoryIfPresent() else {
                return
            }
            defer { close(dirFD) }

            try unlinkFileVerifiedLocked(dirFD: dirFD)
        }
    }

    // MARK: - Private POSIX Helpers (Called Under `lock`)

    private enum ReadPayloadResult {
        case fileAbsent
        case present([String: String])
    }

    private func openVerifiedDirectoryIfPresent() throws -> Int32? {
        let dirPath = directoryURL.path
        let fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                // Distinguish a genuinely absent directory from a dangling symlink.
                var linkStat = stat()
                if lstat(dirPath, &linkStat) == 0 && (linkStat.st_mode & S_IFMT) == S_IFLNK {
                    throw PairingFileFallbackError.symlinkRefused
                }
                return nil
            }
            if err == ELOOP {
                throw PairingFileFallbackError.symlinkRefused
            }
            if err == ENOTDIR {
                var st = stat()
                if lstat(dirPath, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                    throw PairingFileFallbackError.symlinkRefused
                }
                throw PairingFileFallbackError.invalidDirectory
            }
            throw PairingFileFallbackError.posixError(err)
        }

        do {
            try verifyAndEnforcePrivateDirectoryDescriptor(fd)
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private func openVerifiedDirectory(createIfMissing: Bool) throws -> Int32 {
        let dirPath = directoryURL.path
        var fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            let err = errno
            if err == ENOENT && createIfMissing {
                var linkStat = stat()
                if lstat(dirPath, &linkStat) == 0 && (linkStat.st_mode & S_IFMT) == S_IFLNK {
                    throw PairingFileFallbackError.symlinkRefused
                }

                let parentURL = directoryURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)

                if mkdir(dirPath, 0o700) != 0 {
                    let mkErr = errno
                    if mkErr != EEXIST {
                        throw PairingFileFallbackError.posixError(mkErr)
                    }
                }
                fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if fd < 0 {
                    let retryErr = errno
                    if retryErr == ELOOP {
                        throw PairingFileFallbackError.symlinkRefused
                    }
                    if retryErr == ENOTDIR {
                        throw PairingFileFallbackError.invalidDirectory
                    }
                    throw PairingFileFallbackError.posixError(retryErr)
                }
            } else if err == ELOOP {
                throw PairingFileFallbackError.symlinkRefused
            } else if err == ENOTDIR {
                var st = stat()
                if lstat(dirPath, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                    throw PairingFileFallbackError.symlinkRefused
                }
                throw PairingFileFallbackError.invalidDirectory
            } else {
                throw PairingFileFallbackError.posixError(err)
            }
        }

        do {
            try verifyAndEnforcePrivateDirectoryDescriptor(fd)
            if createIfMissing {
                var fdStat = stat()
                var pathStat = stat()
                if fstat(fd, &fdStat) == 0,
                   lstat(dirPath, &pathStat) == 0,
                   (pathStat.st_mode & S_IFMT) == S_IFDIR,
                   pathStat.st_dev == fdStat.st_dev,
                   pathStat.st_ino == fdStat.st_ino
                {
                    var dirCopy = directoryURL
                    var dirValues = URLResourceValues()
                    dirValues.isExcludedFromBackup = true
                    try? dirCopy.setResourceValues(dirValues)
                }
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private func verifyAndEnforcePrivateDirectoryDescriptor(_ dirFD: Int32) throws {
        var st = stat()
        guard fstat(dirFD, &st) == 0 else {
            throw PairingFileFallbackError.posixError(errno)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw PairingFileFallbackError.invalidDirectory
        }
        guard st.st_uid == geteuid() else {
            throw PairingFileFallbackError.untrustedOwnership
        }
        let perms = st.st_mode & 0o777
        if (perms & 0o022) != 0 {
            throw PairingFileFallbackError.insecurePermissions
        }
        if perms != 0o700 {
            guard fchmod(dirFD, 0o700) == 0 else {
                throw PairingFileFallbackError.posixError(errno)
            }
            var verified = stat()
            guard fstat(dirFD, &verified) == 0, (verified.st_mode & 0o777) == 0o700 else {
                throw PairingFileFallbackError.insecurePermissions
            }
        }
    }

    private func readPayloadLocked(dirFD: Int32) throws -> ReadPayloadResult {
        let fd = openat(dirFD, filename, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return .fileAbsent
            }
            if err == ELOOP {
                throw PairingFileFallbackError.symlinkRefused
            }
            throw PairingFileFallbackError.posixError(err)
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw PairingFileFallbackError.posixError(errno)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw PairingFileFallbackError.invalidFileType
        }
        guard st.st_uid == geteuid() else {
            throw PairingFileFallbackError.untrustedOwnership
        }
        let perms = st.st_mode & 0o777
        if (perms & 0o022) != 0 {
            throw PairingFileFallbackError.insecurePermissions
        }
        if perms != 0o600 {
            guard fchmod(fd, 0o600) == 0 else {
                throw PairingFileFallbackError.posixError(errno)
            }
            var verified = stat()
            guard fstat(fd, &verified) == 0, (verified.st_mode & 0o777) == 0o600 else {
                throw PairingFileFallbackError.insecurePermissions
            }
        }
        guard st.st_size >= 0, Int64(st.st_size) <= Int64(Self.maxFileBytes) else {
            throw PairingFileFallbackError.fileTooLarge
        }

        let rawData = try readAllBytes(from: fd, maxBytes: Self.maxFileBytes)
        guard let payload = try? JSONDecoder().decode(StoredPayload.self, from: rawData),
              payload.schemaVersion == Self.currentSchemaVersion
        else {
            throw PairingFileFallbackError.corruptData
        }

        // Defense-in-depth: strip any biometric or unknown key even if manually injected on disk.
        var sanitized: [String: String] = [:]
        for (rawKey, encoded) in payload.items {
            guard let parsed = DeskSecretKey(rawValue: rawKey), !parsed.requiresBiometry else {
                continue
            }
            sanitized[rawKey] = encoded
        }
        return .present(sanitized)
    }

    private func writePayloadAtomicallyLocked(dirFD: Int32, items: [String: String]) throws {
        // Refuse if target already exists as a symlink or non-regular file.
        var targetStat = stat()
        if fstatat(dirFD, filename, &targetStat, AT_SYMLINK_NOFOLLOW) == 0 {
            let kind = targetStat.st_mode & S_IFMT
            if kind == S_IFLNK {
                throw PairingFileFallbackError.symlinkRefused
            }
            if kind != S_IFREG {
                throw PairingFileFallbackError.invalidFileType
            }
            if targetStat.st_uid != geteuid() {
                throw PairingFileFallbackError.untrustedOwnership
            }
        } else if errno != ENOENT {
            throw PairingFileFallbackError.posixError(errno)
        }

        // Defense-in-depth: never serialize biometric or unknown keys.
        var filteredItems: [String: String] = [:]
        for (rawKey, encoded) in items {
            guard let parsed = DeskSecretKey(rawValue: rawKey), !parsed.requiresBiometry else {
                continue
            }
            filteredItems[rawKey] = encoded
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = StoredPayload(schemaVersion: Self.currentSchemaVersion, items: filteredItems)
        let jsonData = try encoder.encode(payload)

        // Enforce the exact same size cap on write that `readPayloadLocked` enforces on read
        // so a write can never leave behind a file that subsequent reads reject.
        guard jsonData.count <= Self.maxFileBytes else {
            throw PairingFileFallbackError.fileTooLarge
        }

        let tmpName = ".\(filename).tmp.\(UUID().uuidString)"
        let tmpFD = openat(
            dirFD,
            tmpName,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
            mode_t(0o600)
        )
        guard tmpFD >= 0 else {
            throw PairingFileFallbackError.posixError(errno)
        }

        var tmpClosed = false
        var tmpRenamed = false
        defer {
            if !tmpClosed {
                close(tmpFD)
            }
            if !tmpRenamed {
                _ = unlinkat(dirFD, tmpName, 0)
            }
        }

        guard fchmod(tmpFD, 0o600) == 0 else {
            throw PairingFileFallbackError.posixError(errno)
        }

        try writeAllBytes(jsonData, to: tmpFD)

        // Exclude temp inode from Time Machine / iCloud backup before atomic rename.
        var fdStat = stat()
        guard fstat(tmpFD, &fdStat) == 0 else {
            throw PairingFileFallbackError.posixError(errno)
        }
        var tmpURL = directoryURL.appendingPathComponent(tmpName, isDirectory: false)
        var pathStat = stat()
        guard lstat(tmpURL.path, &pathStat) == 0,
              (pathStat.st_mode & S_IFMT) == S_IFREG,
              pathStat.st_dev == fdStat.st_dev,
              pathStat.st_ino == fdStat.st_ino
        else {
            throw PairingFileFallbackError.symlinkRefused
        }

        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try tmpURL.setResourceValues(rv)

        try syncDescriptor(tmpFD)
        close(tmpFD)
        tmpClosed = true

        guard renameat(dirFD, tmpName, dirFD, filename) == 0 else {
            throw PairingFileFallbackError.posixError(errno)
        }
        tmpRenamed = true
        try syncDescriptor(dirFD)
    }

    private func unlinkFileVerifiedLocked(dirFD: Int32) throws {
        var st = stat()
        if fstatat(dirFD, filename, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            let err = errno
            if err == ENOENT {
                return
            }
            throw PairingFileFallbackError.posixError(err)
        }
        let kind = st.st_mode & S_IFMT
        if kind == S_IFLNK {
            throw PairingFileFallbackError.symlinkRefused
        }
        guard kind == S_IFREG else {
            throw PairingFileFallbackError.invalidFileType
        }
        guard st.st_uid == geteuid() else {
            throw PairingFileFallbackError.untrustedOwnership
        }
        if unlinkat(dirFD, filename, 0) != 0 {
            let err = errno
            if err != ENOENT {
                throw PairingFileFallbackError.posixError(err)
            }
        }
        try syncDescriptor(dirFD)
    }

    private func syncDescriptor(_ fd: Int32) throws {
        while true {
            if fsync(fd) == 0 {
                return
            }
            let err = errno
            if err == EINTR {
                continue
            }
            throw PairingFileFallbackError.posixError(err)
        }
    }

    private func readAllBytes(from fd: Int32, maxBytes: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                if data.count + n > maxBytes {
                    throw PairingFileFallbackError.fileTooLarge
                }
                data.append(buffer, count: n)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw PairingFileFallbackError.posixError(errno)
            }
        }
        return data
    }

    private func writeAllBytes(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let remaining = rawBuffer.count - totalWritten
                let n = write(fd, base.advanced(by: totalWritten), remaining)
                if n > 0 {
                    totalWritten += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw PairingFileFallbackError.posixError(errno)
                }
            }
        }
    }
}

/// Outcome of a low-level Keychain read operation (`errSecSuccess` with data, or another `OSStatus`).
public enum MacKeychainLoadResult: Equatable, Sendable {
    case found(Data)
    case status(OSStatus)
}

/// Low-level Keychain backend interface separating Apple Security framework calls from
/// `MacSecretStoreCoordinator` so all routing, fail-closed biometric boundaries, and
/// Login Keychain migration paths are deterministically unit-tested in `DeskCoreTests`.
public protocol MacKeychainDriver: Sendable {
    func addDataProtection(_ data: Data, for key: DeskSecretKey) -> OSStatus
    func loadDataProtection(for key: DeskSecretKey, biometricPrompt: String?) -> MacKeychainLoadResult
    func deleteDataProtection(for key: DeskSecretKey) -> OSStatus

    /// Non-interactive legacy Login Keychain read (`LAContext.interactionNotAllowed = true`).
    /// Used ONLY for one-time migration of non-biometric keys when `pairing.v1.json` is absent on ad-hoc builds.
    func loadLegacyLogin(for key: DeskSecretKey) -> MacKeychainLoadResult
    func deleteLegacyLogin(for key: DeskSecretKey) -> OSStatus
}

/// Coordinates macOS Data Protection Keychain (primary), `PairingFileFallbackStore` (ad-hoc fallback for
/// non-biometric keys only), and one-time non-interactive migration from legacy Login Keychain.
///
/// Hard security invariants:
/// 1. `localUnlockSecret` (`key.requiresBiometry == true`) uses Data Protection Keychain EXCLUSIVELY.
///    On `errSecMissingEntitlement` (-34018), it fails closed with `KeychainError.biometricStorageUnavailable`
///    and NEVER reads from or writes to `PairingFileFallbackStore` or Login Keychain.
/// 2. Data Protection Keychain is always primary on properly signed builds: `load` returns the Data Protection
///    Keychain item first whenever present, and `save` / `delete` / `deleteAll` scrub any matching entry in
///    `PairingFileFallbackStore`.
/// 3. On ad-hoc Hardened Runtime macOS builds, `SecItemAdd(kSecUseDataProtectionKeychain: true)` returns
///    `errSecMissingEntitlement` (-34018) while `SecItemCopyMatching(kSecUseDataProtectionKeychain: true)`
///    returns `errSecItemNotFound` (-25300). Non-biometric keys therefore persist in `PairingFileFallbackStore`
///    on -34018 saves and check `PairingFileFallbackStore` on both -34018 and -25300 loads so binary `cdhash`
///    changes across restarts and updates never reset pairing.
/// 4. If `pairing.v1.json` is absent on an ad-hoc build returning explicit -34018 and legacy migration has not
///    yet completed, a one-time non-interactive read from Login Keychain transparently migrates all readable
///    non-biometric keys into `pairing.v1.json` and only deletes legacy copies after durable disk sync succeeds.
///    Unpairing (`deleteAll`) and saving permanently mark legacy migration complete so a locked Login Keychain
///    can never resurrect an unpaired bearer token on a future launch.
/// 5. All non-biometric `save`, `load`, `delete`, and `deleteAll` operations serialize under `operationLock`
///    so an in-flight migration can never overwrite a concurrent save or undo a completed unpair.
public final class MacSecretStoreCoordinator: DeskSecretStore, @unchecked Sendable {
    private let driver: MacKeychainDriver
    private let fallbackFileStore: PairingFileFallbackStore
    private let defaults: UserDefaults
    private let migrationMarkerKey: String
    private let operationLock = NSLock()

    public init(
        driver: MacKeychainDriver,
        fallbackFileStore: PairingFileFallbackStore,
        service: String = "dev.jn04.desk.mac",
        defaults: UserDefaults = .standard
    ) {
        self.driver = driver
        self.fallbackFileStore = fallbackFileStore
        self.defaults = defaults
        self.migrationMarkerKey = "desk.mac.legacyLoginKeychainMigrationCompleted.\(service)"
    }

    public func save(_ data: Data, for key: DeskSecretKey) throws {
        try operationLock.withLock {
            let alreadyMigrated = hasCompletedLegacyMigrationLocked()

            // Biometric saves stay strictly in Data Protection Keychain and never touch disk or migration state,
            // while still serializing under `operationLock` so `save` can never race with `deleteAll`.
            if key.requiresBiometry {
                _ = driver.deleteDataProtection(for: key)
                let dpStatus = driver.addDataProtection(data, for: key)
                if dpStatus == errSecSuccess {
                    if !alreadyMigrated {
                        _ = driver.deleteLegacyLogin(for: key)
                    }
                    return
                }
                if dpStatus == errSecMissingEntitlement {
                    throw KeychainError.biometricStorageUnavailable
                }
                throw Self.mapStatus(dpStatus)
            }

            _ = driver.deleteDataProtection(for: key)

            let dpStatus = driver.addDataProtection(data, for: key)
            if dpStatus == errSecSuccess {
                // Properly signed build: scrub any stale fallback file / Login Keychain copies.
                try? fallbackFileStore.delete(for: key)
                if !alreadyMigrated {
                    _ = driver.deleteLegacyLogin(for: key)
                }
                markLegacyMigrationCompletedLocked()
                return
            }

            // Ad-hoc / unsigned macOS build: store non-biometric pairing metadata in the 0600 local file.
            if dpStatus == errSecMissingEntitlement {
                try fallbackFileStore.save(data, for: key)
                if !alreadyMigrated {
                    _ = driver.deleteLegacyLogin(for: key)
                }
                markLegacyMigrationCompletedLocked()
                return
            }

            throw Self.mapStatus(dpStatus)
        }
    }

    public func load(for key: DeskSecretKey, biometricPrompt: String?) throws -> Data? {
        // HARD PRIVACY INVARIANT: `localUnlockSecret` is ONLY ever read from Data Protection Keychain.
        // Do not hold `operationLock` across an interactive Touch ID / password sheet.
        if key.requiresBiometry {
            switch driver.loadDataProtection(for: key, biometricPrompt: biometricPrompt) {
            case .found(let data):
                return data
            case .status(let dpStatus):
                if dpStatus == errSecItemNotFound {
                    return nil
                }
                if dpStatus == errSecMissingEntitlement {
                    throw KeychainError.biometricStorageUnavailable
                }
                throw Self.mapStatus(dpStatus)
            }
        }

        return try operationLock.withLock {
            switch driver.loadDataProtection(for: key, biometricPrompt: biometricPrompt) {
            case .found(let data):
                return data

            case .status(let dpStatus):
                guard dpStatus == errSecMissingEntitlement || dpStatus == errSecItemNotFound else {
                    throw Self.mapStatus(dpStatus)
                }

                // Ad-hoc Hardened Runtime macOS builds return -34018 on SecItemAdd but -25300
                // (errSecItemNotFound) on SecItemCopyMatching, so non-biometric keys check the
                // 0600 fallback file on both statuses. Legacy Login Keychain migration stays
                // restricted to explicit -34018 so signed builds never query Login Keychain.
                do {
                    switch try fallbackFileStore.loadOutcome(for: key) {
                    case .found(let data):
                        return data
                    case .keyAbsentInFile:
                        return nil
                    case .fileAbsent:
                        guard dpStatus == errSecMissingEntitlement, !hasCompletedLegacyMigrationLocked() else {
                            return nil
                        }
                        return try migrateFromLegacyLoginKeychainIfReadableLocked(requestedKey: key)
                    }
                } catch PairingFileFallbackError.corruptData {
                    // Corrupt / unknown-schema JSON falls through cleanly as unpaired so re-pairing works.
                    return nil
                }
            }
        }
    }

    public func delete(for key: DeskSecretKey) throws {
        try operationLock.withLock {
            let alreadyMigrated = hasCompletedLegacyMigrationLocked()
            var firstError: Error?

            let dpStatus = driver.deleteDataProtection(for: key)
            if dpStatus != errSecSuccess && dpStatus != errSecItemNotFound && dpStatus != errSecMissingEntitlement {
                firstError = Self.mapStatus(dpStatus)
            }

            if !key.requiresBiometry {
                markLegacyMigrationCompletedLocked()
                do {
                    try fallbackFileStore.delete(for: key)
                } catch {
                    if firstError == nil { firstError = error }
                }
            }

            if !alreadyMigrated {
                let loginStatus = driver.deleteLegacyLogin(for: key)
                if !Self.isIgnorableLegacyCleanupStatus(loginStatus) {
                    if firstError == nil { firstError = Self.mapStatus(loginStatus) }
                }
            }

            if let firstError {
                throw firstError
            }
        }
    }

    public func deleteAll() throws {
        try operationLock.withLock {
            let alreadyMigrated = hasCompletedLegacyMigrationLocked()
            // Permanently disable future legacy Login Keychain migration on unpair so a locked
            // Login Keychain entry can never resurrect an unpaired bearer token on a later launch.
            markLegacyMigrationCompletedLocked()

            var firstError: Error?

            for key in DeskSecretKey.allCases {
                let dpStatus = driver.deleteDataProtection(for: key)
                if dpStatus != errSecSuccess && dpStatus != errSecItemNotFound && dpStatus != errSecMissingEntitlement {
                    if firstError == nil { firstError = Self.mapStatus(dpStatus) }
                }

                if !alreadyMigrated {
                    let loginStatus = driver.deleteLegacyLogin(for: key)
                    if !Self.isIgnorableLegacyCleanupStatus(loginStatus) {
                        if firstError == nil { firstError = Self.mapStatus(loginStatus) }
                    }
                }
            }

            do {
                try fallbackFileStore.deleteAll()
            } catch {
                if firstError == nil { firstError = error }
            }

            if let firstError {
                throw firstError
            }
        }
    }

    // MARK: - Private Helpers (Called Under `operationLock`)

    private func hasCompletedLegacyMigrationLocked() -> Bool {
        defaults.bool(forKey: migrationMarkerKey)
    }

    private func markLegacyMigrationCompletedLocked() {
        defaults.set(true, forKey: migrationMarkerKey)
    }

    private func migrateFromLegacyLoginKeychainIfReadableLocked(requestedKey: DeskSecretKey) throws -> Data? {
        assert(!requestedKey.requiresBiometry)

        // Probe every non-biometric key regardless of which key was requested first so an absent
        // optional key (e.g. `deviceSummary`) never abandons readable `bearerToken`/`serverURL`.
        var migrated: [DeskSecretKey: Data] = [:]
        var firstFatalStatus: OSStatus?
        for candidate in DeskSecretKey.allCases where !candidate.requiresBiometry {
            switch driver.loadLegacyLogin(for: candidate) {
            case .found(let data):
                migrated[candidate] = data
            case .status(let status):
                if !Self.isNonFatalLegacyReadStatus(status), firstFatalStatus == nil {
                    firstFatalStatus = status
                }
            }
        }

        guard !migrated.isEmpty else {
            if let fatal = firstFatalStatus {
                throw Self.mapStatus(fatal)
            }
            // One-time attempt finished cleanly (nothing readable or ad-hoc cdhash ACL refused).
            markLegacyMigrationCompletedLocked()
            return nil
        }

        do {
            // `saveBatch` enforces maxFileBytes, 0700/0600, O_NOFOLLOW, backup exclusion, and both fsyncs.
            // Only remove legacy Login Keychain items and mark migration done AFTER durable replacement succeeds.
            try fallbackFileStore.saveBatch(migrated)
            markLegacyMigrationCompletedLocked()
            for migratedKey in migrated.keys {
                _ = driver.deleteLegacyLogin(for: migratedKey)
            }
        } catch let fileErr as PairingFileFallbackError where
            fileErr == .symlinkRefused
            || fileErr == .untrustedOwnership
            || fileErr == .insecurePermissions
            || fileErr == .invalidFileType
            || fileErr == .fileTooLarge
        {
            // Never silently ignore active filesystem tampering or size overflow on the pairing path.
            throw fileErr
        } catch {
            // Preserve legacy Login Keychain entries and leave migration un-marked if disk persistence/fsync failed,
            // while still returning the readable credential for the current launch.
        }

        return migrated[requestedKey]
    }

    private static func isNonFatalLegacyReadStatus(_ status: OSStatus) -> Bool {
        status == errSecItemNotFound
            || status == errSecAuthFailed
            || status == errSecInteractionNotAllowed
            || status == errSecUserCanceled
    }

    private static func isIgnorableLegacyCleanupStatus(_ status: OSStatus) -> Bool {
        status == errSecSuccess
            || status == errSecItemNotFound
            || status == errSecMissingEntitlement
            || status == errSecAuthFailed
            || status == errSecInteractionNotAllowed
            || status == errSecUserCanceled
    }

    public static func mapStatus(_ status: OSStatus) -> KeychainError {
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
