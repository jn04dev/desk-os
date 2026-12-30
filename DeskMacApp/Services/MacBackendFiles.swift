import Darwin
import DeskCore
import Foundation

/// The files of the backend: the person's `config.json`, and Desk's own record of the server it started (JND-207).
struct MacBackendFiles: Sendable {
    enum FileError: Error {
        /// A link, a folder, somebody else's file, or one too large to be what it should be.
        case notAPlainFile
        case system(Int32)
    }

    /// Desk Server keeps its settings and data here.
    let stateFolder: URL
    /// Belongs to this Desk alone. Copies of Desk with another bundle ID do not share it.
    let ownFolder: URL

    var configFile: URL { stateFolder.appendingPathComponent("config.json") }
    var recordFile: URL { ownFolder.appendingPathComponent("backend.v1.json") }
    private var holdFile: URL { ownFolder.appendingPathComponent("backend-start.lock") }

    private static let largestFile = 1 << 20

    // MARK: - Mode

    func modeSetting() throws -> BackendModeSetting {
        if let data = try Self.read(configFile, mayBeLink: true) {
            return try BackendModeConfig.mode(in: data).map { .set($0) } ?? .unset
        }
        // A server without settings has run here with its defaults, so the Mac is not new.
        let traces = ["desk-v2.db", "desk-server.lock"]
        return traces.contains { Self.exists(stateFolder.appendingPathComponent($0)) } ? .unset : .newMac
    }

    func saveMode(_ mode: DeskBackendMode) throws {
        // Some people keep their settings elsewhere and link to them. The link stays, the file behind it changes.
        let target = configFile.resolvingSymlinksInPath()
        guard let old = try Self.read(target, mayBeLink: false) else {
            try Self.makeFolder(stateFolder)
            try Self.write(BackendModeConfig.newFile(mode: mode), to: target, permissions: 0o600, replaces: false)
            return
        }
        var info = stat()
        guard lstat(target.path, &info) == 0 else { throw FileError.system(errno) }
        let new = try BackendModeConfig.adding(mode, to: old)
        try Self.write(new, to: target, permissions: info.st_mode & 0o777, replaces: true) {
            // Somebody may have saved the file in the meantime. Their version wins.
            guard try Self.read(target, mayBeLink: false) == old else { throw FileError.system(EBUSY) }
        }
    }

    // MARK: - Record

    func record() -> DeskBackendRecord? {
        guard let data = try? Self.read(recordFile, mayBeLink: false),
              let record = try? JSONDecoder().decode(DeskBackendRecord.self, from: data),
              record.schema == DeskBackendRecord.currentSchema
        else { return nil }
        return record
    }

    func save(_ record: DeskBackendRecord) throws {
        try Self.makeFolder(ownFolder)
        try Self.write(JSONEncoder().encode(record), to: recordFile, permissions: 0o600, replaces: true)
    }

    func removeRecord() { unlink(recordFile.path) }

    // MARK: - Hold

    private final class Hold: BackendStartHold {
        private let descriptor: Int32
        init(_ descriptor: Int32) { self.descriptor = descriptor }
        func release() { flock(descriptor, LOCK_UN) }
        deinit { close(descriptor) }
    }

    /// Nil when the file cannot be used, or another Desk keeps the hold. The system drops it when a Desk ends.
    func holdStart(waiting seconds: Double) async -> (any BackendStartHold)? {
        guard (try? Self.makeFolder(ownFolder)) != nil else { return nil }
        let descriptor = open(holdFile.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        let hold = Hold(descriptor)
        let end = ContinuousClock.now + .seconds(seconds)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR, ContinuousClock.now < end, !Task.isCancelled else { return nil }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return hold
    }

    // MARK: - Who uses the state folder

    /// Asks the system who holds the locks that SQLite takes for Desk Server. This opens the files for reading
    /// only and takes no lock itself.
    func folderUse() -> BackendFolderUse {
        // SQLite's lock bytes: https://www.sqlite.org/src/file/src/os.h (PENDING_BYTE) and os_unix.c (UNIX_SHM_DMS).
        let locks: [(file: String, start: off_t, length: off_t, kind: Int32)] = [
            // An open "BEGIN EXCLUSIVE" on the lock file, from the first moment of the server (JND-204).
            ("desk-server.lock", 0x4000_0000, 512, F_RDLCK),
            // Every open connection to the database. Servers from before JND-204 have only this one.
            ("desk-v2.db-shm", 128, 1, F_WRLCK),
        ]
        for lock in locks {
            switch Self.holder(of: stateFolder.appendingPathComponent(lock.file), lock.start, lock.length, lock.kind) {
            case .free: continue
            case let use: return use
            }
        }
        return .free
    }

    private static func holder(of file: URL, _ start: off_t, _ length: off_t, _ kind: Int32) -> BackendFolderUse {
        let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return errno == ENOENT ? .free : .unknown }
        defer { close(descriptor) }
        var query = flock(l_start: start, l_len: length, l_pid: 0, l_type: Int16(kind), l_whence: Int16(SEEK_SET))
        guard fcntl(descriptor, F_GETLK, &query) == 0 else { return .unknown }
        return query.l_type == Int16(F_UNLCK) ? .free : .held(pid: query.l_pid)
    }

    // MARK: - Plain files

    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private static func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Nil when there is no file.
    private static func read(_ url: URL, mayBeLink: Bool) throws -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (mayBeLink ? 0 : O_NOFOLLOW))
        guard descriptor >= 0 else {
            let code = errno // the look for a link below sets it again
            // A link that leads nowhere is a file that cannot be read, not a file that is not there.
            if code == ENOENT, !exists(url) { return nil }
            throw FileError.system(code)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_size <= largestFile
        else { throw FileError.notAPlainFile }
        return try handle.readToEnd() ?? Data()
    }

    /// Puts the whole file in place in one step, so nobody ever reads half of it.
    private static func write(
        _ data: Data, to url: URL, permissions: mode_t, replaces: Bool, lastCheck: () throws -> Void = {}
    ) throws {
        let draft = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        let descriptor = open(draft.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, permissions)
        guard descriptor >= 0 else { throw FileError.system(errno) }
        defer { unlink(draft.path) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        guard fchmod(descriptor, permissions) == 0 else { throw FileError.system(errno) }
        try handle.synchronize()
        try handle.close()
        try lastCheck()
        let result = replaces ? rename(draft.path, url.path) : renamex_np(draft.path, url.path, UInt32(RENAME_EXCL))
        guard result == 0 else { throw FileError.system(errno) }
    }
}
